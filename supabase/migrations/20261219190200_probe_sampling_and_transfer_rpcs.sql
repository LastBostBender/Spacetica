
-- Authoritative cycle processing, launch/recovery/unloading RPCs and loadout.
CREATE OR REPLACE FUNCTION private.process_probe_sampling_cycles(p_ship_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  probe record;
  ring_config record;
  due_cycles integer;
  cycle_index integer;
  modifiers record;
  discovery_chance numeric;
  weight_total numeric;
  draw_value numeric;
  selected_good_code text;
  quantity_min numeric;
  quantity_max numeric;
  harvested_quantity numeric;
  quantity_with_bonus numeric;
  available_quantity numeric;
  collected_quantity numeric;
  used_volume numeric;
  free_volume numeric;
  discovered_good public.goods%ROWTYPE;
  processed integer := 0;
BEGIN
  IF uid IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.ships WHERE id=p_ship_id AND player_id=uid
  ) THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  FOR probe IN
    SELECT *
    FROM private.ship_probe_instances
    WHERE ship_id=p_ship_id AND status='deployed' AND stop_reason IS NULL
    ORDER BY next_cycle_at,id
    FOR UPDATE
  LOOP
    SELECT * INTO ring_config
    FROM private.probe_ring_sampling_config
    WHERE ring_index=probe.deployed_ring_index;

    IF NOT FOUND THEN CONTINUE; END IF;

    IF probe.remaining_life_cycles<=0 THEN
      UPDATE private.ship_probe_instances
      SET stop_reason='life_exhausted',updated_at=clock_timestamp()
      WHERE id=probe.id;
      CONTINUE;
    END IF;

    IF probe.next_cycle_at>clock_timestamp() THEN CONTINUE; END IF;

    due_cycles:=LEAST(
      probe.remaining_life_cycles,
      1+FLOOR(EXTRACT(EPOCH FROM(clock_timestamp()-probe.next_cycle_at))/180)::integer
    );

    SELECT * INTO modifiers
    FROM private.probe_research_modifiers(p_ship_id,'');

    discovery_chance:=LEAST(
      0.95,ring_config.discovery_probability+COALESCE(modifiers.discovery_chance_bonus,0)
    );

    FOR cycle_index IN 1..due_cycles LOOP
      used_volume:=private.probe_content_volume(probe.id);
      free_volume:=GREATEST(0,probe.capacity_m3-used_volume);

      IF free_volume<=0.000001 THEN
        UPDATE private.ship_probe_instances
        SET stop_reason='capacity_full',updated_at=clock_timestamp()
        WHERE id=probe.id;
        EXIT;
      END IF;

      -- First draw: does this cycle produce any find at all?
      IF random()<discovery_chance THEN
        -- Second draw: choose a resource using its relative weight in this ring.
        SELECT COALESCE(SUM(profile.selection_weight*bonus.selection_weight_multiplier),0)
        INTO weight_total
        FROM private.probe_resource_discovery_profiles profile
        CROSS JOIN LATERAL private.probe_research_modifiers(
          p_ship_id,profile.good_code
        ) bonus
        WHERE profile.ring_index=probe.deployed_ring_index;

        IF weight_total>0 THEN
          draw_value:=random()*weight_total;
          SELECT candidates.good_code,candidates.quantity_min,candidates.quantity_max
          INTO selected_good_code,quantity_min,quantity_max
          FROM (
            SELECT profile.good_code,profile.quantity_min,profile.quantity_max,
              SUM(profile.selection_weight*bonus.selection_weight_multiplier)
                OVER(ORDER BY profile.good_code) cumulative_weight
            FROM private.probe_resource_discovery_profiles profile
            CROSS JOIN LATERAL private.probe_research_modifiers(
              p_ship_id,profile.good_code
            ) bonus
            WHERE profile.ring_index=probe.deployed_ring_index
          ) candidates
          WHERE candidates.cumulative_weight>=draw_value
          ORDER BY candidates.good_code
          LIMIT 1;

          SELECT * INTO discovered_good
          FROM public.goods WHERE code=selected_good_code;

          -- Third draw: quantity range, then the target-specific science modifier.
          SELECT * INTO modifiers
          FROM private.probe_research_modifiers(p_ship_id,selected_good_code);

          harvested_quantity:=quantity_min
            + FLOOR(random()*(quantity_max-quantity_min+1));

          quantity_with_bonus:=GREATEST(
            1,FLOOR(harvested_quantity*COALESCE(modifiers.quantity_multiplier,1))
          );

          -- Clip only to the probe's physical payload volume. The unused amount
          -- is not transferred to ship inventory.
          available_quantity:=FLOOR(free_volume/discovered_good.cargo_volume_m3);
          collected_quantity:=LEAST(quantity_with_bonus,available_quantity);

          IF collected_quantity>0 THEN
            INSERT INTO private.ship_probe_contents(
              probe_instance_id,good_code,quantity,updated_at
            )
            VALUES(probe.id,selected_good_code,collected_quantity,clock_timestamp())
            ON CONFLICT(probe_instance_id,good_code)
            DO UPDATE SET
              quantity=private.ship_probe_contents.quantity+EXCLUDED.quantity,
              updated_at=clock_timestamp();
          END IF;
        END IF;
      END IF;

      -- Every completed cycle consumes life, even if no find occurs.
      UPDATE private.ship_probe_instances
      SET remaining_life_cycles=GREATEST(0,remaining_life_cycles-1),
          cycles_completed=cycles_completed+1,
          next_cycle_at=next_cycle_at+interval '3 minutes',
          updated_at=clock_timestamp()
      WHERE id=probe.id;

      probe.remaining_life_cycles:=probe.remaining_life_cycles-1;
      probe.next_cycle_at:=probe.next_cycle_at+interval '3 minutes';
      processed:=processed+1;

      used_volume:=private.probe_content_volume(probe.id);

      IF probe.remaining_life_cycles<=0 THEN
        UPDATE private.ship_probe_instances
        SET stop_reason='life_exhausted',updated_at=clock_timestamp()
        WHERE id=probe.id;
        EXIT;
      ELSIF used_volume>=probe.capacity_m3-0.000001 THEN
        UPDATE private.ship_probe_instances
        SET stop_reason='capacity_full',updated_at=clock_timestamp()
        WHERE id=probe.id;
        EXIT;
      END IF;
    END LOOP;
  END LOOP;

  RETURN processed;
END;
$function$;

REVOKE ALL ON FUNCTION private.process_probe_sampling_cycles(uuid)
  FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.deploy_probe(p_probe_instance_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  s public.ships%ROWTYPE;
  probe private.ship_probe_instances%ROWTYPE;
  ring smallint;
  interval_seconds integer;
  v_probe_type text;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT * INTO s FROM public.ships
  WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT instances.* INTO probe
  FROM private.ship_probe_instances instances
  JOIN public.ship_mdas_probe_slots slots ON slots.probe_instance_id=instances.id
  JOIN public.ship_modules modules ON modules.id=slots.module_id
  JOIN public.ship_module_catalog catalog ON catalog.module_code=modules.module_code
  JOIN public.goods goods ON goods.code=instances.probe_code
  WHERE instances.id=p_probe_instance_id
    AND instances.ship_id=s.id
    AND instances.status='integrated'
    AND catalog.family='mdas'
    AND COALESCE(catalog.properties->'supported_probe_types','[]'::jsonb) ? goods.probe_type
  FOR UPDATE OF instances;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PROBE_NOT_IN_COMPATIBLE_MDAS' USING ERRCODE='23514';
  END IF;

  IF probe.remaining_life_cycles<=0 THEN
    RAISE EXCEPTION 'PROBE_LIFE_EXHAUSTED' USING ERRCODE='23514';
  END IF;

  IF EXISTS(SELECT 1 FROM private.ship_probe_contents WHERE probe_instance_id=probe.id) THEN
    RAISE EXCEPTION 'PROBE_MUST_BE_UNLOADED_BEFORE_DEPLOYMENT' USING ERRCODE='23514';
  END IF;

  ring:=GREATEST(ABS(s.x),ABS(s.y),ABS(s.z));

  IF NOT EXISTS(
    SELECT 1 FROM private.probe_resource_discovery_profiles
    WHERE ring_index=ring
  ) THEN
    RAISE EXCEPTION 'NO_DISCOVERABLE_RESOURCES_AT_COORDINATE' USING ERRCODE='23514';
  END IF;

  SELECT specifications.sampling_interval_seconds INTO interval_seconds
  FROM private.probe_specifications specifications
  WHERE specifications.probe_code=probe.probe_code;

  UPDATE private.ship_probe_instances
  SET status='deployed',
      deployed_system_x=s.x,deployed_system_y=s.y,deployed_system_z=s.z,
      deployed_ring_index=ring,deployed_at=clock_timestamp(),
      next_cycle_at=clock_timestamp()+make_interval(secs=>COALESCE(interval_seconds,180)),
      stop_reason=NULL,updated_at=clock_timestamp()
  WHERE id=probe.id;

  RETURN jsonb_build_object(
    'probe_instance_id',probe.id,'status','deployed',
    'system_x',s.x,'system_y',s.y,'system_z',s.z,
    'ring_index',ring,
    'next_cycle_at',clock_timestamp()+make_interval(secs=>COALESCE(interval_seconds,180))
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.retrieve_probe(p_probe_instance_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  s public.ships%ROWTYPE;
  probe private.ship_probe_instances%ROWTYPE;
  processed integer;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT * INTO s FROM public.ships
  WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT * INTO probe FROM private.ship_probe_instances
  WHERE id=p_probe_instance_id AND ship_id=s.id AND status='deployed'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PROBE_NOT_DEPLOYED' USING ERRCODE='23514'; END IF;

  processed:=private.process_probe_sampling_cycles(s.id);

  UPDATE private.ship_probe_instances
  SET status='integrated',
      deployed_system_x=NULL,deployed_system_y=NULL,deployed_system_z=NULL,
      deployed_ring_index=NULL,deployed_at=NULL,next_cycle_at=NULL,
      updated_at=clock_timestamp()
  WHERE id=probe.id;

  RETURN jsonb_build_object(
    'probe_instance_id',probe.id,
    'remaining_life_cycles',(
      SELECT remaining_life_cycles FROM private.ship_probe_instances WHERE id=probe.id
    ),
    'cycles_processed_in_request',processed,
    'recovered',true
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.unload_probe(p_probe_instance_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  s public.ships%ROWTYPE;
  probe private.ship_probe_instances%ROWTYPE;
  contents record;
  available_quantity numeric(18,6);
  transfer_quantity numeric(18,6);
  transferred jsonb:='[]'::jsonb;
  total_transferred numeric(18,6):=0;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT * INTO s FROM public.ships
  WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT * INTO probe FROM private.ship_probe_instances
  WHERE id=p_probe_instance_id AND ship_id=s.id AND status IN('integrated','stored')
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PROBE_MUST_BE_RECOVERED_BEFORE_UNLOADING' USING ERRCODE='23514';
  END IF;

  FOR contents IN
    SELECT c.good_code,c.quantity,g.name,g.quantity_unit,g.physical_state
    FROM private.ship_probe_contents c
    JOIN public.goods g ON g.code=c.good_code
    WHERE c.probe_instance_id=probe.id
    ORDER BY g.name
    FOR UPDATE OF c
  LOOP
    available_quantity:=private.ship_good_purchase_capacity(s.id,contents.good_code);
    transfer_quantity:=LEAST(contents.quantity,available_quantity);
    IF transfer_quantity<=0 THEN CONTINUE; END IF;

    IF contents.physical_state='liquid' AND contents.quantity_unit='L' THEN
      BEGIN
        PERFORM private.route_purchased_liquid(
          s.id,contents.good_code,transfer_quantity
        );
      EXCEPTION WHEN check_violation THEN
        CONTINUE;
      END;
    ELSE
      INSERT INTO public.ship_inventory(ship_id,good_code,quantity,updated_at)
      VALUES(s.id,contents.good_code,transfer_quantity,clock_timestamp())
      ON CONFLICT(ship_id,good_code)
      DO UPDATE SET
        quantity=public.ship_inventory.quantity+EXCLUDED.quantity,
        updated_at=clock_timestamp();
    END IF;

    IF contents.quantity-transfer_quantity<=0.000001 THEN
      DELETE FROM private.ship_probe_contents
      WHERE probe_instance_id=probe.id AND good_code=contents.good_code;
    ELSE
      UPDATE private.ship_probe_contents
      SET quantity=quantity-transfer_quantity,updated_at=clock_timestamp()
      WHERE probe_instance_id=probe.id AND good_code=contents.good_code;
    END IF;

    transferred:=transferred||jsonb_build_array(jsonb_build_object(
      'good_code',contents.good_code,'good_name',contents.name,
      'quantity',transfer_quantity,'quantity_unit',contents.quantity_unit
    ));
    total_transferred:=total_transferred+transfer_quantity;
  END LOOP;

  RETURN jsonb_build_object(
    'probe_instance_id',probe.id,
    'transferred',transferred,
    'total_quantity_transferred',total_transferred,
    'remaining_probe_volume_m3',
      GREATEST(0,probe.capacity_m3-private.probe_content_volume(probe.id))
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.deploy_probe(uuid)
  FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.retrieve_probe(uuid)
  FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.unload_probe(uuid)
  FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.deploy_probe(p_probe_instance_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  RETURN private.deploy_probe(p_probe_instance_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.retrieve_probe(p_probe_instance_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  RETURN private.retrieve_probe(p_probe_instance_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.unload_probe(p_probe_instance_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  RETURN private.unload_probe(p_probe_instance_id);
END;
$function$;

REVOKE ALL ON FUNCTION public.deploy_probe(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.retrieve_probe(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.unload_probe(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.deploy_probe(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.retrieve_probe(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.unload_probe(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION private.integrate_probe_to_mdas(
  p_probe_code text,p_quantity integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  s public.ships%ROWTYPE;
  g public.goods%ROWTYPE;
  spec private.probe_specifications%ROWTYPE;
  stock_quantity integer:=0;
  stored_quantity integer:=0;
  total_quantity integer:=0;
  stock_used integer:=0;
  free_slots integer:=0;
  integrated integer:=0;
  slot record;
  instance_id uuid;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;
  IF p_quantity IS NULL OR p_quantity<=0 OR p_quantity>10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE='22023';
  END IF;

  SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT * INTO g FROM public.goods
  WHERE code=p_probe_code AND probe_type IS NOT NULL FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PROBE_NOT_AVAILABLE' USING ERRCODE='22023'; END IF;

  SELECT * INTO spec FROM private.probe_specifications WHERE probe_code=p_probe_code;
  IF NOT FOUND THEN RAISE EXCEPTION 'PROBE_SPECIFICATION_MISSING' USING ERRCODE='23514'; END IF;

  SELECT quantity INTO stock_quantity
  FROM public.ship_probe_inventory
  WHERE ship_id=s.id AND probe_code=p_probe_code FOR UPDATE;
  IF NOT FOUND THEN stock_quantity:=0; END IF;

  SELECT COUNT(*)::integer INTO stored_quantity
  FROM private.ship_probe_instances
  WHERE ship_id=s.id AND probe_code=p_probe_code AND status='stored';
  total_quantity:=stock_quantity+stored_quantity;

  IF total_quantity<p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_PROBE_INVENTORY' USING ERRCODE='23514';
  END IF;

  SELECT COUNT(*)::integer INTO free_slots
  FROM public.ship_modules m
  JOIN public.ship_module_catalog c ON c.module_code=m.module_code
  CROSS JOIN LATERAL generate_series(
    1,LEAST(5,GREATEST(0,COALESCE(NULLIF(c.properties->>'probe_capacity','')::integer,0)))
  ) available(slot_number)
  WHERE m.ship_id=s.id AND c.family='mdas'
    AND COALESCE(c.properties->'supported_probe_types','[]'::jsonb) ? g.probe_type
    AND NOT EXISTS(
      SELECT 1 FROM public.ship_mdas_probe_slots occupied
      WHERE occupied.module_id=m.id AND occupied.slot_number=available.slot_number
    );

  IF free_slots<p_quantity THEN
    IF NOT EXISTS(
      SELECT 1 FROM public.ship_modules m
      JOIN public.ship_module_catalog c ON c.module_code=m.module_code
      WHERE m.ship_id=s.id AND c.family='mdas'
    ) THEN
      RAISE EXCEPTION 'MDAS_NOT_INSTALLED' USING ERRCODE='23514';
    END IF;
    IF NOT EXISTS(
      SELECT 1 FROM public.ship_modules m
      JOIN public.ship_module_catalog c ON c.module_code=m.module_code
      WHERE m.ship_id=s.id AND c.family='mdas'
        AND COALESCE(c.properties->'supported_probe_types','[]'::jsonb) ? g.probe_type
    ) THEN
      RAISE EXCEPTION 'MDAS_PROBE_TYPE_UNSUPPORTED' USING ERRCODE='23514';
    END IF;
    RAISE EXCEPTION 'MDAS_CAPACITY_EXCEEDED' USING ERRCODE='23514';
  END IF;

  FOR slot IN
    SELECT m.id module_id,available.slot_number
    FROM public.ship_modules m
    JOIN public.ship_module_catalog c ON c.module_code=m.module_code
    CROSS JOIN LATERAL generate_series(
      1,LEAST(5,GREATEST(0,COALESCE(NULLIF(c.properties->>'probe_capacity','')::integer,0)))
    ) available(slot_number)
    WHERE m.ship_id=s.id AND c.family='mdas'
      AND COALESCE(c.properties->'supported_probe_types','[]'::jsonb) ? g.probe_type
      AND NOT EXISTS(
        SELECT 1 FROM public.ship_mdas_probe_slots occupied
        WHERE occupied.module_id=m.id AND occupied.slot_number=available.slot_number
      )
    ORDER BY m.installed_at,m.id,available.slot_number
    LIMIT p_quantity
  LOOP
    instance_id:=NULL;
    SELECT id INTO instance_id
    FROM private.ship_probe_instances
    WHERE ship_id=s.id AND probe_code=g.code AND status='stored'
    ORDER BY created_at,id
    FOR UPDATE SKIP LOCKED LIMIT 1;

    IF instance_id IS NOT NULL THEN
      UPDATE private.ship_probe_instances
      SET status='integrated',updated_at=clock_timestamp()
      WHERE id=instance_id;
    ELSE
      IF stock_used>=stock_quantity THEN
        RAISE EXCEPTION 'INSUFFICIENT_PROBE_INVENTORY' USING ERRCODE='23514';
      END IF;
      INSERT INTO private.ship_probe_instances(
        ship_id,probe_code,status,life_capacity_cycles,
        remaining_life_cycles,cycles_completed,capacity_m3
      )
      VALUES(
        s.id,g.code,'integrated',spec.life_capacity_cycles,
        spec.life_capacity_cycles,0,spec.payload_capacity_m3
      ) RETURNING id INTO instance_id;
      stock_used:=stock_used+1;
    END IF;

    INSERT INTO public.ship_mdas_probe_slots(
      module_id,slot_number,probe_code,probe_instance_id
    ) VALUES(slot.module_id,slot.slot_number,g.code,instance_id);

    integrated:=integrated+1;
  END LOOP;

  IF stock_used>0 THEN
    IF stock_quantity=stock_used THEN
      DELETE FROM public.ship_probe_inventory
      WHERE ship_id=s.id AND probe_code=g.code;
    ELSE
      UPDATE public.ship_probe_inventory
      SET quantity=quantity-stock_used,updated_at=clock_timestamp()
      WHERE ship_id=s.id AND probe_code=g.code;
    END IF;
  END IF;

  IF integrated<>p_quantity THEN
    RAISE EXCEPTION 'MDAS_CAPACITY_CHANGED_RETRY' USING ERRCODE='40001';
  END IF;

  RETURN jsonb_build_object(
    'probe_code',g.code,'probe_type',g.probe_type,
    'quantity_integrated',integrated,
    'quantity_remaining',total_quantity-integrated
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.integrate_probe_to_mdas(text,integer)
  FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION private.integrate_probe_to_mdas(text,integer)
  TO authenticated;

-- Preserve unique probe life and contents when the MDAS is removed.
DO $patch_remove_module$
DECLARE
  definition text;
  old_block text;
  new_block text;
BEGIN
  definition:=pg_get_functiondef('private.remove_ship_module(uuid)'::regprocedure);

  old_block:=$old$
  IF c.family = 'mdas' THEN
    SELECT COALESCE(SUM(g.cargo_volume_m3), 0), COUNT(*)::integer
    INTO v_mdas_probe_volume, v_mdas_probe_quantity
    FROM public.ship_mdas_probe_slots AS slots
    JOIN public.goods AS g ON g.code = slots.probe_code
    WHERE slots.module_id = installed.id;
  END IF;
$old$;
  new_block:=$new$
  IF c.family = 'mdas' THEN
    IF EXISTS (
      SELECT 1
      FROM public.ship_mdas_probe_slots slots
      JOIN private.ship_probe_instances instances
        ON instances.id=slots.probe_instance_id
      WHERE slots.module_id=installed.id
        AND instances.status='deployed'
    ) THEN
      RAISE EXCEPTION 'PROBE_DEPLOYED_CANNOT_REMOVE_MDAS'
        USING ERRCODE='23514';
    END IF;

    SELECT COALESCE(SUM(g.cargo_volume_m3), 0), COUNT(*)::integer
    INTO v_mdas_probe_volume, v_mdas_probe_quantity
    FROM public.ship_mdas_probe_slots AS slots
    JOIN public.goods AS g ON g.code = slots.probe_code
    WHERE slots.module_id = installed.id;
  END IF;
$new$;

  IF position(old_block IN definition)=0 THEN
    RAISE EXCEPTION 'MDAS_REMOVAL_MEASUREMENT_ANCHOR_NOT_FOUND';
  END IF;
  definition:=replace(definition,old_block,new_block);

  old_block:=$old$
  IF c.family = 'mdas' THEN
    INSERT INTO public.ship_probe_inventory (
      ship_id, probe_code, quantity, updated_at
    )
    SELECT
      s.id,
      slots.probe_code,
      COUNT(*)::integer,
      clock_timestamp()
    FROM public.ship_mdas_probe_slots AS slots
    WHERE slots.module_id = installed.id
    GROUP BY slots.probe_code
    ON CONFLICT (ship_id, probe_code)
    DO UPDATE SET
      quantity = public.ship_probe_inventory.quantity + EXCLUDED.quantity,
      updated_at = EXCLUDED.updated_at;
  END IF;
$old$;
  new_block:=$new$
  IF c.family = 'mdas' THEN
    UPDATE private.ship_probe_instances instances
    SET status='stored',
        deployed_system_x=NULL,deployed_system_y=NULL,deployed_system_z=NULL,
        deployed_ring_index=NULL,deployed_at=NULL,next_cycle_at=NULL,
        updated_at=clock_timestamp()
    FROM public.ship_mdas_probe_slots slots
    WHERE slots.module_id=installed.id
      AND slots.probe_instance_id=instances.id;
  END IF;
$new$;

  IF position(old_block IN definition)=0 THEN
    RAISE EXCEPTION 'MDAS_REMOVAL_RETURN_ANCHOR_NOT_FOUND';
  END IF;
  definition:=replace(definition,old_block,new_block);

  EXECUTE definition;
END;
$patch_remove_module$;

-- Keep the existing loadout contract and add unique probe status/payload.
DO $patch_loadout$
DECLARE
  definition text;
  old_block text;
  new_block text;
BEGIN
  definition:=pg_get_functiondef('public.get_ship_loadout()'::regprocedure);

  IF position(' SECURITY DEFINER' IN definition)=0 THEN
    definition:=replace(
      definition,
      ' LANGUAGE plpgsql'||E'\n'||' SET search_path TO',
      ' LANGUAGE plpgsql'||E'\n'||' SECURITY DEFINER'||E'\n'||' SET search_path TO'
    );
  END IF;

  definition:=replace(
    definition,
    '  v_mdas_modules jsonb;',
    '  v_mdas_modules jsonb;'||E'\n'||'  v_stored_probe_instances jsonb;'
  );

  old_block:=$old$
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(SUM(c.physical_volume_m3), 0)
$old$;
  new_block:=$new$
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  PERFORM private.process_probe_sampling_cycles(v_ship.id);

  SELECT COALESCE(SUM(c.physical_volume_m3), 0)
$new$;
  IF position(old_block IN definition)=0 THEN
    RAISE EXCEPTION 'LOADOUT_PROCESSING_ANCHOR_NOT_FOUND';
  END IF;
  definition:=replace(definition,old_block,new_block);

  old_block:=$old$
              'probe_type', g.probe_type,
              'cargo_volume_m3', g.cargo_volume_m3
$old$;
  new_block:=$new$
              'probe_type', g.probe_type,
              'cargo_volume_m3', g.cargo_volume_m3,
              'instance', private.get_probe_instance_summary(slots.probe_instance_id)
$new$;
  IF position(old_block IN definition)=0 THEN
    RAISE EXCEPTION 'LOADOUT_SLOT_SUMMARY_ANCHOR_NOT_FOUND';
  END IF;
  definition:=replace(definition,old_block,new_block);

  old_block:=$old$
  SELECT private.get_ship_liquid_tanks(v_ship.id)
  INTO v_liquid_tanks;
$old$;
  new_block:=$new$
  SELECT COALESCE(jsonb_agg(
    private.get_probe_instance_summary(instances.id)
    ORDER BY instances.created_at,instances.id
  ),'[]'::jsonb)
  INTO v_stored_probe_instances
  FROM private.ship_probe_instances instances
  WHERE instances.ship_id=v_ship.id AND instances.status='stored';

  SELECT private.get_ship_liquid_tanks(v_ship.id)
  INTO v_liquid_tanks;
$new$;
  IF position(old_block IN definition)=0 THEN
    RAISE EXCEPTION 'LOADOUT_STORED_PROBES_ANCHOR_NOT_FOUND';
  END IF;
  definition:=replace(definition,old_block,new_block);

  old_block:='''probe_inventory'', v_probe_inventory,';
  new_block:='''probe_inventory'', v_probe_inventory,'||E'\n'||
             '    ''stored_probe_instances'', v_stored_probe_instances,';
  IF position(old_block IN definition)=0 THEN
    RAISE EXCEPTION 'LOADOUT_RETURN_JSON_ANCHOR_NOT_FOUND';
  END IF;
  definition:=replace(definition,old_block,new_block);

  EXECUTE definition;
END;
$patch_loadout$;

NOTIFY pgrst,'reload schema';
