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
