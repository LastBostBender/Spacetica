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

