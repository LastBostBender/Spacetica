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
    AND d.rescue_trip_id IS NULL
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

CREATE INDEX IF NOT EXISTS planetary_npc_rescue_details_scanned_by_player_id_idx
  ON public.planetary_npc_rescue_details (scanned_by_player_id)
  WHERE scanned_by_player_id IS NOT NULL;

ALTER FUNCTION private.apply_planetary_npc_tow_travel_modifier()
  RENAME TO apply_rescue_tow_travel_modifier;

ALTER TRIGGER ship_interplanetary_travels_apply_planetary_npc_tow_modifier
  ON public.ship_interplanetary_travels
  RENAME TO ship_interplanetary_travels_apply_rescue_tow_modifier;

ALTER FUNCTION private.prevent_active_npc_rescue_probe_detachment()
  RENAME TO prevent_rescue_probe_detachment_while_towing;

ALTER TRIGGER prevent_active_npc_rescue_probe_detachment
  ON public.ship_mdas_probe_slots
  RENAME TO prevent_rescue_probe_detachment_while_towing;
