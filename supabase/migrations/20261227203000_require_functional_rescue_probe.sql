-- A broken rescue probe cannot reveal or execute a rescue signal.
CREATE OR REPLACE FUNCTION private.get_ship_rescue_missions_board()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_has_rescue_probe boolean := false;
  v_available jsonb;
  v_active jsonb;
  v_targets jsonb;
  v_stranded_ship_position jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE player_id = v_user_id
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.ship_mdas_probe_slots slots
    JOIN private.ship_probe_instances probes ON probes.id = slots.probe_instance_id
    JOIN public.goods g ON g.code = probes.probe_code
    JOIN public.ship_modules modules ON modules.id = slots.module_id
    WHERE modules.ship_id = v_ship.id
      AND g.probe_type = 'rescue'
      AND probes.status = 'integrated'
      AND probes.remaining_life_cycles > 0
  ) INTO v_has_rescue_probe;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'ship_name', stranded_ship.name,
    'captain_name', COALESCE(NULLIF(btrim(stranded_captain.username), ''), 'Capitán'),
    'reference_planet_number', r.reference_planet_number,
    'reference_planet_name', reference_planet.name,
    'coordinate', r.coordinate,
    'side', r.side,
    'stranded_at', r.stranded_at,
    'deadline_at', r.stranded_at + interval '3 hours',
    'reward_credits', r.reward_credits
  ) ORDER BY r.stranded_at, r.id), '[]'::jsonb)
  INTO v_available
  FROM public.ship_rescue_missions r
  JOIN public.ships stranded_ship ON stranded_ship.id = r.ship_id
  LEFT JOIN public.profiles stranded_captain ON stranded_captain.id = r.stranded_player_id
  JOIN public.planets reference_planet
    ON reference_planet.system_x = r.system_x
   AND reference_planet.system_y = r.system_y
   AND reference_planet.system_z = r.system_z
   AND reference_planet.planet_number = r.reference_planet_number
  WHERE r.status = 'available'
    AND r.stranded_player_id <> v_user_id
    AND r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
    AND r.stranded_at + interval '3 hours' > clock_timestamp()
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_rescue_mission_acceptances a
      WHERE a.mission_id = r.id AND a.player_id = v_user_id
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_rescue_mission_rejections x
      WHERE x.mission_id = r.id AND x.player_id = v_user_id
    );

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'ship_name', stranded_ship.name,
    'captain_name', COALESCE(NULLIF(btrim(stranded_captain.username), ''), 'Capitán'),
    'reference_planet_number', r.reference_planet_number,
    'reference_planet_name', reference_planet.name,
    'coordinate', r.coordinate,
    'side', r.side,
    'stranded_at', r.stranded_at,
    'deadline_at', r.stranded_at + interval '3 hours',
    'reward_credits', r.reward_credits,
    'accepted_at', a.accepted_at,
    'can_dock', (
      r.status = 'available'
      AND v_has_rescue_probe
      AND v_ship.planet_number = r.reference_planet_number
      AND v_ship.local_zone_side = r.side
      AND v_ship.local_zone_coordinate = r.coordinate
      AND v_ship.local_zone_trip_id IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM public.ship_interplanetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
      AND NOT EXISTS (SELECT 1 FROM public.ship_planetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
    ),
    'towing', r.status = 'accepted',
    'returning', r.rescue_return_travel_id IS NOT NULL
  ) ORDER BY COALESCE(a.accepted_at, r.accepted_at), r.stranded_at, r.id), '[]'::jsonb)
  INTO v_active
  FROM public.ship_rescue_missions r
  JOIN public.ships stranded_ship ON stranded_ship.id = r.ship_id
  LEFT JOIN public.profiles stranded_captain ON stranded_captain.id = r.stranded_player_id
  JOIN public.planets reference_planet
    ON reference_planet.system_x = r.system_x
   AND reference_planet.system_y = r.system_y
   AND reference_planet.system_z = r.system_z
   AND reference_planet.planet_number = r.reference_planet_number
  LEFT JOIN public.ship_rescue_mission_acceptances a
    ON a.mission_id = r.id AND a.player_id = v_user_id
  WHERE r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
    AND r.stranded_player_id <> v_user_id
    AND r.stranded_at + interval '3 hours' > clock_timestamp()
    AND (
      (r.status = 'available' AND a.mission_id IS NOT NULL)
      OR (r.status = 'accepted' AND r.accepted_by_player_id = v_user_id)
    );

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'coordinate', r.coordinate,
    'side', r.side,
    'reference_planet_number', r.reference_planet_number
  ) ORDER BY r.stranded_at, r.id), '[]'::jsonb)
  INTO v_targets
  FROM public.ship_rescue_missions r
  JOIN public.ship_rescue_mission_acceptances a
    ON a.mission_id = r.id AND a.player_id = v_user_id
  WHERE v_has_rescue_probe
    AND r.status = 'available'
    AND r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
    AND (r.status = 'accepted' OR r.stranded_at + interval '3 hours' > clock_timestamp());

  IF v_ship.fuel <= 0 THEN
    SELECT jsonb_build_object(
      'reference_planet_number', r.reference_planet_number,
      'reference_planet_name', reference_planet.name,
      'coordinate', r.coordinate,
      'side', r.side,
      'stranded_at', r.stranded_at,
      'deadline_at', r.stranded_at + interval '3 hours'
    )
    INTO v_stranded_ship_position
    FROM public.ship_rescue_missions r
    JOIN public.planets reference_planet
      ON reference_planet.system_x = r.system_x
     AND reference_planet.system_y = r.system_y
     AND reference_planet.system_z = r.system_z
     AND reference_planet.planet_number = r.reference_planet_number
    WHERE r.ship_id = v_ship.id
      AND r.stranded_player_id = v_user_id
      AND r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
      AND r.status IN ('available', 'pending_funding', 'recovery_window')
      AND r.rescued_at IS NULL AND r.drifted_at IS NULL AND r.recovered_at IS NULL
      AND r.stranded_at + interval '3 hours' > clock_timestamp()
    ORDER BY r.stranded_at DESC, r.id DESC
    LIMIT 1;
  END IF;

  RETURN jsonb_build_object(
    'available_rescue_missions', v_available,
    'active_rescue_missions', v_active,
    'rescue_probe_installed', v_has_rescue_probe,
    'rescue_targets', v_targets,
    'stranded_ship_position', v_stranded_ship_position
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.dock_ship_rescue_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.ship_mdas_probe_slots slots
    JOIN private.ship_probe_instances probes ON probes.id = slots.probe_instance_id
    JOIN public.goods g ON g.code = probes.probe_code
    JOIN public.ship_modules modules ON modules.id = slots.module_id
    WHERE modules.ship_id = v_ship.id
      AND g.probe_type = 'rescue'
      AND probes.status = 'integrated'
      AND probes.remaining_life_cycles > 0
  ) THEN
    RAISE EXCEPTION 'RESCUE_PROBE_REQUIRED' USING ERRCODE = '55000';
  END IF;

  SELECT * INTO v_mission
  FROM public.ship_rescue_missions
  WHERE id = p_mission_id
    AND status = 'available'
    AND system_x = v_ship.x
    AND system_y = v_ship.y
    AND system_z = v_ship.z
    AND reference_planet_number = v_ship.planet_number
    AND stranded_player_id <> v_user_id
    AND stranded_at + interval '3 hours' > clock_timestamp()
    AND EXISTS (
      SELECT 1 FROM public.ship_rescue_mission_acceptances a
      WHERE a.mission_id = p_mission_id AND a.player_id = v_user_id
    )
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED' USING ERRCODE = '55000';
  END IF;

  IF v_ship.local_zone_side IS DISTINCT FROM v_mission.side
     OR v_ship.local_zone_coordinate IS DISTINCT FROM v_mission.coordinate
     OR v_ship.local_zone_trip_id IS NULL
     OR EXISTS (
       SELECT 1 FROM public.ship_interplanetary_travels t
       WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
     )
     OR EXISTS (
       SELECT 1 FROM public.ship_planetary_travels t
       WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
     ) THEN
    RAISE EXCEPTION 'RESCUE_COORDINATE_NOT_REACHED' USING ERRCODE = '55000';
  END IF;

  UPDATE public.ship_rescue_missions
  SET status = 'accepted',
      accepted_by_player_id = v_user_id,
      accepted_at = clock_timestamp(),
      rescuer_ship_id = v_ship.id
  WHERE id = v_mission.id;

  RETURN jsonb_build_object(
    'mission_id', v_mission.id,
    'rescuer_ship_id', v_ship.id,
    'towing', true
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.get_ship_rescue_missions_board() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.dock_ship_rescue_mission(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_ship_rescue_missions_board() TO authenticated;
GRANT EXECUTE ON FUNCTION public.dock_ship_rescue_mission(uuid) TO authenticated;
