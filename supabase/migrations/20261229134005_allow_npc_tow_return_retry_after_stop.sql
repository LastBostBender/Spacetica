CREATE OR REPLACE FUNCTION private.link_planetary_npc_rescue_trip()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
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
    AND (
      rescue_trip_id IS NULL OR EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels previous_trip
        WHERE previous_trip.id = public.planetary_npc_rescue_details.rescue_trip_id
          AND previous_trip.completed_at IS NOT NULL
      )
    );

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NPC_RESCUE_TOW_STATE_INVALID' USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$function$
;
