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

  IF v_mission_id IS NULL AND NEW.direction IN ('returning', 'relocating') THEN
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

  IF v_mission_id IS NOT NULL AND NEW.direction IN ('returning', 'relocating') THEN
    IF NEW.direction = 'returning' THEN
      UPDATE public.planetary_demand_missions
      SET destination_planet = NEW.origin_planet
      WHERE id = v_mission_id
        AND mission_type = 'npc_rescue'
        AND status = 'accepted';
      IF NOT FOUND THEN
        RAISE EXCEPTION 'NPC_RESCUE_MISSION_NOT_ACTIVE' USING ERRCODE = '55000';
      END IF;

      NEW.npc_rescue_mission_id := v_mission_id;
    END IF;

    NEW.arrives_at := NEW.departed_at
      + make_interval(secs => (
        EXTRACT(EPOCH FROM (NEW.arrives_at - NEW.departed_at)) / 0.75
      )::double precision);
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.get_planetary_npc_rescue_mission_board()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_system public.systems%ROWTYPE;
  v_has_probe boolean;
  v_at_port boolean;
  v_available jsonb;
  v_active jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.* INTO v_ship FROM public.ships s WHERE s.player_id = v_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT s.* INTO v_system FROM public.systems s
  WHERE s.x = v_ship.x AND s.y = v_ship.y AND s.z = v_ship.z;
  IF NOT FOUND THEN RAISE EXCEPTION 'CURRENT_SYSTEM_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  v_has_probe := private.has_functional_rescue_probe(v_ship.id);
  v_at_port := v_ship.planet_number = v_system.jump_port_planet
    AND private.market_ship_is_docked(v_ship.id);

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', m.id,
    'mission_name', m.mission_name,
    'description', m.description,
    'system_x', m.system_x,
    'system_y', m.system_y,
    'system_z', m.system_z,
    'ship_name', d.ship_name,
    'generation', d.generation,
    'hull_integrity', d.hull_integrity,
    'condition_class', d.condition_class,
    'reference_planet_number', d.reference_planet_number,
    'reference_planet_name', p.name,
    'coordinate', CASE WHEN v_has_probe THEN d.coordinate ELSE NULL END,
    'side', d.side,
    'reward_credits', m.reward_credits,
    'accepted_at', m.accepted_at,
    'towing', d.target_status = 'towed',
    'returning', false,
    'can_dock', false
  ) ORDER BY m.created_at, m.id), '[]'::jsonb)
  INTO v_available
  FROM public.planetary_demand_missions m
  JOIN public.planetary_npc_rescue_details d ON d.mission_id = m.id
  JOIN public.planets p
    ON p.system_x = m.system_x AND p.system_y = m.system_y
    AND p.system_z = m.system_z AND p.planet_number = d.reference_planet_number
  WHERE m.mission_type = 'npc_rescue' AND m.status = 'available'
    AND m.system_x = v_ship.x AND m.system_y = v_ship.y AND m.system_z = v_ship.z
    AND v_at_port;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', m.id,
    'mission_name', m.mission_name,
    'description', m.description,
    'system_x', m.system_x,
    'system_y', m.system_y,
    'system_z', m.system_z,
    'ship_name', d.ship_name,
    'generation', d.generation,
    'hull_integrity', d.hull_integrity,
    'condition_class', d.condition_class,
    'reference_planet_number', d.reference_planet_number,
    'reference_planet_name', p.name,
    'coordinate', CASE WHEN v_has_probe THEN d.coordinate ELSE NULL END,
    'side', d.side,
    'reward_credits', m.reward_credits,
    'accepted_at', m.accepted_at,
    'towing', d.target_status = 'towed',
    'returning', (
      d.target_status = 'towed'
      AND EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels t
        WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
      )
    ),
    'can_dock', (
      d.target_status = 'available' AND v_has_probe
      AND v_ship.planet_number = d.reference_planet_number
      AND v_ship.local_zone_side = d.side
      AND v_ship.local_zone_coordinate = d.coordinate
      AND v_ship.local_zone_trip_id IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels t
        WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.ship_planetary_travels t
        WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
      )
    )
  ) ORDER BY m.accepted_at, m.id), '[]'::jsonb)
  INTO v_active
  FROM public.planetary_demand_missions m
  JOIN public.planetary_npc_rescue_details d ON d.mission_id = m.id
  JOIN public.planets p
    ON p.system_x = m.system_x AND p.system_y = m.system_y
    AND p.system_z = m.system_z AND p.planet_number = d.reference_planet_number
  WHERE m.mission_type = 'npc_rescue' AND m.status = 'accepted'
    AND m.player_id = v_user_id;

  RETURN jsonb_build_object(
    'available_npc_rescue_missions', v_available,
    'active_npc_rescue_missions', v_active
  );
END;
$function$;
