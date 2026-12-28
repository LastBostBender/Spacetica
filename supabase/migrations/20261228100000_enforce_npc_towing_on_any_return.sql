-- Any return route must retain the NPC tow modifier, including the standard navigation action.
CREATE OR REPLACE FUNCTION private.apply_planetary_npc_tow_travel_modifier()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_mission_id uuid;
BEGIN
  v_mission_id := NULLIF(current_setting('spacetica.npc_rescue_mission_id', true), '')::uuid;

  IF v_mission_id IS NULL AND NEW.direction = 'returning' THEN
    SELECT m.id INTO v_mission_id
    FROM public.planetary_demand_missions m
    JOIN public.planetary_npc_rescue_details d ON d.mission_id = m.id
    WHERE m.mission_type = 'npc_rescue'
      AND m.status = 'accepted'
      AND d.target_status = 'towed'
      AND d.towed_by_ship_id = NEW.ship_id
      AND d.rescue_trip_id IS NULL
    ORDER BY m.accepted_at, m.id
    LIMIT 1;
  END IF;

  IF v_mission_id IS NOT NULL AND NEW.direction = 'returning' THEN
    NEW.npc_rescue_mission_id := v_mission_id;
    NEW.arrives_at := NEW.departed_at
      + make_interval(secs => (
        EXTRACT(EPOCH FROM (NEW.arrives_at - NEW.departed_at)) / 0.75
      )::double precision);
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.link_planetary_npc_rescue_trip()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.npc_rescue_mission_id IS NULL THEN
    RETURN NEW;
  END IF;

  UPDATE public.planetary_npc_rescue_details
  SET rescue_trip_id = NEW.id
  WHERE mission_id = NEW.npc_rescue_mission_id
    AND target_status = 'towed'
    AND towed_by_ship_id = NEW.ship_id
    AND rescue_trip_id IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NPC_RESCUE_TOW_STATE_INVALID' USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER ship_interplanetary_travels_link_planetary_npc_rescue
AFTER INSERT ON public.ship_interplanetary_travels
FOR EACH ROW
WHEN (NEW.npc_rescue_mission_id IS NOT NULL)
EXECUTE FUNCTION private.link_planetary_npc_rescue_trip();

CREATE OR REPLACE FUNCTION private.dock_planetary_npc_rescue_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_detail public.planetary_npc_rescue_details%ROWTYPE;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.* INTO v_ship
  FROM public.ships s
  WHERE s.player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT m.* INTO v_mission
  FROM public.planetary_demand_missions m
  WHERE m.id = p_mission_id AND m.mission_type = 'npc_rescue'
    AND m.status = 'accepted' AND m.player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED' USING ERRCODE = '55000';
  END IF;

  SELECT d.* INTO v_detail
  FROM public.planetary_npc_rescue_details d
  WHERE d.mission_id = v_mission.id
  FOR UPDATE;
  IF NOT FOUND OR v_detail.target_status <> 'available' THEN
    RAISE EXCEPTION 'NPC_RESCUE_TARGET_NOT_AVAILABLE' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.planetary_npc_rescue_details d
    WHERE d.target_status = 'towed' AND d.towed_by_ship_id = v_ship.id
  ) OR EXISTS (
    SELECT 1 FROM public.ship_rescue_missions r
    WHERE r.status = 'accepted' AND r.rescuer_ship_id = v_ship.id
  ) THEN
    RAISE EXCEPTION 'RESCUE_TOW_CAPACITY_OCCUPIED' USING ERRCODE = '55000';
  END IF;

  IF NOT private.has_functional_rescue_probe(v_ship.id) THEN
    RAISE EXCEPTION 'RESCUE_PROBE_REQUIRED' USING ERRCODE = '55000';
  END IF;

  IF (v_ship.x, v_ship.y, v_ship.z) IS DISTINCT FROM
     (v_mission.system_x, v_mission.system_y, v_mission.system_z)
    OR v_ship.planet_number <> v_detail.reference_planet_number
    OR v_ship.local_zone_side IS DISTINCT FROM v_detail.side
    OR v_ship.local_zone_coordinate IS DISTINCT FROM v_detail.coordinate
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

  UPDATE public.planetary_npc_rescue_details
  SET target_status = 'towed',
      towed_by_ship_id = v_ship.id,
      towed_at = clock_timestamp()
  WHERE mission_id = v_mission.id;

  RETURN jsonb_build_object('mission_id', v_mission.id, 'target_status', 'towed');
END;
$function$;

-- A player rescue and an NPC tow cannot occupy the same towing capacity.
CREATE OR REPLACE FUNCTION public.dock_ship_rescue_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship_id uuid;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.id INTO v_ship_id
  FROM public.ships s
  WHERE s.player_id = v_user_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.planetary_npc_rescue_details d
    WHERE d.target_status = 'towed' AND d.towed_by_ship_id = v_ship_id
  ) THEN
    RAISE EXCEPTION 'RESCUE_TOW_CAPACITY_OCCUPIED' USING ERRCODE = '55000';
  END IF;

  RETURN private.dock_ship_rescue_mission(p_mission_id);
END;
$function$;

REVOKE ALL ON FUNCTION private.link_planetary_npc_rescue_trip() FROM PUBLIC, anon, authenticated;
