-- Rescue scanning consumes the existing probe life and sampling cadence.
ALTER TABLE private.ship_probe_instances
  ADD COLUMN IF NOT EXISTS rescue_scan_ready_at timestamptz;

CREATE OR REPLACE FUNCTION private.has_installed_rescue_probe(p_ship_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.ship_mdas_probe_slots slots
    JOIN private.ship_probe_instances probes ON probes.id = slots.probe_instance_id
    JOIN public.goods goods ON goods.code = probes.probe_code
    JOIN public.ship_modules modules ON modules.id = slots.module_id
    WHERE modules.ship_id = p_ship_id
      AND goods.probe_type = 'rescue'
      AND probes.status = 'integrated'
  );
$function$;

CREATE OR REPLACE FUNCTION private.scan_rescue_mission(p_mission_id uuid, p_source text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_probe private.ship_probe_instances%ROWTYPE;
  v_player_mission public.ship_rescue_missions%ROWTYPE;
  v_npc_mission public.planetary_demand_missions%ROWTYPE;
  v_npc_detail public.planetary_npc_rescue_details%ROWTYPE;
  v_ring smallint;
  v_base_probability numeric;
  v_research record;
  v_probability numeric;
  v_found boolean;
  v_now timestamptz := clock_timestamp();
  v_next_scan_at timestamptz;
  v_interval_seconds integer;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_mission_id IS NULL OR p_source IS NULL OR p_source NOT IN ('ship', 'npc') THEN
    RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_ship.local_zone_coordinate IS NOT NULL
     OR v_ship.local_zone_trip_id IS NOT NULL
     OR v_ship.local_zone_planetary_trip_id IS NOT NULL
     OR v_ship.space_x IS NOT NULL OR v_ship.space_y IS NOT NULL
     OR EXISTS (
       SELECT 1 FROM public.ship_planetary_travels t
       WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
     )
     OR EXISTS (
       SELECT 1 FROM public.ship_interplanetary_travels t
       WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
     ) THEN
    RAISE EXCEPTION 'RESCUE_SCAN_REQUIRES_DOCKED_PLANET' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_rescue_missions r
    WHERE r.status = 'accepted' AND r.rescuer_ship_id = v_ship.id
  ) OR EXISTS (
    SELECT 1 FROM public.planetary_npc_rescue_details d
    WHERE d.target_status = 'towed' AND d.towed_by_ship_id = v_ship.id
  ) THEN
    RAISE EXCEPTION 'RESCUE_TOW_CAPACITY_OCCUPIED' USING ERRCODE = '55000';
  END IF;

  SELECT probes.* INTO v_probe
  FROM public.ship_mdas_probe_slots slots
  JOIN private.ship_probe_instances probes ON probes.id = slots.probe_instance_id
  JOIN public.ship_modules modules ON modules.id = slots.module_id
  JOIN public.goods goods ON goods.code = probes.probe_code
  WHERE modules.ship_id = v_ship.id
    AND goods.probe_type = 'rescue'
    AND probes.status = 'integrated'
  ORDER BY modules.installed_at, modules.id, slots.slot_number
  LIMIT 1
  FOR UPDATE OF probes;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESCUE_PROBE_REQUIRED' USING ERRCODE = '55000';
  END IF;
  IF v_probe.remaining_life_cycles <= 0 THEN
    RAISE EXCEPTION 'PROBE_LIFE_EXHAUSTED' USING ERRCODE = '55000';
  END IF;
  IF v_probe.rescue_scan_ready_at IS NOT NULL
     AND v_probe.rescue_scan_ready_at > v_now THEN
    RAISE EXCEPTION 'RESCUE_PROBE_COOLDOWN: %', v_probe.rescue_scan_ready_at
      USING ERRCODE = '55000';
  END IF;

  SELECT specifications.sampling_interval_seconds
  INTO v_interval_seconds
  FROM private.probe_specifications specifications
  WHERE specifications.probe_code = v_probe.probe_code;
  IF NOT FOUND OR v_interval_seconds IS NULL OR v_interval_seconds <= 0 THEN
    RAISE EXCEPTION 'PROBE_SPECIFICATION_MISSING' USING ERRCODE = '23514';
  END IF;

  v_ring := private.galactic_ring_number(v_ship.x, v_ship.y, v_ship.z);
  SELECT config.discovery_probability
  INTO v_base_probability
  FROM private.probe_ring_sampling_config config
  WHERE config.ring_index = v_ring;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PROBE_RING_CONFIGURATION_MISSING' USING ERRCODE = '23514';
  END IF;

  SELECT * INTO v_research
  FROM private.probe_research_modifiers(v_ship.id, '');
  v_probability := LEAST(
    0.95,
    v_base_probability + COALESCE(v_research.discovery_chance_bonus, 0)
  );

  IF p_source = 'ship' THEN
    SELECT r.* INTO v_player_mission
    FROM public.ship_rescue_missions r
    JOIN public.ship_rescue_mission_acceptances a
      ON a.mission_id = r.id AND a.player_id = v_user_id
    WHERE r.id = p_mission_id
      AND r.status = 'available'
      AND r.stranded_player_id <> v_user_id
      AND r.stranded_at + interval '3 hours' > v_now
      AND r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
      AND r.reference_planet_number = v_ship.planet_number
    FOR UPDATE OF r;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED' USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
      SELECT 1 FROM public.ship_rescue_mission_acceptances a
      WHERE a.mission_id = p_mission_id
        AND a.player_id = v_user_id
        AND a.scanned_at IS NOT NULL
    ) THEN
      RETURN jsonb_build_object(
        'mission_id', p_mission_id, 'mission_type', 'ship_rescue',
        'found', true, 'coordinate', v_player_mission.coordinate,
        'side', v_player_mission.side,
        'remaining_life_cycles', v_probe.remaining_life_cycles
      );
    END IF;
  ELSE
    SELECT m.* INTO v_npc_mission
    FROM public.planetary_demand_missions m
    WHERE m.id = p_mission_id
      AND m.mission_type = 'npc_rescue'
      AND m.status = 'accepted'
      AND m.player_id = v_user_id
      AND m.system_x = v_ship.x AND m.system_y = v_ship.y AND m.system_z = v_ship.z
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED' USING ERRCODE = '55000';
    END IF;

    SELECT d.* INTO v_npc_detail
    FROM public.planetary_npc_rescue_details d
    WHERE d.mission_id = p_mission_id
      AND d.target_status = 'available'
      AND d.reference_planet_number = v_ship.planet_number
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'NPC_RESCUE_TARGET_NOT_AVAILABLE' USING ERRCODE = '55000';
    END IF;

    IF v_npc_detail.scanned_at IS NOT NULL THEN
      RETURN jsonb_build_object(
        'mission_id', p_mission_id, 'mission_type', 'npc_rescue',
        'found', true, 'coordinate', v_npc_detail.coordinate,
        'side', v_npc_detail.side,
        'remaining_life_cycles', v_probe.remaining_life_cycles
      );
    END IF;
  END IF;

  v_found := random() < v_probability;
  v_next_scan_at := v_now + make_interval(secs => v_interval_seconds);

  UPDATE private.ship_probe_instances
  SET remaining_life_cycles = GREATEST(0, remaining_life_cycles - 1),
      cycles_completed = cycles_completed + 1,
      rescue_scan_ready_at = v_next_scan_at,
      stop_reason = CASE
        WHEN remaining_life_cycles <= 1 THEN 'life_exhausted'
        ELSE stop_reason
      END,
      updated_at = v_now
  WHERE id = v_probe.id
  RETURNING * INTO v_probe;

  IF v_found AND p_source = 'ship' THEN
    UPDATE public.ship_rescue_mission_acceptances
    SET scanned_at = COALESCE(scanned_at, v_now)
    WHERE mission_id = p_mission_id AND player_id = v_user_id;
  ELSIF v_found AND p_source = 'npc' THEN
    UPDATE public.planetary_npc_rescue_details
    SET scanned_at = COALESCE(scanned_at, v_now)
    WHERE mission_id = p_mission_id;
  END IF;

  RETURN jsonb_build_object(
    'mission_id', p_mission_id,
    'mission_type', CASE WHEN p_source = 'ship' THEN 'ship_rescue' ELSE 'npc_rescue' END,
    'found', v_found,
    'coordinate', CASE
      WHEN NOT v_found THEN NULL
      WHEN p_source = 'ship' THEN v_player_mission.coordinate
      ELSE v_npc_detail.coordinate
    END,
    'side', CASE
      WHEN NOT v_found THEN NULL
      WHEN p_source = 'ship' THEN v_player_mission.side
      ELSE v_npc_detail.side
    END,
    'discovery_probability', v_probability,
    'remaining_life_cycles', v_probe.remaining_life_cycles,
    'next_scan_at', v_next_scan_at
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.dock_rescue_mission(p_mission_id uuid, p_source text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_player_mission public.ship_rescue_missions%ROWTYPE;
  v_npc_mission public.planetary_demand_missions%ROWTYPE;
  v_npc_detail public.planetary_npc_rescue_details%ROWTYPE;
  v_target_x smallint;
  v_target_y smallint;
  v_target_z smallint;
  v_reference_planet smallint;
  v_coordinate text;
  v_side text;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_mission_id IS NULL OR p_source IS NULL OR p_source NOT IN ('ship', 'npc') THEN
    RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE' USING ERRCODE = '22023';
  END IF;

  SELECT s.* INTO v_ship
  FROM public.ships s
  WHERE s.player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_rescue_missions r
    WHERE r.status = 'accepted' AND r.rescuer_ship_id = v_ship.id
  ) OR EXISTS (
    SELECT 1 FROM public.planetary_npc_rescue_details d
    WHERE d.target_status = 'towed' AND d.towed_by_ship_id = v_ship.id
  ) THEN
    RAISE EXCEPTION 'RESCUE_TOW_CAPACITY_OCCUPIED' USING ERRCODE = '55000';
  END IF;

  IF NOT private.has_installed_rescue_probe(v_ship.id) THEN
    RAISE EXCEPTION 'RESCUE_PROBE_REQUIRED' USING ERRCODE = '55000';
  END IF;

  IF p_source = 'ship' THEN
    SELECT r.* INTO v_player_mission
    FROM public.ship_rescue_missions r
    WHERE r.id = p_mission_id
      AND r.status = 'available'
      AND r.system_x = v_ship.x
      AND r.system_y = v_ship.y
      AND r.system_z = v_ship.z
      AND r.reference_planet_number = v_ship.planet_number
      AND r.stranded_player_id <> v_user_id
      AND r.stranded_at + interval '3 hours' > clock_timestamp()
      AND EXISTS (
        SELECT 1 FROM public.ship_rescue_mission_acceptances a
        WHERE a.mission_id = r.id
          AND a.player_id = v_user_id
          AND a.scanned_at IS NOT NULL
      )
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED' USING ERRCODE = '55000';
    END IF;

    v_target_x := v_player_mission.system_x;
    v_target_y := v_player_mission.system_y;
    v_target_z := v_player_mission.system_z;
    v_reference_planet := v_player_mission.reference_planet_number;
    v_coordinate := v_player_mission.coordinate;
    v_side := v_player_mission.side;
  ELSE
    SELECT m.* INTO v_npc_mission
    FROM public.planetary_demand_missions m
    WHERE m.id = p_mission_id
      AND m.mission_type = 'npc_rescue'
      AND m.status = 'accepted'
      AND m.player_id = v_user_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED' USING ERRCODE = '55000';
    END IF;

    SELECT d.* INTO v_npc_detail
    FROM public.planetary_npc_rescue_details d
    WHERE d.mission_id = v_npc_mission.id
      AND d.target_status = 'available'
      AND d.scanned_at IS NOT NULL
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'NPC_RESCUE_TARGET_NOT_AVAILABLE' USING ERRCODE = '55000';
    END IF;

    v_target_x := v_npc_mission.system_x;
    v_target_y := v_npc_mission.system_y;
    v_target_z := v_npc_mission.system_z;
    v_reference_planet := v_npc_detail.reference_planet_number;
    v_coordinate := v_npc_detail.coordinate;
    v_side := v_npc_detail.side;
  END IF;

  IF (v_ship.x, v_ship.y, v_ship.z) IS DISTINCT FROM
     (v_target_x, v_target_y, v_target_z)
     OR v_ship.planet_number <> v_reference_planet
     OR v_ship.local_zone_side IS DISTINCT FROM v_side
     OR v_ship.local_zone_coordinate IS DISTINCT FROM v_coordinate
     OR v_ship.local_zone_trip_id IS NULL THEN
    RAISE EXCEPTION 'RESCUE_COORDINATE_NOT_REACHED' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_interplanetary_travels t
    WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
  ) OR EXISTS (
    SELECT 1 FROM public.ship_planetary_travels t
    WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'SHIP_ALREADY_IN_TRANSIT' USING ERRCODE = '55000';
  END IF;

  IF p_source = 'ship' THEN
    UPDATE public.ship_rescue_missions
    SET status = 'accepted',
        accepted_by_player_id = v_user_id,
        accepted_at = clock_timestamp(),
        rescuer_ship_id = v_ship.id
    WHERE id = v_player_mission.id;
    RETURN jsonb_build_object(
      'mission_id', v_player_mission.id,
      'rescuer_ship_id', v_ship.id,
      'towing', true,
      'source', 'ship'
    );
  END IF;

  UPDATE public.planetary_npc_rescue_details
  SET target_status = 'towed',
      towed_by_ship_id = v_ship.id,
      towed_at = clock_timestamp()
  WHERE mission_id = v_npc_mission.id;

  RETURN jsonb_build_object(
    'mission_id', v_npc_mission.id,
    'rescuer_ship_id', v_ship.id,
    'target_status', 'towed',
    'towing', true,
    'source', 'npc'
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.prevent_rescue_probe_detachment_while_towing()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_ship_id uuid;
  v_player_id uuid;
  v_probe_type text;
BEGIN
  IF TG_OP = 'UPDATE'
     AND OLD.module_id IS NOT DISTINCT FROM NEW.module_id
     AND OLD.probe_instance_id IS NOT DISTINCT FROM NEW.probe_instance_id THEN
    RETURN NEW;
  END IF;

  SELECT probes.ship_id, goods.probe_type
  INTO v_ship_id, v_probe_type
  FROM private.ship_probe_instances probes
  JOIN public.goods goods ON goods.code = probes.probe_code
  WHERE probes.id = OLD.probe_instance_id;

  IF v_ship_id IS NULL OR v_probe_type IS DISTINCT FROM 'rescue' THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;

  SELECT ships.player_id INTO v_player_id
  FROM public.ships ships
  WHERE ships.id = v_ship_id
  FOR UPDATE;

  IF EXISTS (
    SELECT 1 FROM public.ship_rescue_missions r
    WHERE r.status = 'accepted' AND r.rescuer_ship_id = v_ship_id
  ) OR EXISTS (
    SELECT 1 FROM public.planetary_npc_rescue_details d
    WHERE d.target_status = 'towed' AND d.towed_by_ship_id = v_ship_id
  ) OR EXISTS (
    SELECT 1
    FROM public.ship_rescue_mission_acceptances a
    JOIN public.ship_rescue_missions r ON r.id = a.mission_id
    WHERE a.player_id = v_player_id
      AND a.scanned_at IS NOT NULL
      AND r.status = 'available'
      AND r.stranded_at + interval '3 hours' > clock_timestamp()
  ) OR EXISTS (
    SELECT 1
    FROM public.planetary_npc_rescue_details d
    JOIN public.planetary_demand_missions m ON m.id = d.mission_id
    WHERE m.player_id = v_player_id
      AND m.mission_type = 'npc_rescue'
      AND m.status = 'accepted'
      AND d.target_status = 'available'
      AND d.scanned_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'RESCUE_PROBE_LOCKED_WHILE_TOWING'
      USING ERRCODE = '55000';
  END IF;

  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_ship_rescue_missions_board()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_board jsonb;
  v_available jsonb;
  v_active jsonb;
  v_targets jsonb;
  v_npc_board jsonb;
  v_npc_active jsonb;
  v_ship public.ships%ROWTYPE;
  v_has_functional_probe boolean;
  v_has_installed_probe boolean;
  v_next_scan_at timestamptz;
BEGIN
  v_board := private.get_ship_rescue_missions_board();
  v_npc_board := private.get_planetary_npc_rescue_mission_board();

  SELECT s.* INTO v_ship FROM public.ships s WHERE s.player_id = auth.uid();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  v_has_functional_probe := private.has_functional_rescue_probe(v_ship.id);
  v_has_installed_probe := private.has_installed_rescue_probe(v_ship.id);

  SELECT probes.rescue_scan_ready_at INTO v_next_scan_at
  FROM public.ship_mdas_probe_slots slots
  JOIN private.ship_probe_instances probes ON probes.id = slots.probe_instance_id
  JOIN public.ship_modules modules ON modules.id = slots.module_id
  JOIN public.goods goods ON goods.code = probes.probe_code
  WHERE modules.ship_id = v_ship.id
    AND goods.probe_type = 'rescue'
    AND probes.status = 'integrated'
  ORDER BY modules.installed_at, modules.id, slots.slot_number
  LIMIT 1;

  SELECT COALESCE(jsonb_agg(m.value || jsonb_build_object(
    'mission_type', 'ship_rescue',
    'coordinate', NULL,
    'side', NULL
  )), '[]'::jsonb)
  INTO v_available
  FROM jsonb_array_elements(COALESCE(v_board->'available_rescue_missions','[]'::jsonb)) m(value);

  SELECT COALESCE(jsonb_agg(
    m.value || jsonb_build_object(
      'mission_type', 'ship_rescue',
      'coordinate', CASE WHEN a.scanned_at IS NOT NULL THEN r.coordinate ELSE NULL END,
      'side', CASE WHEN a.scanned_at IS NOT NULL THEN r.side ELSE NULL END,
      'can_scan', (
        a.scanned_at IS NULL AND v_has_functional_probe
        AND (v_next_scan_at IS NULL OR v_next_scan_at <= clock_timestamp())
        AND v_ship.x = r.system_x AND v_ship.y = r.system_y AND v_ship.z = r.system_z
        AND v_ship.planet_number = r.reference_planet_number
        AND v_ship.local_zone_coordinate IS NULL
        AND v_ship.local_zone_trip_id IS NULL
        AND v_ship.local_zone_planetary_trip_id IS NULL
        AND v_ship.space_x IS NULL AND v_ship.space_y IS NULL
        AND NOT EXISTS (SELECT 1 FROM public.ship_planetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
        AND NOT EXISTS (SELECT 1 FROM public.ship_interplanetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
      ),
      'next_scan_at', v_next_scan_at,
      'returning', (
        COALESCE((m.value->>'towing')::boolean, false)
        AND EXISTS (
          SELECT 1 FROM public.ship_interplanetary_travels active_trip
          WHERE active_trip.ship_id = v_ship.id
            AND active_trip.completed_at IS NULL
        )
      ),
      'can_dock', (
        a.scanned_at IS NOT NULL AND v_has_installed_probe
        AND v_ship.x = r.system_x AND v_ship.y = r.system_y AND v_ship.z = r.system_z
        AND v_ship.planet_number = r.reference_planet_number
        AND v_ship.local_zone_side = r.side
        AND v_ship.local_zone_coordinate = r.coordinate
        AND v_ship.local_zone_trip_id IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM public.ship_interplanetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
        AND NOT EXISTS (SELECT 1 FROM public.ship_planetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
      )
    )
    ORDER BY m.ordinality
  ), '[]'::jsonb)
  INTO v_active
  FROM jsonb_array_elements(COALESCE(v_board->'active_rescue_missions','[]'::jsonb))
    WITH ORDINALITY m(value, ordinality)
  JOIN public.ship_rescue_mission_acceptances a
    ON a.mission_id = (m.value->>'id')::uuid AND a.player_id = auth.uid()
  JOIN public.ship_rescue_missions r ON r.id = a.mission_id;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'coordinate', r.coordinate,
    'side', r.side,
    'reference_planet_number', r.reference_planet_number,
    'mission_type', 'ship_rescue'
  ) ORDER BY r.stranded_at, r.id), '[]'::jsonb)
  INTO v_targets
  FROM public.ship_rescue_missions r
  JOIN public.ship_rescue_mission_acceptances a
    ON a.mission_id = r.id AND a.player_id = auth.uid()
  WHERE v_has_installed_probe
    AND a.scanned_at IS NOT NULL
    AND r.status = 'available'
    AND r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
    AND r.stranded_at + interval '3 hours' > clock_timestamp();

  SELECT COALESCE(jsonb_agg(
    m.value || jsonb_build_object(
      'coordinate', CASE WHEN d.scanned_at IS NOT NULL THEN d.coordinate ELSE NULL END,
      'side', CASE WHEN d.scanned_at IS NOT NULL THEN d.side ELSE NULL END,
      'can_scan', (
        d.target_status = 'available' AND d.scanned_at IS NULL
        AND v_has_functional_probe
        AND (v_next_scan_at IS NULL OR v_next_scan_at <= clock_timestamp())
        AND v_ship.x = (m.value->>'system_x')::smallint
        AND v_ship.y = (m.value->>'system_y')::smallint
        AND v_ship.z = (m.value->>'system_z')::smallint
        AND v_ship.planet_number = d.reference_planet_number
        AND v_ship.local_zone_coordinate IS NULL
        AND v_ship.local_zone_trip_id IS NULL
        AND v_ship.local_zone_planetary_trip_id IS NULL
        AND v_ship.space_x IS NULL AND v_ship.space_y IS NULL
        AND NOT EXISTS (SELECT 1 FROM public.ship_planetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
        AND NOT EXISTS (SELECT 1 FROM public.ship_interplanetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
      ),
      'next_scan_at', v_next_scan_at,
      'can_dock', (
        d.target_status = 'available' AND d.scanned_at IS NOT NULL
        AND v_has_installed_probe
        AND v_ship.x = (m.value->>'system_x')::smallint
        AND v_ship.y = (m.value->>'system_y')::smallint
        AND v_ship.z = (m.value->>'system_z')::smallint
        AND v_ship.planet_number = d.reference_planet_number
        AND v_ship.local_zone_side = d.side
        AND v_ship.local_zone_coordinate = d.coordinate
        AND v_ship.local_zone_trip_id IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM public.ship_planetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
        AND NOT EXISTS (SELECT 1 FROM public.ship_interplanetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
      )
    )
    ORDER BY m.ordinality
  ), '[]'::jsonb)
  INTO v_npc_active
  FROM jsonb_array_elements(COALESCE(v_npc_board->'active_npc_rescue_missions','[]'::jsonb))
    WITH ORDINALITY m(value, ordinality)
  JOIN public.planetary_npc_rescue_details d
    ON d.mission_id = (m.value->>'id')::uuid;

  SELECT COALESCE(v_targets,'[]'::jsonb) || COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'id', m.id,
      'coordinate', d.coordinate,
      'side', d.side,
      'reference_planet_number', d.reference_planet_number,
      'mission_type', 'npc_rescue'
    ) ORDER BY m.accepted_at, m.id)
    FROM public.planetary_demand_missions m
    JOIN public.planetary_npc_rescue_details d ON d.mission_id = m.id
    WHERE v_has_installed_probe
      AND m.mission_type = 'npc_rescue'
      AND m.status = 'accepted'
      AND m.player_id = auth.uid()
      AND d.target_status = 'available'
      AND d.scanned_at IS NOT NULL
      AND m.system_x = v_ship.x AND m.system_y = v_ship.y AND m.system_z = v_ship.z
  ), '[]'::jsonb)
  INTO v_targets;

  RETURN jsonb_set(
    jsonb_set(
      jsonb_set(
        v_board,
        '{available_rescue_missions}', COALESCE(v_available,'[]'::jsonb), true
      ),
      '{active_rescue_missions}', COALESCE(v_active,'[]'::jsonb), true
    ),
    '{rescue_targets}', COALESCE(v_targets,'[]'::jsonb), true
  ) || jsonb_build_object(
    'active_npc_rescue_missions', COALESCE(v_npc_active,'[]'::jsonb),
    'rescue_probe_installed', v_has_installed_probe
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.discard_broken_stored_probe(p_probe_instance_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_probe private.ship_probe_instances%ROWTYPE;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_probe
  FROM private.ship_probe_instances
  WHERE id = p_probe_instance_id
    AND ship_id = v_ship.id
    AND status = 'stored'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'STORED_PROBE_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;
  IF v_probe.remaining_life_cycles > 0 THEN
    RAISE EXCEPTION 'PROBE_IS_NOT_BROKEN' USING ERRCODE = '55000';
  END IF;
  IF EXISTS (
    SELECT 1 FROM private.ship_probe_contents contents
    WHERE contents.probe_instance_id = v_probe.id
  ) THEN
    RAISE EXCEPTION 'PROBE_CONTENTS_MUST_BE_DISCARDED_BEFORE_DELETION'
      USING ERRCODE = '55000';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.ship_mdas_probe_slots slots
    WHERE slots.probe_instance_id = v_probe.id
  ) THEN
    RAISE EXCEPTION 'PROBE_STILL_INTEGRATED' USING ERRCODE = '55000';
  END IF;

  DELETE FROM private.ship_probe_instances WHERE id = v_probe.id;

  RETURN jsonb_build_object(
    'probe_instance_id', v_probe.id,
    'deleted', true
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.discard_broken_stored_probe(p_probe_instance_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT private.discard_broken_stored_probe(p_probe_instance_id);
$function$;

REVOKE ALL ON FUNCTION private.has_installed_rescue_probe(uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.discard_broken_stored_probe(uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.discard_broken_stored_probe(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.discard_broken_stored_probe(uuid)
  TO authenticated;
