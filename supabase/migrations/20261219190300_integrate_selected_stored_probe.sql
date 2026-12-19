
-- Keep aggregate purchases separate from individually stored probe units.
CREATE OR REPLACE FUNCTION private.integrate_probe_to_mdas(
  p_probe_code text,p_quantity integer
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  s public.ships%ROWTYPE;
  g public.goods%ROWTYPE;
  spec private.probe_specifications%ROWTYPE;
  stock_quantity integer:=0;
  free_slots integer:=0;
  integrated integer:=0;
  slot record;
  instance_id uuid;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
  IF p_quantity IS NULL OR p_quantity<=0 OR p_quantity>10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE='22023';
  END IF;

  SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT * INTO g FROM public.goods
  WHERE code=p_probe_code AND probe_type IS NOT NULL FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PROBE_NOT_AVAILABLE' USING ERRCODE='22023'; END IF;

  SELECT * INTO spec FROM private.probe_specifications
  WHERE probe_code=p_probe_code;
  IF NOT FOUND THEN RAISE EXCEPTION 'PROBE_SPECIFICATION_MISSING' USING ERRCODE='23514'; END IF;

  SELECT quantity INTO stock_quantity
  FROM public.ship_probe_inventory
  WHERE ship_id=s.id AND probe_code=p_probe_code FOR UPDATE;
  IF NOT FOUND THEN stock_quantity:=0; END IF;

  IF stock_quantity<p_quantity THEN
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
    INSERT INTO private.ship_probe_instances(
      ship_id,probe_code,status,life_capacity_cycles,
      remaining_life_cycles,cycles_completed,capacity_m3
    )
    VALUES(
      s.id,g.code,'integrated',spec.life_capacity_cycles,
      spec.life_capacity_cycles,0,spec.payload_capacity_m3
    ) RETURNING id INTO instance_id;

    INSERT INTO public.ship_mdas_probe_slots(
      module_id,slot_number,probe_code,probe_instance_id
    ) VALUES(slot.module_id,slot.slot_number,g.code,instance_id);

    integrated:=integrated+1;
  END LOOP;

  IF integrated<>p_quantity THEN
    RAISE EXCEPTION 'MDAS_CAPACITY_CHANGED_RETRY' USING ERRCODE='40001';
  END IF;

  IF stock_quantity=integrated THEN
    DELETE FROM public.ship_probe_inventory
    WHERE ship_id=s.id AND probe_code=g.code;
  ELSE
    UPDATE public.ship_probe_inventory
    SET quantity=quantity-integrated,updated_at=clock_timestamp()
    WHERE ship_id=s.id AND probe_code=g.code;
  END IF;

  RETURN jsonb_build_object(
    'probe_code',g.code,'probe_type',g.probe_type,
    'quantity_integrated',integrated,'quantity_remaining',stock_quantity-integrated
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.integrate_stored_probe_to_mdas(
  p_probe_instance_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  s public.ships%ROWTYPE;
  probe private.ship_probe_instances%ROWTYPE;
  good public.goods%ROWTYPE;
  slot record;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;

  SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT instances.* INTO probe
  FROM private.ship_probe_instances instances
  WHERE instances.id=p_probe_instance_id
    AND instances.ship_id=s.id
    AND instances.status='stored'
  FOR UPDATE;

  IF NOT FOUND THEN RAISE EXCEPTION 'STORED_PROBE_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  IF probe.remaining_life_cycles<=0 THEN
    RAISE EXCEPTION 'PROBE_LIFE_EXHAUSTED' USING ERRCODE='23514';
  END IF;

  SELECT * INTO good FROM public.goods WHERE code=probe.probe_code;
  IF NOT FOUND OR good.probe_type IS NULL THEN
    RAISE EXCEPTION 'PROBE_NOT_AVAILABLE' USING ERRCODE='22023';
  END IF;

  SELECT m.id AS module_id,available.slot_number
  INTO slot
  FROM public.ship_modules m
  JOIN public.ship_module_catalog c ON c.module_code=m.module_code
  CROSS JOIN LATERAL generate_series(
    1,LEAST(5,GREATEST(0,COALESCE(NULLIF(c.properties->>'probe_capacity','')::integer,0)))
  ) available(slot_number)
  WHERE m.ship_id=s.id AND c.family='mdas'
    AND COALESCE(c.properties->'supported_probe_types','[]'::jsonb) ? good.probe_type
    AND NOT EXISTS(
      SELECT 1 FROM public.ship_mdas_probe_slots occupied
      WHERE occupied.module_id=m.id AND occupied.slot_number=available.slot_number
    )
  ORDER BY m.installed_at,m.id,available.slot_number
  LIMIT 1
  FOR UPDATE OF m;

  IF NOT FOUND THEN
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
        AND COALESCE(c.properties->'supported_probe_types','[]'::jsonb) ? good.probe_type
    ) THEN
      RAISE EXCEPTION 'MDAS_PROBE_TYPE_UNSUPPORTED' USING ERRCODE='23514';
    END IF;
    RAISE EXCEPTION 'MDAS_CAPACITY_EXCEEDED' USING ERRCODE='23514';
  END IF;

  UPDATE private.ship_probe_instances
  SET status='integrated',updated_at=clock_timestamp()
  WHERE id=probe.id;

  INSERT INTO public.ship_mdas_probe_slots(
    module_id,slot_number,probe_code,probe_instance_id
  ) VALUES(slot.module_id,slot.slot_number,probe.probe_code,probe.id);

  RETURN jsonb_build_object(
    'probe_instance_id',probe.id,'probe_code',probe.probe_code,
    'slot_number',slot.slot_number,'module_id',slot.module_id
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.integrate_probe_to_mdas(text,integer)
  FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.integrate_stored_probe_to_mdas(uuid)
  FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION private.integrate_probe_to_mdas(text,integer)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.integrate_stored_probe_to_mdas(p_probe_instance_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  RETURN private.integrate_stored_probe_to_mdas(p_probe_instance_id);
END;
$function$;

REVOKE ALL ON FUNCTION public.integrate_stored_probe_to_mdas(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.integrate_stored_probe_to_mdas(uuid) TO authenticated;

NOTIFY pgrst,'reload schema';
