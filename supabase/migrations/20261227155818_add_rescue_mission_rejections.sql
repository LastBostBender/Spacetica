-- Player-scoped rejection of globally shared rescue signals.
CREATE TABLE public.ship_rescue_mission_rejections (
  mission_id uuid NOT NULL REFERENCES public.ship_rescue_missions(id) ON DELETE CASCADE,
  player_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  rejected_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (mission_id, player_id)
);
ALTER TABLE public.ship_rescue_mission_rejections ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Rescue rejections are managed through system-scoped RPCs"
  ON public.ship_rescue_mission_rejections
  FOR ALL TO anon, authenticated
  USING (false)
  WITH CHECK (false);
REVOKE ALL ON TABLE public.ship_rescue_mission_rejections FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.accept_ship_rescue_mission(p_mission_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
  v_accepted_at timestamptz;
  v_inserted integer := 0;
  v_now timestamptz := clock_timestamp();
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_mission_id IS NULL THEN
    RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE' USING ERRCODE = '22023';
  END IF;

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT r.* INTO v_mission
  FROM public.ship_rescue_missions AS r
  WHERE r.id = p_mission_id
    AND r.status = 'available'
    AND r.stranded_player_id <> v_user_id
    AND r.system_x = v_ship.x
    AND r.system_y = v_ship.y
    AND r.system_z = v_ship.z
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE' USING ERRCODE = '55000';
  END IF;

  IF v_mission.stranded_at + interval '3 hours' <= v_now THEN
    RAISE EXCEPTION 'RESCUE_MISSION_EXPIRED' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_rescue_mission_rejections AS r
    WHERE r.mission_id = v_mission.id AND r.player_id = v_user_id
  ) THEN
    RAISE EXCEPTION 'RESCUE_MISSION_REJECTED' USING ERRCODE = '55000';
  END IF;

  INSERT INTO public.ship_rescue_mission_acceptances (mission_id, player_id)
  VALUES (v_mission.id, v_user_id)
  ON CONFLICT (mission_id, player_id) DO NOTHING;
  GET DIAGNOSTICS v_inserted = ROW_COUNT;

  SELECT a.accepted_at INTO v_accepted_at
  FROM public.ship_rescue_mission_acceptances AS a
  WHERE a.mission_id = v_mission.id AND a.player_id = v_user_id;

  RETURN jsonb_build_object(
    'mission_id', v_mission.id,
    'ship_name', (SELECT s.name FROM public.ships AS s WHERE s.id = v_mission.ship_id),
    'reward_credits', v_mission.reward_credits,
    'deadline_at', v_mission.stranded_at + interval '3 hours',
    'accepted_at', v_accepted_at,
    'already_registered', v_inserted = 0
  );
END;
$function$


CREATE OR REPLACE FUNCTION private.reject_ship_rescue_mission(p_mission_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
  v_inserted integer := 0;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_mission_id IS NULL THEN
    RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE' USING ERRCODE = '22023';
  END IF;

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT r.* INTO v_mission
  FROM public.ship_rescue_missions AS r
  WHERE r.id = p_mission_id
    AND r.status = 'available'
    AND r.stranded_player_id <> v_user_id
    AND r.system_x = v_ship.x
    AND r.system_y = v_ship.y
    AND r.system_z = v_ship.z
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE' USING ERRCODE = '55000';
  END IF;

  IF v_mission.stranded_at + interval '3 hours' <= clock_timestamp() THEN
    RAISE EXCEPTION 'RESCUE_MISSION_EXPIRED' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_rescue_mission_acceptances AS a
    WHERE a.mission_id = v_mission.id AND a.player_id = v_user_id
  ) THEN
    RAISE EXCEPTION 'RESCUE_MISSION_ALREADY_ACCEPTED' USING ERRCODE = '55000';
  END IF;

  INSERT INTO public.ship_rescue_mission_rejections (mission_id, player_id)
  VALUES (v_mission.id, v_user_id)
  ON CONFLICT (mission_id, player_id) DO NOTHING;
  GET DIAGNOSTICS v_inserted = ROW_COUNT;

  RETURN jsonb_build_object(
    'mission_id', v_mission.id,
    'rejected_at', (
      SELECT r.rejected_at
      FROM public.ship_rescue_mission_rejections AS r
      WHERE r.mission_id = v_mission.id AND r.player_id = v_user_id
    ),
    'already_rejected', v_inserted = 0
  );
END;
$function$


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
      SELECT 1 FROM public.ship_rescue_mission_acceptances AS a
      WHERE a.mission_id = r.id AND a.player_id = v_user_id
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_rescue_mission_rejections AS x
      WHERE x.mission_id = r.id AND x.player_id = v_user_id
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
    ON a.mission_id = r.id AND a.player_id = v_user_id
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
    AND r.stranded_at + interval '3 hours' > clock_timestamp();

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
      AND r.status IN ('available', 'accepted', 'recovery_window')
      AND r.rescued_at IS NULL
      AND r.drifted_at IS NULL
      AND r.recovered_at IS NULL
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
$function$


CREATE OR REPLACE FUNCTION public.reject_ship_rescue_mission(p_mission_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT private.reject_ship_rescue_mission(p_mission_id);
$function$


REVOKE ALL ON FUNCTION private.accept_ship_rescue_mission(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.reject_ship_rescue_mission(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.get_ship_rescue_missions_board() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.reject_ship_rescue_mission(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reject_ship_rescue_mission(uuid) TO authenticated;
