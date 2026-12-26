-- Extend analysis probe life while limiting each launch to five cycles.
-- Preserve already completed lifetime cycles for existing integrated/stored probes.
update private.probe_specifications
set life_capacity_cycles = 50,
    updated_at = clock_timestamp()
where probe_code = 'analysis_probe';

update private.ship_probe_instances
set life_capacity_cycles = 50,
    remaining_life_cycles = case
      when remaining_life_cycles > 0
        then least(50, remaining_life_cycles + greatest(0, 50 - life_capacity_cycles))
      else 0
    end,
    updated_at = clock_timestamp()
where status in ('integrated', 'stored')
  and life_capacity_cycles < 50;

-- This selection weight produces 2% cumulative Petreoro probability over
-- a full five-cycle launch in ring 1 at the configured 35% global discovery rate.
update private.probe_resource_discovery_profiles
set selection_weight =
      250 * ((1 - power(0.98::numeric, 0.2)) / 0.35)
          / (1 - ((1 - power(0.98::numeric, 0.2)) / 0.35)),
    quantity_min = 25,
    quantity_max = 75,
    updated_at = clock_timestamp()
where good_code = 'petreoro'
  and ring_index = 1;

create or replace function private.deploy_probe(p_probe_instance_id uuid, p_cycles integer)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
DECLARE
  uid uuid:=auth.uid();
  s public.ships%ROWTYPE;
  probe private.ship_probe_instances%ROWTYPE;
  ring smallint;
  interval_seconds integer;
  v_deployed_at timestamptz := clock_timestamp();
  v_next_cycle_at timestamptz;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT * INTO s
  FROM public.ships
  WHERE player_id=uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  IF s.local_zone_coordinate IS NULL
     OR s.local_zone_coordinate !~ '^[A-F]([1-9]|1[0-2])$'
     OR s.space_x IS NOT NULL
     OR s.space_y IS NOT NULL
     OR EXISTS (
       SELECT 1 FROM public.ship_interplanetary_travels t
       WHERE t.ship_id=s.id AND t.completed_at IS NULL
     )
     OR EXISTS (
       SELECT 1 FROM public.ship_planetary_travels t
       WHERE t.ship_id=s.id AND t.completed_at IS NULL
     ) THEN
    RAISE EXCEPTION 'PROBE_DEPLOYMENT_REQUIRES_INTERPLANETARY_COORDINATE'
      USING ERRCODE='23514';
  END IF;

  IF NOT EXISTS(
    SELECT 1
    FROM public.ship_modules m
    JOIN public.ship_module_catalog c ON c.module_code=m.module_code
    WHERE m.ship_id=s.id AND c.family='mdas'
  ) THEN
    RAISE EXCEPTION 'MDAS_NOT_INSTALLED' USING ERRCODE='23514';
  END IF;

  SELECT instances.* INTO probe
  FROM private.ship_probe_instances instances
  JOIN public.ship_mdas_probe_slots slots
    ON slots.probe_instance_id=instances.id
  JOIN public.ship_modules modules ON modules.id=slots.module_id
  JOIN public.ship_module_catalog catalog
    ON catalog.module_code=modules.module_code
  JOIN public.goods goods ON goods.code=instances.probe_code
  WHERE instances.id=p_probe_instance_id
    AND instances.ship_id=s.id
    AND instances.status='integrated'
    AND catalog.family='mdas'
    AND COALESCE(catalog.properties->'supported_probe_types','[]'::jsonb)
      ? goods.probe_type
  FOR UPDATE OF instances;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PROBE_NOT_IN_COMPATIBLE_MDAS' USING ERRCODE='23514';
  END IF;

  IF probe.remaining_life_cycles<=0 THEN
    RAISE EXCEPTION 'PROBE_LIFE_EXHAUSTED' USING ERRCODE='23514';
  END IF;

  IF p_cycles IS NULL OR p_cycles<1
     OR p_cycles>LEAST(5,probe.remaining_life_cycles) THEN
    RAISE EXCEPTION 'INVALID_PROBE_CYCLE_COUNT' USING ERRCODE='22023';
  END IF;

  IF EXISTS(
    SELECT 1 FROM private.ship_probe_contents
    WHERE probe_instance_id=probe.id
  ) THEN
    RAISE EXCEPTION 'PROBE_MUST_BE_UNLOADED_BEFORE_DEPLOYMENT'
      USING ERRCODE='23514';
  END IF;

  ring:=private.galactic_ring_number(s.x,s.y,s.z);

  SELECT specifications.sampling_interval_seconds
  INTO interval_seconds
  FROM private.probe_specifications specifications
  WHERE specifications.probe_code=probe.probe_code;

  IF NOT FOUND OR interval_seconds IS NULL THEN
    RAISE EXCEPTION 'PROBE_SPECIFICATION_MISSING' USING ERRCODE='23514';
  END IF;

  v_next_cycle_at:=v_deployed_at+make_interval(secs=>interval_seconds);

  UPDATE private.ship_probe_instances
  SET status='deployed',
      deployed_system_x=s.x,
      deployed_system_y=s.y,
      deployed_system_z=s.z,
      deployed_ring_index=ring,
      deployed_planet_number=s.planet_number,
      deployed_coordinate=s.local_zone_coordinate,
      deployed_at=v_deployed_at,
      next_cycle_at=v_next_cycle_at,
      deployment_cycles_planned=p_cycles,
      deployment_cycles_completed=0,
      stop_reason=NULL,
      updated_at=clock_timestamp()
  WHERE id=probe.id;

  INSERT INTO private.scheduled_game_events(
    event_type,aggregate_id,player_id,scheduled_at,payload
  )
  VALUES(
    'probe_sampling_cycle',
    probe.id,
    uid,
    v_next_cycle_at,
    jsonb_build_object('ship_id',s.id)
  )
  ON CONFLICT(event_type,aggregate_id)
  DO UPDATE SET
    player_id=EXCLUDED.player_id,
    scheduled_at=EXCLUDED.scheduled_at,
    payload=EXCLUDED.payload,
    status='pending',
    attempt_count=0,
    failure_count=0,
    last_attempt_at=NULL,
    last_error=NULL,
    processed_at=NULL;

  RETURN jsonb_build_object(
    'probe_instance_id',probe.id,
    'status','deployed',
    'system_x',s.x,
    'system_y',s.y,
    'system_z',s.z,
    'planet_number',s.planet_number,
    'coordinate',s.local_zone_coordinate,
    'ring_index',ring,
    'planned_cycles',p_cycles,
    'next_cycle_at',v_next_cycle_at
  );
END;
$function$;
