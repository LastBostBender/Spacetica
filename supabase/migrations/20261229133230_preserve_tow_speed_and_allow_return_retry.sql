CREATE OR REPLACE FUNCTION private.start_rescue_mission_return(p_mission_id uuid, p_source text)
 RETURNS ship_interplanetary_travels
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship_id uuid;
  v_ship public.ships%ROWTYPE;
  v_player_mission public.ship_rescue_missions%ROWTYPE;
  v_npc_mission public.planetary_demand_missions%ROWTYPE;
  v_detail public.planetary_npc_rescue_details%ROWTYPE;
  v_trip public.ship_interplanetary_travels%ROWTYPE;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_mission_id IS NULL OR p_source IS NULL OR p_source NOT IN ('ship', 'npc') THEN
    RAISE EXCEPTION 'RESCUE_NOT_READY_TO_RETURN' USING ERRCODE = '22023';
  END IF;

  v_ship_id := private.lock_authenticated_player_ship_for_navigation();
  SELECT s.* INTO v_ship
  FROM public.ships s
  WHERE s.id = v_ship_id AND s.player_id = v_user_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.ships s WHERE s.id = v_ship.id AND s.fuel > 0
  ) THEN
    RAISE EXCEPTION 'NO_FUEL_TO_MOVE' USING ERRCODE = '55000';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_reservations r
    WHERE r.ship_id = v_ship.id AND r.status IN ('boarded', 'in_transit')
  ) OR EXISTS (
    SELECT 1 FROM public.interstellar_carrier_walkup_queue q
    WHERE q.ship_id = v_ship.id AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  IF p_source = 'ship' THEN
    SELECT r.* INTO v_player_mission
    FROM public.ship_rescue_missions r
    WHERE r.id = p_mission_id
      AND r.status = 'accepted'
      AND r.accepted_by_player_id = v_user_id
      AND r.rescuer_ship_id = v_ship.id
      AND (r.rescue_return_travel_id IS NULL OR EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels previous_return
        WHERE previous_return.id = r.rescue_return_travel_id
          AND previous_return.completed_at IS NOT NULL
      ))
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'RESCUE_NOT_READY_TO_RETURN' USING ERRCODE = '55000';
    END IF;

    PERFORM set_config('spacetica.ship_rescue_mission_id', v_player_mission.id::text, true);
    PERFORM set_config('spacetica.npc_rescue_mission_id', '', true);
    v_trip := private.start_interplanetary_return();
    PERFORM set_config('spacetica.ship_rescue_mission_id', '', true);

    IF v_trip.rescue_mission_id IS DISTINCT FROM v_player_mission.id THEN
      RAISE EXCEPTION 'RESCUE_TOW_TRAVEL_NOT_ATTACHED' USING ERRCODE = '55000';
    END IF;

    UPDATE public.ship_rescue_missions
    SET rescue_return_travel_id = v_trip.id
    WHERE id = v_player_mission.id;
    RETURN v_trip;
  END IF;

  SELECT m.* INTO v_npc_mission
  FROM public.planetary_demand_missions m
  WHERE m.id = p_mission_id
    AND m.mission_type = 'npc_rescue'
    AND m.status = 'accepted'
    AND m.player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESCUE_NOT_READY_TO_RETURN' USING ERRCODE = '55000';
  END IF;

  SELECT d.* INTO v_detail
  FROM public.planetary_npc_rescue_details d
  WHERE d.mission_id = v_npc_mission.id
    AND d.target_status = 'towed'
    AND d.towed_by_ship_id = v_ship.id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESCUE_NOT_READY_TO_RETURN' USING ERRCODE = '55000';
  END IF;

  PERFORM set_config('spacetica.npc_rescue_mission_id', v_npc_mission.id::text, true);
  PERFORM set_config('spacetica.ship_rescue_mission_id', '', true);
  v_trip := private.start_interplanetary_return();
  PERFORM set_config('spacetica.npc_rescue_mission_id', '', true);

  IF v_trip.npc_rescue_mission_id IS DISTINCT FROM v_npc_mission.id THEN
    RAISE EXCEPTION 'NPC_RESCUE_TOW_TRAVEL_NOT_ATTACHED' USING ERRCODE = '55000';
  END IF;

  UPDATE public.planetary_npc_rescue_details
  SET rescue_trip_id = v_trip.id
  WHERE mission_id = v_npc_mission.id;

  SELECT t.* INTO v_trip
  FROM public.ship_interplanetary_travels t
  WHERE t.id = v_trip.id;
  RETURN v_trip;
END;
$function$
;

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
  v_has_probe boolean;
BEGIN
  v_board := private.get_ship_rescue_missions_board();
  v_npc_board := private.get_planetary_npc_rescue_mission_board();

  SELECT s.* INTO v_ship FROM public.ships s WHERE s.player_id = auth.uid();
  v_has_probe := FOUND AND private.has_functional_rescue_probe(v_ship.id);

  SELECT COALESCE(jsonb_agg(m.value || jsonb_build_object(
    'mission_type', 'ship_rescue',
    'coordinate', NULL
  )), '[]'::jsonb)
  INTO v_available
  FROM jsonb_array_elements(COALESCE(v_board->'available_rescue_missions','[]'::jsonb)) m(value);

  SELECT COALESCE(jsonb_agg(
    m.value || jsonb_build_object(
      'mission_type', 'ship_rescue',
      'coordinate', CASE WHEN a.scanned_at IS NOT NULL AND v_has_probe
        THEN r.coordinate ELSE NULL END,
      'can_scan', (
        a.scanned_at IS NULL AND v_has_probe
        AND v_ship.x = r.system_x AND v_ship.y = r.system_y AND v_ship.z = r.system_z
        AND v_ship.planet_number = r.reference_planet_number
        AND v_ship.local_zone_coordinate IS NULL
        AND v_ship.local_zone_trip_id IS NULL
        AND v_ship.local_zone_planetary_trip_id IS NULL
        AND NOT EXISTS (SELECT 1 FROM public.ship_planetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
        AND NOT EXISTS (SELECT 1 FROM public.ship_interplanetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
      ),
      'returning', (
        COALESCE((m.value->>'towing')::boolean, false)
        AND EXISTS (
          SELECT 1 FROM public.ship_interplanetary_travels active_trip
          WHERE active_trip.ship_id = v_ship.id
            AND active_trip.completed_at IS NULL
        )
      ),
      'can_dock', COALESCE((m.value->>'can_dock')::boolean, false)
        AND a.scanned_at IS NOT NULL AND v_has_probe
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
  WHERE v_has_probe
    AND a.scanned_at IS NOT NULL
    AND r.status = 'available'
    AND r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
    AND r.stranded_at + interval '3 hours' > clock_timestamp();

  SELECT COALESCE(jsonb_agg(
    m.value || jsonb_build_object(
      'coordinate',
      CASE WHEN d.scanned_at IS NOT NULL AND v_has_probe
        THEN d.coordinate ELSE NULL END,
      'can_scan', (
        d.target_status = 'available' AND d.scanned_at IS NULL AND v_has_probe
        AND v_ship.x = (m.value->>'system_x')::smallint
        AND v_ship.y = (m.value->>'system_y')::smallint
        AND v_ship.z = (m.value->>'system_z')::smallint
        AND v_ship.planet_number = d.reference_planet_number
        AND v_ship.local_zone_coordinate IS NULL
        AND v_ship.local_zone_trip_id IS NULL
        AND v_ship.local_zone_planetary_trip_id IS NULL
        AND NOT EXISTS (SELECT 1 FROM public.ship_planetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
        AND NOT EXISTS (SELECT 1 FROM public.ship_interplanetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
      ),
      'can_dock', COALESCE((m.value->>'can_dock')::boolean, false)
        AND d.scanned_at IS NOT NULL AND v_has_probe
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
    WHERE v_has_probe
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
  ) || jsonb_build_object('active_npc_rescue_missions', COALESCE(v_npc_active,'[]'::jsonb));
END;
$function$
;

CREATE OR REPLACE FUNCTION private.apply_rescue_tow_travel_modifier()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_npc_mission_id uuid;
  v_ship_mission_id uuid;
BEGIN
  v_npc_mission_id := NULLIF(current_setting('spacetica.npc_rescue_mission_id', true), '')::uuid;
  v_ship_mission_id := NULLIF(current_setting('spacetica.ship_rescue_mission_id', true), '')::uuid;

  IF NEW.direction IN ('returning', 'relocating')
     AND num_nonnulls(v_npc_mission_id, v_ship_mission_id) = 0 THEN
    SELECT m.id INTO v_npc_mission_id
    FROM public.planetary_demand_missions m
    JOIN public.planetary_npc_rescue_details d ON d.mission_id = m.id
    WHERE m.mission_type = 'npc_rescue'
      AND m.status = 'accepted'
      AND d.target_status = 'towed'
      AND d.towed_by_ship_id = NEW.ship_id
      AND (d.rescue_trip_id IS NULL OR EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels previous_return
        WHERE previous_return.id = d.rescue_trip_id
          AND previous_return.completed_at IS NOT NULL
      ))
    ORDER BY m.accepted_at, m.id
    LIMIT 1;

    IF v_npc_mission_id IS NULL THEN
      SELECT r.id INTO v_ship_mission_id
      FROM public.ship_rescue_missions r
      WHERE r.status = 'accepted'
        AND r.rescuer_ship_id = NEW.ship_id
        AND (r.rescue_return_travel_id IS NULL OR EXISTS (
          SELECT 1 FROM public.ship_interplanetary_travels previous_return
          WHERE previous_return.id = r.rescue_return_travel_id
            AND previous_return.completed_at IS NOT NULL
        ))
      ORDER BY r.accepted_at, r.id
      LIMIT 1;
    END IF;
  END IF;

  IF NEW.direction IN ('returning', 'relocating')
     AND num_nonnulls(v_npc_mission_id, v_ship_mission_id) > 1 THEN
    RAISE EXCEPTION 'MULTIPLE_RESCUE_TOWS_ACTIVE'
      USING ERRCODE = '55000';
  END IF;

  IF NEW.direction = 'returning' AND v_npc_mission_id IS NOT NULL THEN
    UPDATE public.planetary_demand_missions
    SET destination_planet = NEW.origin_planet
    WHERE id = v_npc_mission_id
      AND mission_type = 'npc_rescue'
      AND status = 'accepted';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'NPC_RESCUE_MISSION_NOT_ACTIVE' USING ERRCODE = '55000';
    END IF;
    NEW.npc_rescue_mission_id := v_npc_mission_id;
  ELSIF NEW.direction = 'returning' AND v_ship_mission_id IS NOT NULL THEN
    NEW.rescue_mission_id := v_ship_mission_id;
  END IF;

  IF NEW.direction IN ('returning', 'relocating')
     AND num_nonnulls(v_npc_mission_id, v_ship_mission_id) = 1 THEN
    NEW.arrives_at := NEW.departed_at
      + make_interval(secs => (
        EXTRACT(EPOCH FROM (NEW.arrives_at - NEW.departed_at)) / 0.75
      )::double precision);
  END IF;

  RETURN NEW;
END;
$function$
;
