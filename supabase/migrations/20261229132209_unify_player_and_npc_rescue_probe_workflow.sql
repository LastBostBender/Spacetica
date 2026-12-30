ALTER TABLE public.ship_rescue_mission_acceptances ADD COLUMN IF NOT EXISTS scanned_at timestamptz;

ALTER TABLE public.planetary_npc_rescue_details ADD COLUMN IF NOT EXISTS scanned_at timestamptz, ADD COLUMN IF NOT EXISTS scanned_by_player_id uuid REFERENCES auth.users(id) ON DELETE SET NULL;

CREATE OR REPLACE FUNCTION private.scan_rescue_mission(p_mission_id uuid, p_source text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
  v_npc_mission public.planetary_demand_missions%ROWTYPE;
  v_detail public.planetary_npc_rescue_details%ROWTYPE;
  v_scanned_at timestamptz := clock_timestamp();
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_mission_id IS NULL OR p_source IS NULL OR p_source NOT IN ('ship', 'npc') THEN
    RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_ship FROM public.ships
  WHERE player_id = v_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  IF NOT private.has_functional_rescue_probe(v_ship.id) THEN
    RAISE EXCEPTION 'RESCUE_PROBE_REQUIRED' USING ERRCODE = '55000';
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

  IF v_ship.local_zone_coordinate IS NOT NULL
     OR v_ship.local_zone_trip_id IS NOT NULL
     OR v_ship.local_zone_planetary_trip_id IS NOT NULL
     OR v_ship.space_x IS NOT NULL OR v_ship.space_y IS NOT NULL
     OR EXISTS (SELECT 1 FROM public.ship_planetary_travels t
       WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL)
     OR EXISTS (SELECT 1 FROM public.ship_interplanetary_travels t
       WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL) THEN
    RAISE EXCEPTION 'RESCUE_SCAN_REQUIRES_DOCKED_PLANET' USING ERRCODE = '55000';
  END IF;

  IF p_source = 'ship' THEN
    SELECT r.* INTO v_mission
    FROM public.ship_rescue_missions r
    JOIN public.ship_rescue_mission_acceptances a
      ON a.mission_id = r.id AND a.player_id = v_user_id
    WHERE r.id = p_mission_id AND r.status = 'available'
      AND r.stranded_player_id <> v_user_id
      AND r.stranded_at + interval '3 hours' > v_scanned_at
      AND r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
      AND r.reference_planet_number = v_ship.planet_number
    FOR UPDATE OF r;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED' USING ERRCODE = '55000';
    END IF;

    UPDATE public.ship_rescue_mission_acceptances
    SET scanned_at = COALESCE(scanned_at, v_scanned_at)
    WHERE mission_id = p_mission_id AND player_id = v_user_id;

    RETURN jsonb_build_object(
      'mission_id', p_mission_id, 'mission_type', 'ship_rescue',
      'scanned', true, 'coordinate', v_mission.coordinate, 'side', v_mission.side
    );
  END IF;

  SELECT m.* INTO v_npc_mission
  FROM public.planetary_demand_missions m
  WHERE m.id = p_mission_id AND m.mission_type = 'npc_rescue'
    AND m.status = 'accepted' AND m.player_id = v_user_id
    AND m.system_x = v_ship.x AND m.system_y = v_ship.y AND m.system_z = v_ship.z
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED' USING ERRCODE = '55000';
  END IF;

  SELECT d.* INTO v_detail
  FROM public.planetary_npc_rescue_details d
  WHERE d.mission_id = p_mission_id AND d.target_status = 'available'
    AND d.reference_planet_number = v_ship.planet_number
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NPC_RESCUE_TARGET_NOT_AVAILABLE' USING ERRCODE = '55000';
  END IF;

  UPDATE public.planetary_npc_rescue_details
  SET scanned_at = COALESCE(scanned_at, v_scanned_at),
      scanned_by_player_id = v_user_id
  WHERE mission_id = p_mission_id;

  RETURN jsonb_build_object(
    'mission_id', p_mission_id, 'mission_type', 'npc_rescue',
    'scanned', true, 'coordinate', v_detail.coordinate, 'side', v_detail.side
  );
END;
$function$;


CREATE OR REPLACE FUNCTION private.dock_rescue_mission(p_mission_id uuid, p_source text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
DECLARE
  v_user_id uuid := auth.uid();
  v_ship_id uuid;
  v_scanned boolean := false;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000'; END IF;
  IF p_mission_id IS NULL OR p_source IS NULL OR p_source NOT IN ('ship', 'npc') THEN
    RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE' USING ERRCODE = '22023';
  END IF;

  SELECT s.id INTO v_ship_id FROM public.ships s WHERE s.player_id = v_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_rescue_missions r
    WHERE r.status = 'accepted' AND r.rescuer_ship_id = v_ship_id
  ) OR EXISTS (
    SELECT 1 FROM public.planetary_npc_rescue_details d
    WHERE d.target_status = 'towed' AND d.towed_by_ship_id = v_ship_id
  ) THEN
    RAISE EXCEPTION 'RESCUE_TOW_CAPACITY_OCCUPIED' USING ERRCODE = '55000';
  END IF;

  IF p_source = 'ship' THEN
    SELECT EXISTS (
      SELECT 1 FROM public.ship_rescue_mission_acceptances a
      JOIN public.ship_rescue_missions r ON r.id = a.mission_id
      WHERE a.mission_id = p_mission_id AND a.player_id = v_user_id
        AND a.scanned_at IS NOT NULL AND r.status = 'available'
        AND r.stranded_at + interval '3 hours' > clock_timestamp()
    ) INTO v_scanned;
    IF NOT v_scanned THEN RAISE EXCEPTION 'RESCUE_SCAN_REQUIRED' USING ERRCODE = '55000'; END IF;
    RETURN private.dock_ship_rescue_mission(p_mission_id);
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.planetary_demand_missions m
    JOIN public.planetary_npc_rescue_details d ON d.mission_id = m.id
    WHERE m.id = p_mission_id AND m.mission_type = 'npc_rescue'
      AND m.status = 'accepted' AND m.player_id = v_user_id
      AND d.target_status = 'available' AND d.scanned_at IS NOT NULL
  ) INTO v_scanned;
  IF NOT v_scanned THEN RAISE EXCEPTION 'RESCUE_SCAN_REQUIRED' USING ERRCODE = '55000'; END IF;
  RETURN private.dock_planetary_npc_rescue_mission(p_mission_id);
END;
$function$;


CREATE OR REPLACE FUNCTION private.start_rescue_mission_return(p_mission_id uuid, p_source text)
 RETURNS ship_interplanetary_travels
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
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
  IF p_mission_id IS NULL OR p_source NOT IN ('ship', 'npc') THEN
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
      AND r.rescue_return_travel_id IS NULL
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
$function$;


CREATE OR REPLACE FUNCTION private.start_ship_rescue_return(p_mission_id uuid)
 RETURNS ship_interplanetary_travels
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
  SELECT private.start_rescue_mission_return(p_mission_id, 'ship');
$function$;


CREATE OR REPLACE FUNCTION private.start_planetary_npc_rescue_return(p_mission_id uuid)
 RETURNS ship_interplanetary_travels
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
  SELECT private.start_rescue_mission_return(p_mission_id, 'npc');
$function$;


CREATE OR REPLACE FUNCTION private.apply_planetary_npc_tow_travel_modifier()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
DECLARE
  v_npc_mission_id uuid;
  v_ship_mission_id uuid;
BEGIN
  v_npc_mission_id := NULLIF(current_setting('spacetica.npc_rescue_mission_id', true), '')::uuid;
  v_ship_mission_id := NULLIF(current_setting('spacetica.ship_rescue_mission_id', true), '')::uuid;

  IF NEW.direction = 'returning' AND num_nonnulls(v_npc_mission_id, v_ship_mission_id) = 1 THEN
    IF v_npc_mission_id IS NOT NULL THEN
      NEW.npc_rescue_mission_id := v_npc_mission_id;
    ELSE
      NEW.rescue_mission_id := v_ship_mission_id;
    END IF;
    NEW.arrives_at := NEW.departed_at
      + make_interval(secs => (
        EXTRACT(EPOCH FROM (NEW.arrives_at - NEW.departed_at)) / 0.75
      )::double precision);
  END IF;
  RETURN NEW;
END;
$function$;


CREATE OR REPLACE FUNCTION private.prevent_active_npc_rescue_probe_detachment()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
DECLARE
  v_ship_id uuid;
BEGIN
  IF TG_OP = 'UPDATE'
     AND OLD.module_id IS NOT DISTINCT FROM NEW.module_id
     AND OLD.probe_instance_id IS NOT DISTINCT FROM NEW.probe_instance_id THEN
    RETURN NEW;
  END IF;

  SELECT probes.ship_id INTO v_ship_id
  FROM private.ship_probe_instances probes
  WHERE probes.id = OLD.probe_instance_id;

  IF v_ship_id IS NULL THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_rescue_missions r
    WHERE r.status = 'accepted' AND r.rescuer_ship_id = v_ship_id
  ) OR EXISTS (
    SELECT 1 FROM public.planetary_npc_rescue_details d
    WHERE d.target_status = 'towed' AND d.towed_by_ship_id = v_ship_id
  ) THEN
    RAISE EXCEPTION 'RESCUE_PROBE_LOCKED_WHILE_TOWING'
      USING ERRCODE = '55000';
  END IF;

  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;


CREATE OR REPLACE FUNCTION private.get_planetary_npc_rescue_targets()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
BEGIN
  SELECT s.* INTO v_ship FROM public.ships s WHERE s.player_id = v_user_id;
  IF NOT FOUND OR NOT private.has_functional_rescue_probe(v_ship.id) THEN
    RETURN '[]'::jsonb;
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'id', m.id,
      'coordinate', d.coordinate,
      'side', d.side,
      'reference_planet_number', d.reference_planet_number,
      'mission_type', 'npc_rescue'
    ) ORDER BY m.accepted_at, m.id)
    FROM public.planetary_demand_missions m
    JOIN public.planetary_npc_rescue_details d ON d.mission_id = m.id
    WHERE m.mission_type = 'npc_rescue' AND m.status = 'accepted'
      AND m.player_id = v_user_id
      AND d.target_status = 'available'
      AND d.scanned_at IS NOT NULL
      AND m.system_x = v_ship.x AND m.system_y = v_ship.y AND m.system_z = v_ship.z
  ), '[]'::jsonb);
END;
$function$;


CREATE OR REPLACE FUNCTION public.scan_rescue_mission(p_mission_id uuid, p_source text)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
  SELECT private.scan_rescue_mission(p_mission_id, p_source);
$function$;


CREATE OR REPLACE FUNCTION public.dock_rescue_mission(p_mission_id uuid, p_source text)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
  SELECT private.dock_rescue_mission(p_mission_id, p_source);
$function$;


CREATE OR REPLACE FUNCTION public.start_rescue_mission_return(p_mission_id uuid, p_source text)
 RETURNS ship_interplanetary_travels
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
  SELECT private.start_rescue_mission_return(p_mission_id, p_source);
$function$;


CREATE OR REPLACE FUNCTION public.dock_ship_rescue_mission(p_mission_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
  SELECT private.dock_rescue_mission(p_mission_id, 'ship');
$function$;


CREATE OR REPLACE FUNCTION public.dock_planetary_npc_rescue_mission(p_mission_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
  SELECT private.dock_rescue_mission(p_mission_id, 'npc');
$function$;


CREATE OR REPLACE FUNCTION public.start_ship_rescue_return(p_mission_id uuid)
 RETURNS ship_interplanetary_travels
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
  SELECT private.start_rescue_mission_return(p_mission_id, 'ship');
$function$;


CREATE OR REPLACE FUNCTION public.start_planetary_npc_rescue_return(p_mission_id uuid)
 RETURNS ship_interplanetary_travels
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
  SELECT private.start_rescue_mission_return(p_mission_id, 'npc');
$function$;


CREATE OR REPLACE FUNCTION public.get_planetary_demand_board()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
DECLARE
  v_board jsonb;
  v_npc_board jsonb;
  v_available_npc jsonb;
  v_active_npc jsonb;
  v_ship_id uuid;
BEGIN
  v_board := private.get_planetary_demand_board();
  v_npc_board := private.get_planetary_npc_rescue_mission_board();

  SELECT s.id INTO v_ship_id
  FROM public.ships s
  WHERE s.player_id = auth.uid();

  SELECT COALESCE(jsonb_agg(m.value || jsonb_build_object('coordinate', NULL)), '[]'::jsonb)
  INTO v_available_npc
  FROM jsonb_array_elements(COALESCE(v_npc_board->'available_npc_rescue_missions','[]'::jsonb)) m(value);

  SELECT COALESCE(jsonb_agg(
    m.value || jsonb_build_object(
      'coordinate',
      CASE WHEN d.scanned_at IS NOT NULL AND private.has_functional_rescue_probe(v_ship_id)
        THEN d.coordinate ELSE NULL END
    )
  ), '[]'::jsonb)
  INTO v_active_npc
  FROM jsonb_array_elements(COALESCE(v_npc_board->'active_npc_rescue_missions','[]'::jsonb)) m(value)
  JOIN public.planetary_npc_rescue_details d
    ON d.mission_id = (m.value->>'id')::uuid;

  RETURN v_board || jsonb_build_object(
    'available_npc_rescue_missions', v_available_npc,
    'active_npc_rescue_missions', v_active_npc,
    'active_missions_count',
      jsonb_array_length(COALESCE(v_board->'active_missions','[]'::jsonb))
      + jsonb_array_length(COALESCE(v_active_npc,'[]'::jsonb))
  );
END;
$function$;


CREATE OR REPLACE FUNCTION public.get_ship_rescue_missions_board()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$;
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
$function$;


REVOKE ALL ON FUNCTION private.scan_rescue_mission(uuid,text) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION private.dock_rescue_mission(uuid,text) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION private.start_rescue_mission_return(uuid,text) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.scan_rescue_mission(uuid,text) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.dock_rescue_mission(uuid,text) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.start_rescue_mission_return(uuid,text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.scan_rescue_mission(uuid,text) TO authenticated;

GRANT EXECUTE ON FUNCTION public.dock_rescue_mission(uuid,text) TO authenticated;

GRANT EXECUTE ON FUNCTION public.start_rescue_mission_return(uuid,text) TO authenticated;

REVOKE ALL ON FUNCTION public.dock_ship_rescue_mission(uuid) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.dock_planetary_npc_rescue_mission(uuid) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.start_ship_rescue_return(uuid) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.start_planetary_npc_rescue_return(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.dock_ship_rescue_mission(uuid) TO authenticated;

GRANT EXECUTE ON FUNCTION public.dock_planetary_npc_rescue_mission(uuid) TO authenticated;

GRANT EXECUTE ON FUNCTION public.start_ship_rescue_return(uuid) TO authenticated;

GRANT EXECUTE ON FUNCTION public.start_planetary_npc_rescue_return(uuid) TO authenticated;
