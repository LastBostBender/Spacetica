CREATE OR REPLACE FUNCTION private.get_ship_rescue_missions_board()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_available jsonb;
  v_active jsonb;
  v_stranded_ship_position jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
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
    ) ORDER BY r.stranded_at, r.id
  ), '[]'::jsonb)
  INTO v_available
  FROM public.ship_rescue_missions AS r
  JOIN public.ships AS stranded_ship ON stranded_ship.id = r.ship_id
  LEFT JOIN public.profiles AS stranded_captain ON stranded_captain.id = r.stranded_player_id
  JOIN public.planets AS reference_planet
    ON reference_planet.system_x = r.system_x
   AND reference_planet.system_y = r.system_y
   AND reference_planet.system_z = r.system_z
   AND reference_planet.planet_number = r.reference_planet_number
  WHERE r.status = 'available'
    AND r.stranded_player_id <> v_user_id
    AND r.system_x = v_ship.x
    AND r.system_y = v_ship.y
    AND r.system_z = v_ship.z
    AND r.stranded_at + interval '3 hours' > clock_timestamp()
    AND NOT EXISTS (
      SELECT 1
      FROM public.ship_rescue_mission_acceptances AS a
      WHERE a.mission_id = r.id
        AND a.player_id = v_user_id
    );

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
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
      'accepted_at', a.accepted_at
    ) ORDER BY a.accepted_at, r.stranded_at, r.id
  ), '[]'::jsonb)
  INTO v_active
  FROM public.ship_rescue_missions AS r
  JOIN public.ship_rescue_mission_acceptances AS a
    ON a.mission_id = r.id
   AND a.player_id = v_user_id
  JOIN public.ships AS stranded_ship ON stranded_ship.id = r.ship_id
  LEFT JOIN public.profiles AS stranded_captain ON stranded_captain.id = r.stranded_player_id
  JOIN public.planets AS reference_planet
    ON reference_planet.system_x = r.system_x
   AND reference_planet.system_y = r.system_y
   AND reference_planet.system_z = r.system_z
   AND reference_planet.planet_number = r.reference_planet_number
  WHERE r.status = 'available'
    AND r.stranded_player_id <> v_user_id
    AND r.stranded_at + interval '3 hours' > clock_timestamp();

  -- Planetary-flight drift coordinates belong to the rescue event, not
  -- ships.local_zone_*. Return the newest still-active event for this ship.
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
    FROM public.ship_rescue_missions AS r
    JOIN public.planets AS reference_planet
      ON reference_planet.system_x = r.system_x
     AND reference_planet.system_y = r.system_y
     AND reference_planet.system_z = r.system_z
     AND reference_planet.planet_number = r.reference_planet_number
    WHERE r.ship_id = v_ship.id
      AND r.stranded_player_id = v_user_id
      AND r.system_x = v_ship.x
      AND r.system_y = v_ship.y
      AND r.system_z = v_ship.z
      AND r.status = 'available'
      AND r.rescued_at IS NULL
      AND r.drifted_at IS NULL
      AND r.stranded_at + interval '3 hours' > clock_timestamp()
    ORDER BY r.stranded_at DESC, r.id DESC
    LIMIT 1;
  END IF;

  RETURN jsonb_build_object(
    'available_rescue_missions', v_available,
    'active_rescue_missions', v_active,
    'stranded_ship_position', v_stranded_ship_position
  );
END;
$function$;
