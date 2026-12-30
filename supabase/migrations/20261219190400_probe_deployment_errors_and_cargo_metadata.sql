
CREATE OR REPLACE FUNCTION private.deploy_probe(p_probe_instance_id uuid)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  s public.ships%ROWTYPE;
  probe private.ship_probe_instances%ROWTYPE;
  ring smallint;
  interval_seconds integer;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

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

  IF EXISTS(
    SELECT 1 FROM private.ship_probe_contents
    WHERE probe_instance_id=probe.id
  ) THEN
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

CREATE OR REPLACE FUNCTION private.get_probe_instance_summary(p_probe_instance_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v private.ship_probe_instances%ROWTYPE;
  g public.goods%ROWTYPE;
  used_volume numeric(12,6);
  contents_json jsonb;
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

  RETURN jsonb_build_object(
    'id',v.id,'probe_code',g.code,'probe_name',g.name,'probe_type',g.probe_type,
    'cargo_volume_m3',g.cargo_volume_m3,
    'status',v.status,'remaining_life_cycles',v.remaining_life_cycles,
    'life_capacity_cycles',v.life_capacity_cycles,'cycles_completed',v.cycles_completed,
    'capacity_m3',v.capacity_m3,'used_capacity_m3',used_volume,
    'free_capacity_m3',GREATEST(0,v.capacity_m3-used_volume),
    'stop_reason',v.stop_reason,'deployed_ring_index',v.deployed_ring_index,
    'deployed_system_x',v.deployed_system_x,'deployed_system_y',v.deployed_system_y,
    'deployed_system_z',v.deployed_system_z,'deployed_at',v.deployed_at,
    'next_cycle_at',v.next_cycle_at,'contents',contents_json
  );
END;
$function$;

NOTIFY pgrst,'reload schema';
