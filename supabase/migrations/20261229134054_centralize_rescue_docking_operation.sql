
CREATE OR REPLACE FUNCTION private.dock_rescue_mission(
  p_mission_id uuid,
  p_source text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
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

  IF NOT private.has_functional_rescue_probe(v_ship.id) THEN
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

CREATE OR REPLACE FUNCTION private.dock_ship_rescue_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT private.dock_rescue_mission(p_mission_id, 'ship');
$function$;

CREATE OR REPLACE FUNCTION private.dock_planetary_npc_rescue_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT private.dock_rescue_mission(p_mission_id, 'npc');
$function$;
