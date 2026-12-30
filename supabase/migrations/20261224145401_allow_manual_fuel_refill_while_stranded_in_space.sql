CREATE OR REPLACE FUNCTION private.prepare_ship_supply_refill(p_player_id uuid)
RETURNS TABLE(ship_id uuid, trip_id uuid, travel_type text, refill_at timestamptz, error_code text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_ship_id uuid;
  v_trip_id uuid;
  v_travel_type text;
  v_completed_at timestamptz;
  v_trip_status text;
  v_refill_at timestamptz;
  v_previous_game_event_as_of text;
  v_has_space_position boolean;
BEGIN
  IF auth.uid() IS NULL OR auth.uid() <> p_player_id THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('ship-supply-refill:' || p_player_id::text, 0)
  );

  SELECT t.id, s.id, 'planetary'::text
  INTO v_trip_id, v_ship_id, v_travel_type
  FROM public.ship_planetary_travels AS t
  JOIN public.ships AS s ON s.id = t.ship_id
  WHERE s.player_id = p_player_id
    AND t.completed_at IS NULL
  ORDER BY t.departed_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    SELECT t.id, s.id, 'interplanetary'::text
    INTO v_trip_id, v_ship_id, v_travel_type
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE s.player_id = p_player_id
      AND t.completed_at IS NULL
    ORDER BY t.departed_at DESC
    LIMIT 1;
  END IF;

  IF NOT FOUND THEN
    SELECT
      s.id,
      (
        (s.space_x IS NOT NULL AND s.space_y IS NOT NULL)
        OR (s.local_zone_side IS NOT NULL AND s.local_zone_coordinate IS NOT NULL)
      )
    INTO v_ship_id, v_has_space_position
    FROM public.ships AS s
    WHERE s.player_id = p_player_id
    LIMIT 1;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.interstellar_carrier_reservations AS r
      WHERE r.ship_id = v_ship_id
        AND (
          r.status IN ('boarded', 'in_transit')
          OR (r.status = 'reserved' AND r.reservation_expires_at > clock_timestamp())
        )
    ) THEN
      RETURN QUERY SELECT
        v_ship_id, NULL::uuid, NULL::text, clock_timestamp(),
        'SHIP_ON_INTERSTELLAR_CARRIER'::text;
      RETURN;
    END IF;

    IF private.market_ship_is_docked(v_ship_id) THEN
      RETURN QUERY SELECT
        v_ship_id, NULL::uuid, 'docked'::text, clock_timestamp(), NULL::text;
      RETURN;
    ELSIF COALESCE(v_has_space_position, false) THEN
      -- A stationary ship in orbital/interplanetary space can still transfer
      -- fuel from an installed liquid tank into its engine.
      RETURN QUERY SELECT
        v_ship_id, NULL::uuid, 'stationary'::text, clock_timestamp(), NULL::text;
      RETURN;
    ELSE
      RETURN QUERY SELECT
        v_ship_id, NULL::uuid, NULL::text, clock_timestamp(),
        'SHIP_NOT_DOCKED_AT_PLANET'::text;
    END IF;
    RETURN;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = v_ship_id
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RETURN QUERY SELECT
      v_ship_id, NULL::uuid, NULL::text, clock_timestamp(),
      'SHIP_ON_INTERSTELLAR_CARRIER'::text;
    RETURN;
  END IF;

  -- Settle elapsed travel consumption before transferring fuel.
  PERFORM private.process_planetary_travel_ticks(p_player_id);
  PERFORM private.process_interplanetary_travel_ticks(p_player_id);

  v_refill_at := clock_timestamp();
  v_previous_game_event_as_of := current_setting('spacetica.game_event_as_of', true);
  PERFORM set_config('spacetica.game_event_as_of', v_refill_at::text, true);
  PERFORM private.process_food_consumption_ticks(p_player_id);
  PERFORM private.process_water_consumption_ticks(p_player_id);
  PERFORM set_config(
    'spacetica.game_event_as_of',
    COALESCE(v_previous_game_event_as_of, ''),
    true
  );

  -- Lock the trip and ship only after settlement so SKIP LOCKED processors
  -- do not skip the trip currently being prepared for a manual transfer.
  IF v_travel_type = 'planetary' THEN
    SELECT t.completed_at, t.status
    INTO v_completed_at, v_trip_status
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.id = v_trip_id
      AND s.id = v_ship_id
    FOR UPDATE OF t, s;
  ELSE
    SELECT t.completed_at, t.status
    INTO v_completed_at, v_trip_status
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.id = v_trip_id
      AND s.id = v_ship_id
    FOR UPDATE OF t, s;
  END IF;

  IF NOT FOUND OR v_completed_at IS NOT NULL THEN
    SELECT
      (
        (s.space_x IS NOT NULL AND s.space_y IS NOT NULL)
        OR (s.local_zone_side IS NOT NULL AND s.local_zone_coordinate IS NOT NULL)
      )
    INTO v_has_space_position
    FROM public.ships AS s
    WHERE s.id = v_ship_id
      AND s.player_id = p_player_id;

    IF v_trip_status = 'out_of_fuel'
       AND COALESCE(v_has_space_position, false) THEN
      -- Fuel depletion closes the trip and creates a rescue state. Allow
      -- manual engine refueling without reopening or resuming that trip.
      v_trip_id := NULL;
      v_travel_type := 'stationary';
    ELSIF private.market_ship_is_docked(v_ship_id) THEN
      v_trip_id := NULL;
      v_travel_type := 'docked';
    ELSE
      RETURN QUERY SELECT
        v_ship_id, NULL::uuid, v_travel_type, v_refill_at,
        'SHIP_NOT_IN_ACTIVE_LOCAL_FLIGHT'::text;
      RETURN;
    END IF;
  END IF;

  RETURN QUERY SELECT
    v_ship_id, v_trip_id, v_travel_type, v_refill_at, NULL::text;
END;
$function$;
