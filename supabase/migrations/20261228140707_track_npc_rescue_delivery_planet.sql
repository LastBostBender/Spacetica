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
    UPDATE public.planetary_demand_missions
    SET destination_planet = NEW.origin_planet
    WHERE id = v_mission_id
      AND mission_type = 'npc_rescue'
      AND status = 'accepted';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'NPC_RESCUE_MISSION_NOT_ACTIVE' USING ERRCODE = '55000';
    END IF;

    NEW.npc_rescue_mission_id := v_mission_id;
    NEW.arrives_at := NEW.departed_at
      + make_interval(secs => (
        EXTRACT(EPOCH FROM (NEW.arrives_at - NEW.departed_at)) / 0.75
      )::double precision);
  END IF;
  RETURN NEW;
END;
$function$;
