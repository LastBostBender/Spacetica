ALTER TABLE public.ship_rescue_missions
  ADD COLUMN reward_credits bigint NOT NULL DEFAULT 12500,
  ADD COLUMN accepted_by_player_id uuid,
  ADD COLUMN accepted_at timestamptz,
  ADD COLUMN drifted_at timestamptz,
  ADD COLUMN drifted_planet_number smallint,
  ADD CONSTRAINT ship_rescue_missions_reward_credits_check
    CHECK (reward_credits >= 0),
  ADD CONSTRAINT ship_rescue_missions_accepted_by_player_id_fkey
    FOREIGN KEY (accepted_by_player_id)
    REFERENCES public.profiles(id)
    ON DELETE CASCADE,
  ADD CONSTRAINT ship_rescue_missions_drifted_planet_fkey
    FOREIGN KEY (system_x, system_y, system_z, drifted_planet_number)
    REFERENCES public.planets(system_x, system_y, system_z, planet_number)
    ON DELETE RESTRICT;

ALTER TABLE public.ship_rescue_missions
  DROP CONSTRAINT ship_rescue_missions_resolution_state,
  ADD CONSTRAINT ship_rescue_missions_resolution_state CHECK (
    (
      (accepted_by_player_id IS NULL AND accepted_at IS NULL)
      OR (accepted_by_player_id IS NOT NULL AND accepted_at IS NOT NULL)
    )
    AND (
      (
        status = 'available'
        AND accepted_by_player_id IS NULL
        AND rescued_at IS NULL
        AND rescued_by_player_id IS NULL
        AND drifted_at IS NULL
        AND drifted_planet_number IS NULL
      )
      OR (
        status = 'accepted'
        AND accepted_by_player_id IS NOT NULL
        AND rescued_at IS NULL
        AND rescued_by_player_id IS NULL
        AND drifted_at IS NULL
        AND drifted_planet_number IS NULL
      )
      OR (
        status = 'rescued'
        AND accepted_by_player_id IS NOT NULL
        AND rescued_at IS NOT NULL
        AND rescued_by_player_id IS NOT NULL
        AND drifted_at IS NULL
        AND drifted_planet_number IS NULL
      )
      OR (
        status = 'drifted'
        AND rescued_at IS NULL
        AND rescued_by_player_id IS NULL
        AND drifted_at IS NOT NULL
        AND drifted_planet_number IS NOT NULL
      )
    )
  );

CREATE INDEX ship_rescue_missions_open_deadline_idx
  ON public.ship_rescue_missions (stranded_at, id)
  WHERE status IN ('available', 'accepted');

CREATE INDEX ship_rescue_missions_accepted_by_idx
  ON public.ship_rescue_missions (accepted_by_player_id, accepted_at)
  WHERE status = 'accepted';

CREATE OR REPLACE FUNCTION private.accept_ship_rescue_mission(p_mission_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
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

  UPDATE public.ship_rescue_missions AS r
  SET status = 'accepted',
      accepted_by_player_id = v_user_id,
      accepted_at = v_now
  WHERE r.id = v_mission.id;

  RETURN jsonb_build_object(
    'mission_id', v_mission.id,
    'ship_name', (SELECT s.name FROM public.ships AS s WHERE s.id = v_mission.ship_id),
    'reward_credits', v_mission.reward_credits,
    'deadline_at', v_mission.stranded_at + interval '3 hours'
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.get_ship_rescue_missions_board()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_available jsonb;
  v_active jsonb;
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
    AND r.stranded_at + interval '3 hours' > clock_timestamp();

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
      'accepted_at', r.accepted_at
    ) ORDER BY r.accepted_at, r.stranded_at, r.id
  ), '[]'::jsonb)
  INTO v_active
  FROM public.ship_rescue_missions AS r
  JOIN public.ships AS stranded_ship ON stranded_ship.id = r.ship_id
  LEFT JOIN public.profiles AS stranded_captain ON stranded_captain.id = r.stranded_player_id
  JOIN public.planets AS reference_planet
    ON reference_planet.system_x = r.system_x
   AND reference_planet.system_y = r.system_y
   AND reference_planet.system_z = r.system_z
   AND reference_planet.planet_number = r.reference_planet_number
  WHERE r.status = 'accepted'
    AND r.accepted_by_player_id = v_user_id;

  RETURN jsonb_build_object(
    'available_rescue_missions', v_available,
    'active_rescue_missions', v_active
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.process_expired_ship_rescue_missions()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_now timestamptz := clock_timestamp();
  v_candidate record;
  v_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
  v_landed_planet smallint;
  v_processed integer := 0;
BEGIN
  FOR v_candidate IN
    SELECT r.id, r.ship_id
    FROM public.ship_rescue_missions AS r
    WHERE r.status IN ('available', 'accepted')
      AND r.stranded_at + interval '3 hours' <= v_now
    ORDER BY r.stranded_at, r.id
    LIMIT 100
  LOOP
    SELECT s.* INTO v_ship
    FROM public.ships AS s
    WHERE s.id = v_candidate.ship_id
    FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN CONTINUE; END IF;

    SELECT r.* INTO v_mission
    FROM public.ship_rescue_missions AS r
    WHERE r.id = v_candidate.id
      AND r.status IN ('available', 'accepted')
      AND r.stranded_at + interval '3 hours' <= v_now
    FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN CONTINUE; END IF;

    SELECT p.planet_number INTO v_landed_planet
    FROM public.planets AS p
    WHERE p.system_x = v_mission.system_x
      AND p.system_y = v_mission.system_y
      AND p.system_z = v_mission.system_z
    ORDER BY random()
    LIMIT 1;
    IF NOT FOUND THEN CONTINUE; END IF;

    UPDATE public.ships AS s
    SET planet_number = v_landed_planet,
        space_x = NULL,
        space_y = NULL,
        local_zone_trip_id = NULL,
        local_zone_side = NULL,
        local_zone_coordinate = NULL
    WHERE s.id = v_ship.id;

    UPDATE public.ship_rescue_missions AS r
    SET status = 'drifted',
        drifted_at = v_now,
        drifted_planet_number = v_landed_planet
    WHERE r.id = v_mission.id;

    v_processed := v_processed + 1;
  END LOOP;
  RETURN v_processed;
END;
$function$;

CREATE OR REPLACE FUNCTION public.accept_ship_rescue_mission(p_mission_id uuid)
RETURNS jsonb LANGUAGE sql SET search_path TO ''
AS $function$
  SELECT private.accept_ship_rescue_mission(p_mission_id);
$function$;

CREATE OR REPLACE FUNCTION public.get_ship_rescue_missions_board()
RETURNS jsonb LANGUAGE sql SET search_path TO ''
AS $function$
  SELECT private.get_ship_rescue_missions_board();
$function$;

REVOKE ALL ON FUNCTION private.accept_ship_rescue_mission(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.get_ship_rescue_missions_board() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.process_expired_ship_rescue_missions() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.accept_ship_rescue_mission(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_ship_rescue_missions_board() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_ship_rescue_mission(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_ship_rescue_missions_board() TO authenticated;

SELECT cron.unschedule(jobid)
FROM cron.job
WHERE jobname = 'spacetica-expire-ship-rescue-missions';

SELECT cron.schedule(
  'spacetica-expire-ship-rescue-missions',
  '5 seconds',
  'SELECT private.process_expired_ship_rescue_missions();'
);
