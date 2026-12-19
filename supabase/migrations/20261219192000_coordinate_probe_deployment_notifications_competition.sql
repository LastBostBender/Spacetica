
-- Coordinate-based probe deployments, selected sampling budgets, persistent alerts,
-- and shared yield competition at each interplanetary coordinate.

ALTER TABLE private.ship_probe_instances
  ADD COLUMN deployed_planet_number smallint,
  ADD COLUMN deployed_coordinate text,
  ADD COLUMN deployment_cycles_planned integer,
  ADD COLUMN deployment_cycles_completed integer NOT NULL DEFAULT 0;

UPDATE private.ship_probe_instances
SET status='integrated',
    deployed_system_x=NULL,deployed_system_y=NULL,deployed_system_z=NULL,
    deployed_ring_index=NULL,deployed_planet_number=NULL,deployed_coordinate=NULL,
    deployed_at=NULL,next_cycle_at=NULL,
    deployment_cycles_planned=NULL,deployment_cycles_completed=0,
    stop_reason=NULL,updated_at=clock_timestamp()
WHERE status='deployed';

UPDATE private.scheduled_game_events
SET status='processed',processed_at=clock_timestamp(),
    last_error='Superseded by coordinate-based probe deployment.'
WHERE event_type='probe_sampling_cycle' AND status='pending';

ALTER TABLE private.ship_probe_instances
  DROP CONSTRAINT ship_probe_instances_check1,
  DROP CONSTRAINT ship_probe_instances_stop_reason_check,
  ADD CONSTRAINT ship_probe_instances_stop_reason_check
    CHECK (stop_reason IS NULL OR stop_reason IN (
      'capacity_full','life_exhausted','planned_cycles_complete'
    )),
  ADD CONSTRAINT ship_probe_instances_deployment_cycles_check
    CHECK (
      (deployment_cycles_planned IS NULL AND deployment_cycles_completed=0)
      OR
      (deployment_cycles_planned > 0
       AND deployment_cycles_completed BETWEEN 0 AND deployment_cycles_planned)
    ),
  ADD CONSTRAINT ship_probe_instances_deployment_location_check
    CHECK (
      (status='deployed'
       AND deployed_system_x IS NOT NULL AND deployed_system_y IS NOT NULL
       AND deployed_system_z IS NOT NULL AND deployed_ring_index IS NOT NULL
       AND deployed_planet_number IS NOT NULL AND deployed_planet_number > 0
       AND deployed_coordinate ~ '^[A-F]([1-9]|1[0-2])$'
       AND deployed_at IS NOT NULL AND next_cycle_at IS NOT NULL
       AND deployment_cycles_planned IS NOT NULL)
      OR
      (status<>'deployed'
       AND deployed_system_x IS NULL AND deployed_system_y IS NULL
       AND deployed_system_z IS NULL AND deployed_ring_index IS NULL
       AND deployed_planet_number IS NULL AND deployed_coordinate IS NULL
       AND deployed_at IS NULL AND next_cycle_at IS NULL
       AND deployment_cycles_planned IS NULL AND deployment_cycles_completed=0)
    );

CREATE INDEX ship_probe_instances_location_active_idx
ON private.ship_probe_instances (
  deployed_system_x,deployed_system_y,deployed_system_z,
  deployed_planet_number,deployed_coordinate
)
WHERE status='deployed' AND stop_reason IS NULL;

DROP FUNCTION public.deploy_probe(uuid);
DROP FUNCTION private.deploy_probe(uuid);

CREATE OR REPLACE FUNCTION private.deploy_probe(p_probe_instance_id uuid,p_cycles integer)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  s public.ships%ROWTYPE;
  probe private.ship_probe_instances%ROWTYPE;
  ring smallint;
  interval_seconds integer;
  deployed_at timestamptz:=clock_timestamp();
  next_cycle_at timestamptz;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;
  SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  IF s.local_zone_coordinate IS NULL
     OR s.local_zone_coordinate !~ '^[A-F]([1-9]|1[0-2])$'
     OR s.space_x IS NOT NULL OR s.space_y IS NOT NULL
     OR EXISTS(SELECT 1 FROM public.ship_interplanetary_travels t
               WHERE t.ship_id=s.id AND t.completed_at IS NULL)
     OR EXISTS(SELECT 1 FROM public.ship_planetary_travels t
               WHERE t.ship_id=s.id AND t.completed_at IS NULL) THEN
    RAISE EXCEPTION 'PROBE_DEPLOYMENT_REQUIRES_INTERPLANETARY_COORDINATE'
      USING ERRCODE='23514';
  END IF;

  IF NOT EXISTS(
    SELECT 1 FROM public.ship_modules m
    JOIN public.ship_module_catalog c ON c.module_code=m.module_code
    WHERE m.ship_id=s.id AND c.family='mdas'
  ) THEN
    RAISE EXCEPTION 'MDAS_NOT_INSTALLED' USING ERRCODE='23514';
  END IF;

  SELECT instances.* INTO probe
  FROM private.ship_probe_instances instances
  JOIN public.ship_mdas_probe_slots slots ON slots.probe_instance_id=instances.id
  JOIN public.ship_modules modules ON modules.id=slots.module_id
  JOIN public.ship_module_catalog catalog ON catalog.module_code=modules.module_code
  JOIN public.goods goods ON goods.code=instances.probe_code
  WHERE instances.id=p_probe_instance_id AND instances.ship_id=s.id
    AND instances.status='integrated' AND catalog.family='mdas'
    AND COALESCE(catalog.properties->'supported_probe_types','[]'::jsonb) ? goods.probe_type
  FOR UPDATE OF instances;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PROBE_NOT_IN_COMPATIBLE_MDAS' USING ERRCODE='23514';
  END IF;

  IF probe.remaining_life_cycles<=0 THEN
    RAISE EXCEPTION 'PROBE_LIFE_EXHAUSTED' USING ERRCODE='23514';
  END IF;
  IF p_cycles IS NULL OR p_cycles<1 OR p_cycles>probe.remaining_life_cycles THEN
    RAISE EXCEPTION 'INVALID_PROBE_CYCLE_COUNT' USING ERRCODE='22023';
  END IF;
  IF EXISTS(SELECT 1 FROM private.ship_probe_contents WHERE probe_instance_id=probe.id) THEN
    RAISE EXCEPTION 'PROBE_MUST_BE_UNLOADED_BEFORE_DEPLOYMENT' USING ERRCODE='23514';
  END IF;

  ring:=GREATEST(ABS(s.x),ABS(s.y),ABS(s.z));
  IF NOT EXISTS(
    SELECT 1 FROM private.probe_resource_discovery_profiles WHERE ring_index=ring
  ) THEN
    RAISE EXCEPTION 'NO_DISCOVERABLE_RESOURCES_AT_COORDINATE' USING ERRCODE='23514';
  END IF;
  SELECT specifications.sampling_interval_seconds INTO interval_seconds
  FROM private.probe_specifications specifications
  WHERE specifications.probe_code=probe.probe_code;
  IF NOT FOUND OR interval_seconds IS NULL THEN
    RAISE EXCEPTION 'PROBE_SPECIFICATION_MISSING' USING ERRCODE='23514';
  END IF;

  next_cycle_at:=deployed_at+make_interval(secs=>interval_seconds);
  UPDATE private.ship_probe_instances
  SET status='deployed',
      deployed_system_x=s.x,deployed_system_y=s.y,deployed_system_z=s.z,
      deployed_ring_index=ring,deployed_planet_number=s.planet_number,
      deployed_coordinate=s.local_zone_coordinate,
      deployed_at=deployed_at,next_cycle_at=next_cycle_at,
      deployment_cycles_planned=p_cycles,deployment_cycles_completed=0,
      stop_reason=NULL,updated_at=clock_timestamp()
  WHERE id=probe.id;

  INSERT INTO private.scheduled_game_events(
    event_type,aggregate_id,player_id,scheduled_at,payload
  ) VALUES (
    'probe_sampling_cycle',probe.id,uid,next_cycle_at,jsonb_build_object('ship_id',s.id)
  )
  ON CONFLICT(event_type,aggregate_id) DO UPDATE SET
    player_id=EXCLUDED.player_id,scheduled_at=EXCLUDED.scheduled_at,
    payload=EXCLUDED.payload,status='pending',attempt_count=0,failure_count=0,
    last_attempt_at=NULL,last_error=NULL,processed_at=NULL;

  RETURN jsonb_build_object(
    'probe_instance_id',probe.id,'status','deployed',
    'system_x',s.x,'system_y',s.y,'system_z',s.z,
    'planet_number',s.planet_number,'coordinate',s.local_zone_coordinate,
    'ring_index',ring,'planned_cycles',p_cycles,'next_cycle_at',next_cycle_at
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.deploy_probe(p_probe_instance_id uuid,p_cycles integer)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  RETURN private.deploy_probe(p_probe_instance_id,p_cycles);
END;
$function$;

REVOKE ALL ON FUNCTION private.deploy_probe(uuid,integer) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.deploy_probe(uuid,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.deploy_probe(uuid,integer) TO authenticated;

CREATE OR REPLACE FUNCTION private.get_probe_instance_summary(p_probe_instance_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v private.ship_probe_instances%ROWTYPE;
  g public.goods%ROWTYPE;
  used_volume numeric(12,6);
  contents_json jsonb;
  planet_label text;
BEGIN
  SELECT instances.* INTO v
  FROM private.ship_probe_instances instances
  JOIN public.ships ships ON ships.id=instances.ship_id
  WHERE instances.id=p_probe_instance_id AND ships.player_id=auth.uid();
  IF NOT FOUND THEN RETURN NULL; END IF;

  SELECT * INTO g FROM public.goods WHERE code=v.probe_code;
  used_volume:=private.probe_content_volume(v.id);
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'good_code',goods.code,'name',goods.name,'quantity',contents.quantity,
    'quantity_unit',goods.quantity_unit,
    'volume_m3',contents.quantity*goods.cargo_volume_m3
  ) ORDER BY goods.name),'[]'::jsonb)
  INTO contents_json
  FROM private.ship_probe_contents contents
  JOIN public.goods goods ON goods.code=contents.good_code
  WHERE contents.probe_instance_id=v.id;

  SELECT planets.name INTO planet_label
  FROM public.planets planets
  WHERE planets.system_x=v.deployed_system_x
    AND planets.system_y=v.deployed_system_y
    AND planets.system_z=v.deployed_system_z
    AND planets.planet_number=v.deployed_planet_number;

  RETURN jsonb_build_object(
    'id',v.id,'probe_code',g.code,'probe_name',g.name,'probe_type',g.probe_type,
    'cargo_volume_m3',g.cargo_volume_m3,'status',v.status,
    'remaining_life_cycles',v.remaining_life_cycles,
    'life_capacity_cycles',v.life_capacity_cycles,'cycles_completed',v.cycles_completed,
    'capacity_m3',v.capacity_m3,'used_capacity_m3',used_volume,
    'free_capacity_m3',GREATEST(0,v.capacity_m3-used_volume),
    'stop_reason',v.stop_reason,'deployed_ring_index',v.deployed_ring_index,
    'deployed_system_x',v.deployed_system_x,'deployed_system_y',v.deployed_system_y,
    'deployed_system_z',v.deployed_system_z,
    'deployed_planet_number',v.deployed_planet_number,
    'deployed_planet_name',planet_label,'deployed_coordinate',v.deployed_coordinate,
    'deployment_cycles_planned',v.deployment_cycles_planned,
    'deployment_cycles_completed',v.deployment_cycles_completed,
    'deployed_at',v.deployed_at,'next_cycle_at',v.next_cycle_at,
    'contents',contents_json
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.process_probe_sampling_cycles(p_ship_id uuid)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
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
  active_competitors integer;
  discovered_good public.goods%ROWTYPE;
  processed integer:=0;
BEGIN
  IF uid IS NULL OR NOT EXISTS(
    SELECT 1 FROM public.ships WHERE id=p_ship_id AND player_id=uid
  ) THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  FOR probe IN
    SELECT * FROM private.ship_probe_instances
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
    IF probe.deployment_cycles_completed>=probe.deployment_cycles_planned THEN
      UPDATE private.ship_probe_instances
      SET stop_reason='planned_cycles_complete',updated_at=clock_timestamp()
      WHERE id=probe.id;
      CONTINUE;
    END IF;
    IF probe.next_cycle_at>clock_timestamp() THEN CONTINUE; END IF;

    due_cycles:=LEAST(
      probe.remaining_life_cycles,
      probe.deployment_cycles_planned-probe.deployment_cycles_completed,
      1+FLOOR(EXTRACT(EPOCH FROM(clock_timestamp()-probe.next_cycle_at))/180)::integer
    );
    SELECT * INTO modifiers FROM private.probe_research_modifiers(p_ship_id,'');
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

      SELECT GREATEST(COUNT(*)::integer,1) INTO active_competitors
      FROM private.ship_probe_instances competitors
      WHERE competitors.status='deployed' AND competitors.stop_reason IS NULL
        AND competitors.deployed_system_x=probe.deployed_system_x
        AND competitors.deployed_system_y=probe.deployed_system_y
        AND competitors.deployed_system_z=probe.deployed_system_z
        AND competitors.deployed_planet_number=probe.deployed_planet_number
        AND competitors.deployed_coordinate=probe.deployed_coordinate;

      IF random()<discovery_chance THEN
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
          ORDER BY candidates.good_code LIMIT 1;

          SELECT * INTO discovered_good FROM public.goods WHERE code=selected_good_code;
          SELECT * INTO modifiers
          FROM private.probe_research_modifiers(p_ship_id,selected_good_code);

          harvested_quantity:=quantity_min
            +FLOOR(random()*(quantity_max-quantity_min+1));
          quantity_with_bonus:=GREATEST(
            0,FLOOR(
              harvested_quantity*COALESCE(modifiers.quantity_multiplier,1)
              /SQRT(GREATEST(active_competitors,1)::numeric)
            )
          );
          available_quantity:=FLOOR(free_volume/discovered_good.cargo_volume_m3);
          collected_quantity:=LEAST(quantity_with_bonus,available_quantity);

          IF collected_quantity>0 THEN
            INSERT INTO private.ship_probe_contents(
              probe_instance_id,good_code,quantity,updated_at
            ) VALUES(probe.id,selected_good_code,collected_quantity,clock_timestamp())
            ON CONFLICT(probe_instance_id,good_code)
            DO UPDATE SET
              quantity=private.ship_probe_contents.quantity+EXCLUDED.quantity,
              updated_at=clock_timestamp();
          END IF;
        END IF;
      END IF;

      UPDATE private.ship_probe_instances
      SET remaining_life_cycles=GREATEST(0,remaining_life_cycles-1),
          cycles_completed=cycles_completed+1,
          deployment_cycles_completed=deployment_cycles_completed+1,
          next_cycle_at=next_cycle_at+interval '3 minutes',
          updated_at=clock_timestamp()
      WHERE id=probe.id;

      probe.remaining_life_cycles:=probe.remaining_life_cycles-1;
      probe.cycles_completed:=probe.cycles_completed+1;
      probe.deployment_cycles_completed:=probe.deployment_cycles_completed+1;
      probe.next_cycle_at:=probe.next_cycle_at+interval '3 minutes';
      processed:=processed+1;
      used_volume:=private.probe_content_volume(probe.id);

      IF used_volume>=probe.capacity_m3-0.000001 THEN
        UPDATE private.ship_probe_instances
        SET stop_reason='capacity_full',updated_at=clock_timestamp()
        WHERE id=probe.id;
        EXIT;
      ELSIF probe.remaining_life_cycles<=0 THEN
        UPDATE private.ship_probe_instances
        SET stop_reason='life_exhausted',updated_at=clock_timestamp()
        WHERE id=probe.id;
        EXIT;
      ELSIF probe.deployment_cycles_completed>=probe.deployment_cycles_planned THEN
        UPDATE private.ship_probe_instances
        SET stop_reason='planned_cycles_complete',updated_at=clock_timestamp()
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

CREATE OR REPLACE FUNCTION private.retrieve_probe(p_probe_instance_id uuid)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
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
  SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT * INTO probe
  FROM private.ship_probe_instances
  WHERE id=p_probe_instance_id AND ship_id=s.id AND status='deployed'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PROBE_NOT_DEPLOYED' USING ERRCODE='23514'; END IF;

  IF s.x<>probe.deployed_system_x OR s.y<>probe.deployed_system_y
     OR s.z<>probe.deployed_system_z
     OR s.planet_number<>probe.deployed_planet_number
     OR s.local_zone_coordinate IS DISTINCT FROM probe.deployed_coordinate
     OR s.space_x IS NOT NULL OR s.space_y IS NOT NULL
     OR EXISTS(SELECT 1 FROM public.ship_interplanetary_travels t
               WHERE t.ship_id=s.id AND t.completed_at IS NULL)
     OR EXISTS(SELECT 1 FROM public.ship_planetary_travels t
               WHERE t.ship_id=s.id AND t.completed_at IS NULL) THEN
    RAISE EXCEPTION 'PROBE_MUST_BE_RECOVERED_AT_DEPLOYMENT_COORDINATE'
      USING ERRCODE='23514';
  END IF;

  processed:=private.process_probe_sampling_cycles(s.id);
  UPDATE private.ship_probe_instances
  SET status='integrated',
      deployed_system_x=NULL,deployed_system_y=NULL,deployed_system_z=NULL,
      deployed_ring_index=NULL,deployed_planet_number=NULL,deployed_coordinate=NULL,
      deployed_at=NULL,next_cycle_at=NULL,
      deployment_cycles_planned=NULL,deployment_cycles_completed=0,
      stop_reason=NULL,updated_at=clock_timestamp()
  WHERE id=probe.id;

  UPDATE private.scheduled_game_events
  SET status='processed',processed_at=clock_timestamp(),last_error=NULL
  WHERE event_type='probe_sampling_cycle' AND aggregate_id=probe.id;

  RETURN jsonb_build_object(
    'probe_instance_id',probe.id,
    'remaining_life_cycles',(SELECT remaining_life_cycles
                             FROM private.ship_probe_instances WHERE id=probe.id),
    'cycles_processed_in_request',processed,'recovered',true
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.retrieve_probe(uuid) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.retrieve_probe(p_probe_instance_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  RETURN private.retrieve_probe(p_probe_instance_id);
END;
$function$;

REVOKE ALL ON FUNCTION public.retrieve_probe(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.retrieve_probe(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION private.process_due_probe_events(p_batch_size integer DEFAULT 100)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  due_event record;
  v_ship_id uuid;
  v_player_id uuid;
  v_status text;
  v_stop_reason text;
  v_next_cycle_at timestamptz;
  v_processed integer:=0;
  v_batch_size integer:=GREATEST(1,LEAST(COALESCE(p_batch_size,100),500));
BEGIN
  FOR due_event IN
    SELECT e.id,e.aggregate_id,e.player_id,e.attempt_count,e.failure_count
    FROM private.scheduled_game_events e
    WHERE e.event_type='probe_sampling_cycle'
      AND e.status='pending' AND e.scheduled_at<=clock_timestamp()
    ORDER BY e.scheduled_at,e.id
    FOR UPDATE SKIP LOCKED LIMIT v_batch_size
  LOOP
    BEGIN
      SELECT probes.ship_id,ships.player_id INTO v_ship_id,v_player_id
      FROM private.ship_probe_instances probes
      JOIN public.ships ships ON ships.id=probes.ship_id
      WHERE probes.id=due_event.aggregate_id AND probes.status='deployed';

      IF NOT FOUND THEN
        UPDATE private.scheduled_game_events
        SET status='processed',attempt_count=attempt_count+1,
            last_attempt_at=clock_timestamp(),last_error=NULL,
            processed_at=clock_timestamp()
        WHERE id=due_event.id;
      ELSE
        PERFORM set_config('request.jwt.claim.sub',v_player_id::text,true);
        PERFORM private.process_probe_sampling_cycles(v_ship_id);
        PERFORM set_config('request.jwt.claim.sub','',true);

        SELECT status,stop_reason,next_cycle_at
        INTO v_status,v_stop_reason,v_next_cycle_at
        FROM private.ship_probe_instances
        WHERE id=due_event.aggregate_id;

        IF v_status='deployed' AND v_stop_reason IS NULL THEN
          UPDATE private.scheduled_game_events
          SET status='pending',
              scheduled_at=GREATEST(v_next_cycle_at,clock_timestamp()+interval '1 second'),
              attempt_count=attempt_count+1,last_attempt_at=clock_timestamp(),
              last_error=NULL,processed_at=NULL
          WHERE id=due_event.id;
        ELSE
          UPDATE private.scheduled_game_events
          SET status='processed',attempt_count=attempt_count+1,
              last_attempt_at=clock_timestamp(),last_error=NULL,
              processed_at=clock_timestamp()
          WHERE id=due_event.id;
        END IF;
      END IF;
      v_processed:=v_processed+1;
    EXCEPTION WHEN OTHERS THEN
      PERFORM set_config('request.jwt.claim.sub','',true);
      UPDATE private.scheduled_game_events
      SET failure_count=failure_count+1,attempt_count=attempt_count+1,
          last_attempt_at=clock_timestamp(),last_error=SQLSTATE||': '||SQLERRM,
          scheduled_at=clock_timestamp()+make_interval(
            secs=>LEAST(300,(5*power(2,LEAST(failure_count,6)))::double precision)
          )
      WHERE id=due_event.id;
      v_processed:=v_processed+1;
    END;
  END LOOP;
  RETURN v_processed;
END;
$function$;

REVOKE ALL ON FUNCTION private.process_due_probe_events(integer)
  FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.get_ship_probe_status()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  v_ship_id uuid;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;
  SELECT ships.id INTO v_ship_id FROM public.ships WHERE ships.player_id=uid;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  PERFORM private.process_probe_sampling_cycles(v_ship_id);
  RETURN COALESCE((
    SELECT jsonb_agg(
      private.get_probe_instance_summary(probes.id)
        || jsonb_build_object('ready',probes.stop_reason IS NOT NULL)
      ORDER BY probes.deployed_at,probes.id
    )
    FROM private.ship_probe_instances probes
    WHERE probes.ship_id=v_ship_id AND probes.status='deployed'
  ),'[]'::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION public.get_ship_probe_status() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_ship_probe_status() TO authenticated;

DO $schedule_probe_worker$
BEGIN
  IF EXISTS(SELECT 1 FROM cron.job WHERE jobname='spacetica-probe-sampling') THEN
    PERFORM cron.unschedule('spacetica-probe-sampling');
  END IF;
  PERFORM cron.schedule(
    'spacetica-probe-sampling','5 seconds',
    'SELECT private.process_due_probe_events(100);'
  );
END;
$schedule_probe_worker$;
