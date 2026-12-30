-- Preserve the approach deadline only until physical docking; after docking,
-- a rescuer may complete the return leg without losing the contract.
CREATE OR REPLACE FUNCTION private.prepare_ship_rescue_reward_after_recovery_window()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_installed_value numeric := 0;
BEGIN
  IF OLD.status = 'recovery_window' AND NEW.status = 'available' THEN
    SELECT COALESCE(SUM(
      COALESCE(m.acquisition_price_credits, 0)
      + COALESCE(m.upgrade_acquisition_price_credits, 0)
    ), 0)
    INTO v_installed_value
    FROM public.ship_modules m
    WHERE m.ship_id = NEW.ship_id;

    NEW.reward_credits := round(v_installed_value * 0.30)::bigint;
    NEW.reward_reserved_credits := 0;
    NEW.status := 'pending_funding';
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS prepare_ship_rescue_reward_after_recovery_window ON public.ship_rescue_missions;
CREATE TRIGGER prepare_ship_rescue_reward_after_recovery_window
BEFORE UPDATE OF status ON public.ship_rescue_missions
FOR EACH ROW EXECUTE FUNCTION private.prepare_ship_rescue_reward_after_recovery_window();

CREATE OR REPLACE FUNCTION private.process_expired_ship_rescue_missions()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_now timestamptz := clock_timestamp();
  v_candidate record;
  v_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
  v_trip_lock uuid;
  v_landed_planet smallint;
  v_processed integer := 0;
BEGIN
  -- End the owner's recovery window. The transition trigger snapshots the
  -- installed-module value and queues the contract for treasury funding.
  FOR v_candidate IN
    SELECT r.id, r.ship_id, r.travel_id, r.interplanetary_travel_id
    FROM public.ship_rescue_missions AS r
    WHERE r.status = 'recovery_window'
      AND r.stranded_at + interval '3 hours' <= v_now
    ORDER BY r.stranded_at, r.id
    LIMIT 100
  LOOP
    SELECT s.* INTO v_ship
    FROM public.ships AS s
    WHERE s.id = v_candidate.ship_id
    FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN CONTINUE; END IF;

    IF v_candidate.travel_id IS NOT NULL THEN
      SELECT t.id INTO v_trip_lock FROM public.ship_planetary_travels AS t
      WHERE t.id = v_candidate.travel_id FOR UPDATE SKIP LOCKED;
    ELSE
      SELECT t.id INTO v_trip_lock FROM public.ship_interplanetary_travels AS t
      WHERE t.id = v_candidate.interplanetary_travel_id FOR UPDATE SKIP LOCKED;
    END IF;
    IF NOT FOUND THEN CONTINUE; END IF;

    SELECT r.* INTO v_mission
    FROM public.ship_rescue_missions AS r
    WHERE r.id = v_candidate.id
      AND r.status = 'recovery_window'
      AND r.stranded_at + interval '3 hours' <= v_now
    FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN CONTINUE; END IF;

    IF v_ship.fuel > 0 THEN
      UPDATE public.ship_rescue_missions
      SET status = 'recovered', recovered_at = v_now
      WHERE id = v_mission.id;
      CONTINUE;
    END IF;

    IF v_mission.travel_id IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM public.ship_planetary_travels AS t
        WHERE t.id = v_mission.travel_id
          AND t.status = 'out_of_fuel' AND t.completed_at IS NULL
          AND v_mission.position_x IS NOT NULL AND v_mission.position_y IS NOT NULL
          AND v_ship.space_x = v_mission.position_x AND v_ship.space_y = v_mission.position_y
      ) THEN
        UPDATE public.ship_rescue_missions
        SET status = 'recovered', recovered_at = v_now
        WHERE id = v_mission.id;
        CONTINUE;
      END IF;

      UPDATE public.ship_planetary_travels
      SET completed_at = v_now
      WHERE id = v_mission.travel_id AND completed_at IS NULL AND status = 'out_of_fuel';
    ELSE
      IF NOT EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels AS t
        WHERE t.id = v_mission.interplanetary_travel_id
          AND t.status = 'out_of_fuel' AND t.completed_at IS NULL
          AND v_ship.local_zone_trip_id = t.id
          AND v_ship.local_zone_side = v_mission.side
          AND v_ship.local_zone_coordinate = v_mission.coordinate
      ) THEN
        UPDATE public.ship_rescue_missions
        SET status = 'recovered', recovered_at = v_now
        WHERE id = v_mission.id;
        CONTINUE;
      END IF;

      UPDATE public.ship_interplanetary_travels
      SET completed_at = v_now
      WHERE id = v_mission.interplanetary_travel_id
        AND completed_at IS NULL AND status = 'out_of_fuel';
    END IF;

    UPDATE public.ship_rescue_missions
    SET status = 'available', stranded_at = v_now
    WHERE id = v_mission.id AND status = 'recovery_window';
  END LOOP;

  -- Only unclaimed/public missions expire. Once a rescuer has physically
  -- docked, the three-hour approach deadline no longer applies.
  FOR v_candidate IN
    SELECT r.id, r.ship_id, r.travel_id, r.interplanetary_travel_id
    FROM public.ship_rescue_missions AS r
    WHERE r.status = 'available'
      AND r.stranded_at + interval '3 hours' <= v_now
    ORDER BY r.stranded_at, r.id
    LIMIT 100
  LOOP
    SELECT s.* INTO v_ship
    FROM public.ships AS s
    WHERE s.id = v_candidate.ship_id
    FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN CONTINUE; END IF;

    IF v_candidate.travel_id IS NOT NULL THEN
      SELECT t.id INTO v_trip_lock FROM public.ship_planetary_travels AS t
      WHERE t.id = v_candidate.travel_id FOR UPDATE SKIP LOCKED;
    ELSE
      SELECT t.id INTO v_trip_lock FROM public.ship_interplanetary_travels AS t
      WHERE t.id = v_candidate.interplanetary_travel_id FOR UPDATE SKIP LOCKED;
    END IF;
    IF NOT FOUND THEN CONTINUE; END IF;

    SELECT r.* INTO v_mission
    FROM public.ship_rescue_missions AS r
    WHERE r.id = v_candidate.id
      AND r.status = 'available'
      AND r.stranded_at + interval '3 hours' <= v_now
    FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN CONTINUE; END IF;

    IF v_ship.fuel > 0 THEN
      UPDATE public.ship_rescue_missions
      SET status = 'recovered', recovered_at = v_now
      WHERE id = v_mission.id;
      CONTINUE;
    END IF;

    IF v_mission.travel_id IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM public.ship_planetary_travels AS t
        WHERE t.id = v_mission.travel_id
          AND t.status = 'out_of_fuel' AND t.completed_at IS NOT NULL
          AND v_mission.position_x IS NOT NULL AND v_mission.position_y IS NOT NULL
          AND v_ship.space_x = v_mission.position_x AND v_ship.space_y = v_mission.position_y
      ) THEN
        UPDATE public.ship_rescue_missions
        SET status = 'recovered', recovered_at = v_now
        WHERE id = v_mission.id;
        CONTINUE;
      END IF;
    ELSE
      IF NOT EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels AS t
        WHERE t.id = v_mission.interplanetary_travel_id
          AND t.status = 'out_of_fuel' AND t.completed_at IS NOT NULL
          AND v_ship.local_zone_trip_id = t.id
          AND v_ship.local_zone_side = v_mission.side
          AND v_ship.local_zone_coordinate = v_mission.coordinate
      ) THEN
        UPDATE public.ship_rescue_missions
        SET status = 'recovered', recovered_at = v_now
        WHERE id = v_mission.id;
        CONTINUE;
      END IF;
    END IF;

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

REVOKE ALL ON FUNCTION private.prepare_ship_rescue_reward_after_recovery_window() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.process_expired_ship_rescue_missions() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.get_ship_rescue_missions_board() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_ship_rescue_missions_board() TO authenticated;
