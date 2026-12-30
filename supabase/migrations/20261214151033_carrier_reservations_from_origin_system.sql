
-- Allow players to reserve a carrier seat from anywhere in their origin system.
-- The reservation targets the next loading window at that system's port.
-- Automatic boarding remains restricted to the jump-port planet.

CREATE OR REPLACE FUNCTION private.next_interstellar_carrier_reservation_cycle(
  p_carrier_id uuid,
  p_player_port_side text,
  p_as_of timestamptz DEFAULT NULL
)
RETURNS timestamptz
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_carrier public.interstellar_carriers%ROWTYPE;
  v_now timestamptz := COALESCE(p_as_of, statement_timestamp());
  v_cycle_start timestamptz;
BEGIN
  IF p_player_port_side NOT IN ('a', 'b') THEN
    RAISE EXCEPTION 'INVALID_CARRIER_PORT_SIDE' USING ERRCODE = '22023';
  END IF;

  SELECT c.*
  INTO v_carrier
  FROM public.interstellar_carriers AS c
  WHERE c.id = p_carrier_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_carrier.phase = 'loading' THEN
    IF v_carrier.current_port_side = p_player_port_side THEN
      IF v_carrier.passenger_count >= v_carrier.seat_capacity THEN
        -- A full carrier departs immediately; target the next return to this port.
        v_cycle_start := v_now + interval '14 hours';
      ELSIF v_now < v_carrier.phase_started_at + interval '105 minutes' THEN
        v_cycle_start := v_carrier.phase_started_at;
      ELSE
        -- The loading deadline passed; include last-call and the round trip.
        v_cycle_start := v_carrier.phase_started_at + interval '16 hours';
      END IF;
    ELSE
      -- The carrier is loading at the other endpoint; it arrives here after transit.
      IF v_carrier.passenger_count >= v_carrier.seat_capacity THEN
        v_cycle_start := v_now + interval '6 hours';
      ELSE
        v_cycle_start := v_carrier.phase_started_at + interval '8 hours';
      END IF;
    END IF;

  ELSIF v_carrier.phase = 'last_call' THEN
    IF v_carrier.current_port_side = p_player_port_side THEN
      v_cycle_start := v_carrier.phase_started_at + interval '14 hours 15 minutes';
    ELSE
      v_cycle_start := v_carrier.phase_started_at + interval '6 hours 15 minutes';
    END IF;

  ELSIF v_carrier.phase = 'in_transit' THEN
    IF v_carrier.current_port_side = p_player_port_side THEN
      v_cycle_start := v_carrier.phase_started_at + interval '14 hours';
    ELSE
      v_cycle_start := v_carrier.phase_started_at + interval '6 hours';
    END IF;
  ELSE
    RAISE EXCEPTION 'INVALID_INTERSTELLAR_CARRIER_PHASE: %', v_carrier.phase
      USING ERRCODE = '22000';
  END IF;

  RETURN v_cycle_start;
END;
$function$;

REVOKE ALL ON FUNCTION private.next_interstellar_carrier_reservation_cycle(uuid, text, timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_interstellar_carrier_agency()
RETURNS TABLE (
  carrier_id uuid,
  origin_port_planet_name text,
  destination_x smallint,
  destination_y smallint,
  destination_z smallint,
  destination_system_name text,
  destination_port_planet_name text,
  phase_system_name text,
  phase text,
  current_port_side text,
  is_current_port boolean,
  phase_started_at timestamptz,
  passenger_count smallint,
  seat_capacity smallint,
  available_seats smallint,
  availability_is_next_cycle boolean,
  fare_credits bigint,
  next_departure_at timestamptz,
  reservation_closes_at timestamptz
)
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  WITH player_ship AS (
    SELECT s.id, s.x, s.y, s.z
    FROM public.ships AS s
    WHERE s.player_id = (SELECT auth.uid())
    LIMIT 1
  ),
  local_routes AS (
    SELECT
      c.*,
      ps.x AS origin_x,
      ps.y AS origin_y,
      ps.z AS origin_z,
      CASE
        WHEN c.a_x = ps.x AND c.a_y = ps.y AND c.a_z = ps.z THEN 'a'
        ELSE 'b'
      END AS player_port_side
    FROM public.interstellar_carriers AS c
    CROSS JOIN player_ship AS ps
    WHERE (
      c.a_x = ps.x AND c.a_y = ps.y AND c.a_z = ps.z
    ) OR (
      c.b_x = ps.x AND c.b_y = ps.y AND c.b_z = ps.z
    )
  ),
  target_routes AS (
    SELECT
      route.*,
      target.cycle_started_at AS target_cycle_started_at
    FROM local_routes AS route
    CROSS JOIN LATERAL (
      SELECT private.next_interstellar_carrier_reservation_cycle(
        route.id,
        route.player_port_side,
        statement_timestamp()
      ) AS cycle_started_at
    ) AS target
  )
  SELECT
    route.id AS carrier_id,
    origin_port.name AS origin_port_planet_name,
    destination_system.x AS destination_x,
    destination_system.y AS destination_y,
    destination_system.z AS destination_z,
    destination_system.name AS destination_system_name,
    destination_port.name AS destination_port_planet_name,
    phase_system.name AS phase_system_name,
    route.phase,
    route.current_port_side,
    route.current_port_side = route.player_port_side AS is_current_port,
    route.phase_started_at,
    route.passenger_count,
    route.seat_capacity,
    GREATEST(
      0,
      route.seat_capacity::integer
        - CASE
            WHEN route.phase = 'loading'
              AND route.current_port_side = route.player_port_side
              AND route.phase_started_at = route.target_cycle_started_at
              AND statement_timestamp() < route.target_cycle_started_at + interval '105 minutes'
            THEN route.passenger_count::integer
            ELSE 0
          END
        - (
          SELECT COUNT(*)::integer
          FROM public.interstellar_carrier_reservations AS reservation
          WHERE reservation.carrier_id = route.id
            AND reservation.departure_port_side = route.player_port_side
            AND reservation.cycle_started_at = route.target_cycle_started_at
            AND reservation.status = 'reserved'
            AND reservation.reservation_expires_at > statement_timestamp()
        )
    )::smallint AS available_seats,
    NOT (
      route.phase = 'loading'
      AND route.current_port_side = route.player_port_side
      AND route.phase_started_at = route.target_cycle_started_at
      AND statement_timestamp() < route.target_cycle_started_at + interval '105 minutes'
    ) AS availability_is_next_cycle,
    CASE
      WHEN route.player_port_side = 'a' THEN route.fare_from_a_credits
      ELSE route.fare_from_b_credits
    END AS fare_credits,
    route.target_cycle_started_at + interval '2 hours' AS next_departure_at,
    route.target_cycle_started_at + interval '105 minutes' AS reservation_closes_at
  FROM target_routes AS route
  JOIN public.systems AS origin_system
    ON origin_system.x = route.origin_x
    AND origin_system.y = route.origin_y
    AND origin_system.z = route.origin_z
  JOIN public.planets AS origin_port
    ON origin_port.system_x = origin_system.x
    AND origin_port.system_y = origin_system.y
    AND origin_port.system_z = origin_system.z
    AND origin_port.planet_number = origin_system.jump_port_planet
  JOIN public.systems AS destination_system
    ON destination_system.x = CASE
      WHEN route.player_port_side = 'a' THEN route.b_x
      ELSE route.a_x
    END
    AND destination_system.y = CASE
      WHEN route.player_port_side = 'a' THEN route.b_y
      ELSE route.a_y
    END
    AND destination_system.z = CASE
      WHEN route.player_port_side = 'a' THEN route.b_z
      ELSE route.a_z
    END
  JOIN public.planets AS destination_port
    ON destination_port.system_x = destination_system.x
    AND destination_port.system_y = destination_system.y
    AND destination_port.system_z = destination_system.z
    AND destination_port.planet_number = destination_system.jump_port_planet
  JOIN public.systems AS phase_system
    ON phase_system.x = CASE
      WHEN route.current_port_side = 'a' THEN route.a_x
      ELSE route.b_x
    END
    AND phase_system.y = CASE
      WHEN route.current_port_side = 'a' THEN route.a_y
      ELSE route.b_y
    END
    AND phase_system.z = CASE
      WHEN route.current_port_side = 'a' THEN route.a_z
      ELSE route.b_z
    END
  WHERE (SELECT auth.uid()) IS NOT NULL
  ORDER BY destination_system.x, destination_system.y, destination_system.z;
$function$;

COMMENT ON FUNCTION public.get_interstellar_carrier_agency() IS
  'Returns adjacent carrier routes for the authenticated ship and advertises the next loading cycle at the player''s origin-system port. Future-cycle seats can be reserved from anywhere in that system.';

REVOKE ALL ON FUNCTION public.get_interstellar_carrier_agency()
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_interstellar_carrier_agency()
  TO authenticated;

CREATE OR REPLACE FUNCTION public.reserve_interstellar_carrier(p_carrier_id uuid)
RETURNS public.interstellar_carrier_reservations
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  initial_ship_id uuid;
  ship_row public.ships%ROWTYPE;
  carrier_row public.interstellar_carriers%ROWTYPE;
  reservation_row public.interstellar_carrier_reservations%ROWTYPE;
  player_port_side text;
  departure_x smallint;
  departure_y smallint;
  departure_z smallint;
  arrival_x smallint;
  arrival_y smallint;
  arrival_z smallint;
  fare_value bigint;
  target_cycle_started_at timestamptz;
  reservation_cutoff timestamptz;
  current_time_value timestamptz;
  reserved_seats integer;
  current_cycle_passengers integer;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.id
  INTO initial_ship_id
  FROM public.ships AS s
  WHERE s.player_id = player_id_value
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  -- Lock the carrier before the ship, matching the carrier cycle processor.
  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = p_carrier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT s.*
  INTO ship_row
  FROM public.ships AS s
  WHERE s.id = initial_ship_id
    AND s.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.interstellar_carrier_reservations AS r
  SET status = 'expired',
      expired_at = r.reservation_expires_at
  WHERE r.player_id = player_id_value
    AND r.status = 'reserved'
    AND r.reservation_expires_at <= clock_timestamp();

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.player_id = player_id_value
      AND r.status IN ('reserved', 'boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'ACTIVE_INTERSTELLAR_RESERVATION_EXISTS' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_row.id
      AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  IF private.has_active_bank_debt(
    player_id_value,
    ship_row.x,
    ship_row.y,
    ship_row.z
  ) THEN
    RAISE EXCEPTION 'BANK_ACTIVE_DEBT_BLOCKS_INTERSTELLAR_TRAVEL' USING ERRCODE = '55000';
  END IF;

  IF carrier_row.a_x = ship_row.x
     AND carrier_row.a_y = ship_row.y
     AND carrier_row.a_z = ship_row.z THEN
    player_port_side := 'a';
    departure_x := carrier_row.a_x;
    departure_y := carrier_row.a_y;
    departure_z := carrier_row.a_z;
    arrival_x := carrier_row.b_x;
    arrival_y := carrier_row.b_y;
    arrival_z := carrier_row.b_z;
    fare_value := carrier_row.fare_from_a_credits;
  ELSIF carrier_row.b_x = ship_row.x
     AND carrier_row.b_y = ship_row.y
     AND carrier_row.b_z = ship_row.z THEN
    player_port_side := 'b';
    departure_x := carrier_row.b_x;
    departure_y := carrier_row.b_y;
    departure_z := carrier_row.b_z;
    arrival_x := carrier_row.a_x;
    arrival_y := carrier_row.a_y;
    arrival_z := carrier_row.a_z;
    fare_value := carrier_row.fare_from_b_credits;
  ELSE
    RAISE EXCEPTION 'SHIP_MUST_BE_IN_CARRIER_ORIGIN_SYSTEM' USING ERRCODE = '55000';
  END IF;

  IF fare_value IS NULL THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_FARE_NOT_CONFIGURED' USING ERRCODE = '55000';
  END IF;

  current_time_value := clock_timestamp();
  target_cycle_started_at := private.next_interstellar_carrier_reservation_cycle(
    carrier_row.id,
    player_port_side,
    current_time_value
  );
  reservation_cutoff := target_cycle_started_at + interval '105 minutes';

  IF target_cycle_started_at IS NULL OR current_time_value >= reservation_cutoff THEN
    RAISE EXCEPTION 'RESERVATION_WINDOW_CLOSED' USING ERRCODE = '55000';
  END IF;

  current_cycle_passengers := CASE
    WHEN carrier_row.phase = 'loading'
      AND carrier_row.current_port_side = player_port_side
      AND carrier_row.phase_started_at = target_cycle_started_at
      AND current_time_value < reservation_cutoff
    THEN carrier_row.passenger_count::integer
    ELSE 0
  END;

  SELECT COUNT(*)::integer
  INTO reserved_seats
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.carrier_id = carrier_row.id
    AND r.cycle_started_at = target_cycle_started_at
    AND r.departure_port_side = player_port_side
    AND r.status = 'reserved'
    AND r.reservation_expires_at > current_time_value;

  IF current_cycle_passengers + reserved_seats >= carrier_row.seat_capacity THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NO_RESERVED_SEATS_AVAILABLE' USING ERRCODE = '55000';
  END IF;

  IF ship_row.credits < fare_value THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '22003';
  END IF;

  UPDATE public.ships AS s
  SET credits = s.credits - fare_value
  WHERE s.id = ship_row.id;

  INSERT INTO public.interstellar_carrier_reservations (
    carrier_id,
    player_id,
    ship_id,
    departure_port_side,
    departure_x,
    departure_y,
    departure_z,
    arrival_x,
    arrival_y,
    arrival_z,
    cycle_started_at,
    reserved_at,
    reservation_expires_at,
    ticket_fare_credits,
    status
  )
  VALUES (
    carrier_row.id,
    player_id_value,
    ship_row.id,
    player_port_side,
    departure_x,
    departure_y,
    departure_z,
    arrival_x,
    arrival_y,
    arrival_z,
    target_cycle_started_at,
    current_time_value,
    reservation_cutoff,
    fare_value,
    'reserved'
  )
  RETURNING * INTO reservation_row;

  IF fare_value > 0 THEN
    INSERT INTO public.bank_transactions (
      system_x,
      system_y,
      system_z,
      player_id,
      ship_id,
      event_type,
      amount_credits,
      treasury_delta_credits,
      ship_delta_credits,
      metadata
    )
    VALUES (
      departure_x,
      departure_y,
      departure_z,
      player_id_value,
      ship_row.id,
      'carrier_ticket_purchase',
      fare_value,
      0,
      -fare_value,
      jsonb_build_object(
        'reservation_id', reservation_row.id,
        'carrier_id', carrier_row.id,
        'boarding_source', 'reservation',
        'cycle_started_at', target_cycle_started_at
      )
    );
  END IF;

  RETURN reservation_row;
END;
$function$;

COMMENT ON FUNCTION public.reserve_interstellar_carrier(uuid) IS
  'Reserves a seat for the authenticated player from anywhere within the carrier origin solar system. The reservation is bound to the next loading window there; automatic boarding still requires docking at that system''s jump-port planet during that window.';

REVOKE ALL ON FUNCTION public.reserve_interstellar_carrier(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.reserve_interstellar_carrier(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.cancel_interstellar_carrier_reservation(
  p_reservation_id uuid
)
RETURNS public.interstellar_carrier_reservations
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  initial_reservation public.interstellar_carrier_reservations%ROWTYPE;
  reservation_row public.interstellar_carrier_reservations%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  carrier_row public.interstellar_carriers%ROWTYPE;
  treasury_row public.bank_treasuries%ROWTYPE;
  refund_percent_value smallint;
  refund_value bigint;
  cancellation_fee_value bigint;
  now_value timestamptz;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT r.*
  INTO initial_reservation
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = p_reservation_id
    AND r.player_id = player_id_value;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT t.*
  INTO treasury_row
  FROM public.bank_treasuries AS t
  WHERE t.system_x = initial_reservation.departure_x
    AND t.system_y = initial_reservation.departure_y
    AND t.system_z = initial_reservation.departure_z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = initial_reservation.carrier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  -- Lock reservation before ship, matching the boarding worker's lock order.
  SELECT r.*
  INTO reservation_row
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = p_reservation_id
    AND r.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF reservation_row.departure_x <> initial_reservation.departure_x
     OR reservation_row.departure_y <> initial_reservation.departure_y
     OR reservation_row.departure_z <> initial_reservation.departure_z THEN
    RAISE EXCEPTION 'CARRIER_RESERVATION_CHANGED_RETRY' USING ERRCODE = '40001';
  END IF;

  IF reservation_row.status IN ('cancelled', 'expired', 'disembarked', 'completed') THEN
    RETURN reservation_row;
  ELSIF reservation_row.status IN ('boarded', 'in_transit') THEN
    RAISE EXCEPTION 'CARRIER_TICKET_ALREADY_USED' USING ERRCODE = '55000';
  END IF;

  SELECT s.*
  INTO ship_row
  FROM public.ships AS s
  WHERE s.id = reservation_row.ship_id
    AND s.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  now_value := clock_timestamp();

  IF now_value >= reservation_row.reservation_expires_at THEN
    UPDATE public.interstellar_carrier_reservations AS r
    SET status = 'expired',
        expired_at = reservation_row.reservation_expires_at
    WHERE r.id = reservation_row.id
    RETURNING r.* INTO reservation_row;

    RETURN reservation_row;
  END IF;

  SELECT p.cancellation_refund_percent
  INTO refund_percent_value
  FROM private.interstellar_carrier_reservation_policy AS p
  WHERE p.singleton = true;

  IF refund_percent_value IS NULL THEN
    RAISE EXCEPTION 'CANCELLATION_REFUND_POLICY_NOT_CONFIGURED' USING ERRCODE = '55000';
  END IF;

  refund_value := floor(
    reservation_row.ticket_fare_credits::numeric
    * refund_percent_value::numeric
    / 100
  )::bigint;
  cancellation_fee_value := reservation_row.ticket_fare_credits - refund_value;

  IF refund_value > 0
     AND ship_row.credits > 9223372036854775807::bigint - refund_value THEN
    RAISE EXCEPTION 'CREDIT_BALANCE_OVERFLOW' USING ERRCODE = '22003';
  END IF;

  UPDATE public.ships AS s
  SET credits = s.credits + refund_value
  WHERE s.id = ship_row.id;

  UPDATE public.interstellar_carrier_reservations AS r
  SET status = 'cancelled',
      cancelled_at = now_value,
      refunded_credits = refund_value
  WHERE r.id = reservation_row.id
  RETURNING r.* INTO reservation_row;

  IF refund_value > 0 THEN
    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id,
      event_type, amount_credits, treasury_delta_credits, ship_delta_credits, metadata
    )
    VALUES (
      reservation_row.departure_x, reservation_row.departure_y, reservation_row.departure_z,
      player_id_value, ship_row.id, 'carrier_ticket_refund', refund_value, 0, refund_value,
      jsonb_build_object(
        'reservation_id', reservation_row.id,
        'ticket_fare_credits', reservation_row.ticket_fare_credits
      )
    );
  END IF;

  IF cancellation_fee_value > 0 THEN
    UPDATE public.bank_treasuries AS t
    SET treasury_credits = t.treasury_credits + cancellation_fee_value,
        updated_at = now_value
    WHERE t.system_x = reservation_row.departure_x
      AND t.system_y = reservation_row.departure_y
      AND t.system_z = reservation_row.departure_z;

    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id,
      event_type, amount_credits, treasury_delta_credits, ship_delta_credits, metadata
    )
    VALUES (
      reservation_row.departure_x, reservation_row.departure_y, reservation_row.departure_z,
      player_id_value, ship_row.id, 'fine_income', cancellation_fee_value,
      cancellation_fee_value, 0,
      jsonb_build_object(
        'source', 'interstellar_carrier_cancellation',
        'reservation_id', reservation_row.id,
        'ticket_fare_credits', reservation_row.ticket_fare_credits,
        'refunded_credits', refund_value
      )
    );
  END IF;

  RETURN reservation_row;
END;
$function$;

REVOKE ALL ON FUNCTION public.cancel_interstellar_carrier_reservation(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cancel_interstellar_carrier_reservation(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION private.try_board_interstellar_carrier_ship(
  p_ship_id uuid,
  p_as_of timestamptz DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  tick_time timestamptz := COALESCE(p_as_of, clock_timestamp());
  initial_reservation public.interstellar_carrier_reservations%ROWTYPE;
  reservation_row public.interstellar_carrier_reservations%ROWTYPE;
  carrier_row public.interstellar_carriers%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  jump_port_planet_value smallint;
  active_reserved_seats integer;
BEGIN
  SELECT r.*
  INTO initial_reservation
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.ship_id = p_ship_id
    AND r.status = 'reserved'
    AND r.reservation_expires_at > tick_time
  ORDER BY r.reserved_at, r.id
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  -- Carrier -> reservation -> ship matches carrier cycle settlement ordering.
  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = initial_reservation.carrier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  SELECT r.*
  INTO reservation_row
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = initial_reservation.id
    AND r.status = 'reserved'
    AND r.reservation_expires_at > tick_time
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  SELECT s.*
  INTO ship_row
  FROM public.ships AS s
  WHERE s.id = p_ship_id
  FOR UPDATE;

  IF NOT FOUND
     OR ship_row.space_x IS NOT NULL
     OR ship_row.space_y IS NOT NULL
     OR ship_row.local_zone_trip_id IS NOT NULL THEN
    RETURN NULL;
  END IF;

  IF carrier_row.phase <> 'loading'
     OR carrier_row.current_port_side <> reservation_row.departure_port_side
     OR carrier_row.phase_started_at < reservation_row.cycle_started_at
     OR carrier_row.phase_started_at >= reservation_row.reservation_expires_at
     OR tick_time >= reservation_row.reservation_expires_at THEN
    RETURN NULL;
  END IF;

  IF ship_row.x <> reservation_row.departure_x
     OR ship_row.y <> reservation_row.departure_y
     OR ship_row.z <> reservation_row.departure_z THEN
    RETURN NULL;
  END IF;

  IF private.has_active_bank_debt(
    ship_row.player_id,
    reservation_row.departure_x,
    reservation_row.departure_y,
    reservation_row.departure_z
  ) THEN
    RETURN NULL;
  END IF;

  SELECT s.jump_port_planet
  INTO jump_port_planet_value
  FROM public.systems AS s
  WHERE s.x = ship_row.x
    AND s.y = ship_row.y
    AND s.z = ship_row.z;

  IF NOT FOUND OR ship_row.planet_number <> jump_port_planet_value THEN
    RETURN NULL;
  END IF;

  SELECT COUNT(*)::integer
  INTO active_reserved_seats
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.carrier_id = carrier_row.id
    AND r.cycle_started_at = reservation_row.cycle_started_at
    AND r.departure_port_side = reservation_row.departure_port_side
    AND r.status = 'reserved'
    AND r.reservation_expires_at > tick_time;

  IF carrier_row.passenger_count + active_reserved_seats > carrier_row.seat_capacity
     OR carrier_row.passenger_count >= carrier_row.seat_capacity THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_CAPACITY_INVARIANT_VIOLATION'
      USING ERRCODE = '23514';
  END IF;

  UPDATE public.interstellar_carriers AS c
  SET passenger_count = c.passenger_count + 1
  WHERE c.id = carrier_row.id
    AND c.phase = 'loading'
    AND c.current_port_side = reservation_row.departure_port_side
    AND c.phase_started_at >= reservation_row.cycle_started_at
    AND c.phase_started_at < reservation_row.reservation_expires_at
    AND c.passenger_count < c.seat_capacity
  RETURNING c.* INTO carrier_row;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_CAPACITY_INVARIANT_VIOLATION'
      USING ERRCODE = '23514';
  END IF;

  UPDATE public.interstellar_carrier_reservations AS r
  SET status = 'boarded',
      boarded_at = tick_time
  WHERE r.id = reservation_row.id
    AND r.status = 'reserved';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_BOARDING_RACE'
      USING ERRCODE = '40001';
  END IF;

  PERFORM private.depart_interstellar_carrier_if_full(carrier_row.id, tick_time);
  RETURN reservation_row.id;
END;
$function$;

COMMENT ON FUNCTION private.try_board_interstellar_carrier_ship(uuid, timestamptz) IS
  'Boards a reserved ship only when it is docked at the correct jump-port planet during the reserved loading window. Supports reservations booked before the carrier arrives.';

REVOKE ALL ON FUNCTION private.try_board_interstellar_carrier_ship(uuid, timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.auto_board_interstellar_carrier_after_reservation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF NEW.status = 'reserved' THEN
    INSERT INTO private.scheduled_game_events AS existing_event (
      event_type,
      aggregate_id,
      player_id,
      scheduled_at,
      payload
    )
    VALUES (
      'interstellar_carrier_reservation_boarding',
      NEW.id,
      NEW.player_id,
      NEW.cycle_started_at,
      jsonb_build_object('reservation_id', NEW.id, 'ship_id', NEW.ship_id)
    )
    ON CONFLICT (event_type, aggregate_id)
    DO UPDATE SET
      player_id = EXCLUDED.player_id,
      scheduled_at = EXCLUDED.scheduled_at,
      payload = EXCLUDED.payload,
      status = 'pending',
      attempt_count = 0,
      failure_count = 0,
      last_attempt_at = NULL,
      last_error = NULL,
      processed_at = NULL;
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.auto_board_interstellar_carrier_after_reservation()
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.auto_board_interstellar_carrier_after_ship_dock()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  reservation_row record;
BEGIN
  FOR reservation_row IN
    SELECT r.id, r.player_id, r.ship_id
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = NEW.id
      AND r.status = 'reserved'
      AND r.reservation_expires_at > clock_timestamp()
    ORDER BY r.reserved_at, r.id
  LOOP
    INSERT INTO private.scheduled_game_events AS existing_event (
      event_type,
      aggregate_id,
      player_id,
      scheduled_at,
      payload
    )
    VALUES (
      'interstellar_carrier_reservation_boarding',
      reservation_row.id,
      reservation_row.player_id,
      clock_timestamp(),
      jsonb_build_object(
        'reservation_id', reservation_row.id,
        'ship_id', reservation_row.ship_id
      )
    )
    ON CONFLICT (event_type, aggregate_id)
    DO UPDATE SET
      player_id = EXCLUDED.player_id,
      scheduled_at = clock_timestamp(),
      payload = EXCLUDED.payload,
      status = 'pending',
      attempt_count = 0,
      failure_count = 0,
      last_attempt_at = NULL,
      last_error = NULL,
      processed_at = NULL;
  END LOOP;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.auto_board_interstellar_carrier_after_ship_dock()
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.process_interstellar_carrier_reservation_boarding(
  p_event_id bigint,
  p_reservation_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  reservation_row public.interstellar_carrier_reservations%ROWTYPE;
  carrier_row public.interstellar_carriers%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  jump_port_planet_value smallint;
  now_value timestamptz := clock_timestamp();
BEGIN
  SELECT r.*
  INTO reservation_row
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = p_reservation_id;

  IF NOT FOUND OR reservation_row.status <> 'reserved' THEN
    UPDATE private.scheduled_game_events AS e
    SET status = 'processed',
        attempt_count = e.attempt_count + 1,
        last_attempt_at = now_value,
        last_error = NULL,
        processed_at = now_value
    WHERE e.id = p_event_id;
    RETURN;
  END IF;

  IF now_value < reservation_row.cycle_started_at THEN
    UPDATE private.scheduled_game_events AS e
    SET scheduled_at = reservation_row.cycle_started_at,
        attempt_count = e.attempt_count + 1,
        last_attempt_at = now_value,
        last_error = NULL
    WHERE e.id = p_event_id;
    RETURN;
  END IF;

  IF now_value >= reservation_row.reservation_expires_at THEN
    PERFORM private.process_interstellar_carrier_reservation_expiration(
      p_reservation_id,
      now_value
    );

    UPDATE private.scheduled_game_events AS e
    SET status = 'processed',
        attempt_count = e.attempt_count + 1,
        last_attempt_at = now_value,
        last_error = NULL,
        processed_at = now_value
    WHERE e.id = p_event_id;
    RETURN;
  END IF;

  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = reservation_row.carrier_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF carrier_row.phase = 'loading'
     AND carrier_row.current_port_side = reservation_row.departure_port_side
     AND carrier_row.phase_started_at >= reservation_row.cycle_started_at
     AND carrier_row.phase_started_at < reservation_row.reservation_expires_at THEN
    SELECT s.*
    INTO ship_row
    FROM public.ships AS s
    WHERE s.id = reservation_row.ship_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'INTERSTELLAR_PASSENGER_SHIP_NOT_FOUND' USING ERRCODE = '23503';
    END IF;

    SELECT s.jump_port_planet
    INTO jump_port_planet_value
    FROM public.systems AS s
    WHERE s.x = ship_row.x
      AND s.y = ship_row.y
      AND s.z = ship_row.z;

    IF ship_row.x = reservation_row.departure_x
       AND ship_row.y = reservation_row.departure_y
       AND ship_row.z = reservation_row.departure_z
       AND ship_row.planet_number = jump_port_planet_value
       AND ship_row.space_x IS NULL
       AND ship_row.space_y IS NULL
       AND ship_row.local_zone_trip_id IS NULL THEN
      PERFORM private.try_board_interstellar_carrier_ship(
        reservation_row.ship_id,
        now_value
      );
    END IF;

    UPDATE private.scheduled_game_events AS e
    SET status = 'processed',
        attempt_count = e.attempt_count + 1,
        last_attempt_at = now_value,
        last_error = NULL,
        processed_at = now_value
    WHERE e.id = p_event_id;
    RETURN;
  END IF;

  -- The carrier's cycle event normally transitions it at this timestamp.
  -- Recheck briefly if the phase transition and boarding event share a tick.
  UPDATE private.scheduled_game_events AS e
  SET scheduled_at = LEAST(
        reservation_row.reservation_expires_at,
        now_value + interval '5 seconds'
      ),
      attempt_count = e.attempt_count + 1,
      last_attempt_at = now_value,
      last_error = NULL
  WHERE e.id = p_event_id;
END;
$function$;

REVOKE ALL ON FUNCTION private.process_interstellar_carrier_reservation_boarding(bigint, uuid)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.process_due_game_events(
  p_batch_size integer DEFAULT 100
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  due_event record;
  current_player_id uuid;
  trip_completed_at timestamptz;
  trip_arrives_at timestamptz;
  trip_departed_at timestamptz;
  trip_fuel_cost numeric;
  trip_fuel_accounted_until timestamptz;
  ship_fuel numeric;
  duration_seconds numeric;
  depletion_at timestamptz;
  next_run_at timestamptz;
  next_carrier_event_at timestamptz;
  processed_count integer := 0;
  batch_limit integer := GREATEST(1, LEAST(COALESCE(p_batch_size, 100), 500));
BEGIN
  FOR due_event IN
    SELECT
      e.id,
      e.event_type,
      e.aggregate_id,
      e.player_id,
      e.attempt_count,
      e.payload,
      e.scheduled_at
    FROM private.scheduled_game_events AS e
    WHERE e.status = 'pending'
      AND e.scheduled_at <= clock_timestamp()
    ORDER BY e.scheduled_at, e.id
    FOR UPDATE SKIP LOCKED
    LIMIT batch_limit
  LOOP
    BEGIN
      IF due_event.event_type IN ('local_consumable_tick', 'local_consumable_finalize') THEN
        PERFORM private.process_local_consumable_game_event(
          due_event.id,
          due_event.event_type,
          due_event.aggregate_id,
          due_event.player_id,
          due_event.scheduled_at,
          due_event.payload->>'travel_type'
        );

      ELSIF due_event.event_type = 'interstellar_carrier_reservation_boarding' THEN
        -- Settle any cycle boundary first; the carrier must be in its target
        -- loading window before the reserved ship can board.
        PERFORM private.process_interstellar_carrier_cycles(clock_timestamp());
        PERFORM private.process_interstellar_carrier_reservation_boarding(
          due_event.id,
          due_event.aggregate_id
        );

      ELSIF due_event.event_type = 'interstellar_carrier_cycles' THEN
        PERFORM private.process_interstellar_carrier_cycles(clock_timestamp());
        next_carrier_event_at := private.next_interstellar_carrier_cycle_at(clock_timestamp());

        UPDATE private.scheduled_game_events AS e
        SET status = CASE WHEN next_carrier_event_at IS NULL THEN 'processed' ELSE 'pending' END,
            scheduled_at = COALESCE(next_carrier_event_at, e.scheduled_at),
            attempt_count = e.attempt_count + 1,
            last_attempt_at = clock_timestamp(),
            last_error = NULL,
            processed_at = CASE WHEN next_carrier_event_at IS NULL THEN clock_timestamp() ELSE NULL END
        WHERE e.id = due_event.id;

      ELSIF due_event.event_type = 'interstellar_carrier_reservation_expiration' THEN
        PERFORM private.process_interstellar_carrier_reservation_expiration(
          due_event.aggregate_id,
          clock_timestamp()
        );

        UPDATE private.scheduled_game_events AS e
        SET status = 'processed',
            attempt_count = e.attempt_count + 1,
            last_attempt_at = clock_timestamp(),
            last_error = NULL,
            processed_at = clock_timestamp()
        WHERE e.id = due_event.id;

      ELSE
        current_player_id := due_event.player_id;

        IF due_event.event_type = 'planetary_travel_tick' THEN
          SELECT s.player_id
          INTO current_player_id
          FROM public.ship_planetary_travels AS t
          JOIN public.ships AS s ON s.id = t.ship_id
          WHERE t.id = due_event.aggregate_id
            AND t.completed_at IS NULL;

          IF FOUND THEN
            PERFORM private.process_planetary_travel_ticks(current_player_id);
          END IF;

          SELECT
            t.completed_at,
            t.arrives_at,
            t.departed_at,
            t.fuel_cost,
            t.fuel_accounted_until,
            s.fuel
          INTO
            trip_completed_at,
            trip_arrives_at,
            trip_departed_at,
            trip_fuel_cost,
            trip_fuel_accounted_until,
            ship_fuel
          FROM public.ship_planetary_travels AS t
          JOIN public.ships AS s ON s.id = t.ship_id
          WHERE t.id = due_event.aggregate_id;

        ELSIF due_event.event_type = 'interplanetary_travel_tick' THEN
          SELECT s.player_id
          INTO current_player_id
          FROM public.ship_interplanetary_travels AS t
          JOIN public.ships AS s ON s.id = t.ship_id
          WHERE t.id = due_event.aggregate_id
            AND t.completed_at IS NULL;

          IF FOUND THEN
            PERFORM private.process_interplanetary_travel_ticks(current_player_id);
          END IF;

          SELECT
            t.completed_at,
            t.arrives_at,
            t.departed_at,
            t.fuel_cost,
            t.fuel_accounted_until,
            s.fuel
          INTO
            trip_completed_at,
            trip_arrives_at,
            trip_departed_at,
            trip_fuel_cost,
            trip_fuel_accounted_until,
            ship_fuel
          FROM public.ship_interplanetary_travels AS t
          JOIN public.ships AS s ON s.id = t.ship_id
          WHERE t.id = due_event.aggregate_id;

        ELSE
          RAISE EXCEPTION 'UNKNOWN_GAME_EVENT_TYPE: %', due_event.event_type;
        END IF;

        IF FOUND
           AND trip_completed_at IS NOT NULL
           AND current_player_id IS NOT NULL THEN
          PERFORM set_config(
            'spacetica.game_event_as_of',
            trip_completed_at::text,
            true
          );
          PERFORM private.process_food_consumption_ticks(current_player_id);
          PERFORM private.process_water_consumption_ticks(current_player_id);
          PERFORM set_config('spacetica.game_event_as_of', '', true);
        END IF;

        IF NOT FOUND OR trip_completed_at IS NOT NULL THEN
          UPDATE private.scheduled_game_events AS e
          SET status = 'processed',
              attempt_count = e.attempt_count + 1,
              last_attempt_at = clock_timestamp(),
              last_error = NULL,
              processed_at = clock_timestamp()
          WHERE e.id = due_event.id;
        ELSE
          duration_seconds := GREATEST(
            0,
            EXTRACT(EPOCH FROM (trip_arrives_at - trip_departed_at))::numeric
          );

          IF trip_fuel_cost > 0 AND duration_seconds > 0 THEN
            depletion_at := trip_fuel_accounted_until
              + make_interval(secs => (
                  GREATEST(0, ship_fuel) * duration_seconds / trip_fuel_cost
                )::double precision);
          ELSE
            depletion_at := trip_arrives_at;
          END IF;

          next_run_at := LEAST(trip_arrives_at, depletion_at);
          IF next_run_at <= clock_timestamp() THEN
            next_run_at := clock_timestamp() + interval '1 second';
          END IF;

          UPDATE private.scheduled_game_events AS e
          SET scheduled_at = next_run_at,
              attempt_count = e.attempt_count + 1,
              last_attempt_at = clock_timestamp(),
              last_error = NULL
          WHERE e.id = due_event.id;
        END IF;
      END IF;

      processed_count := processed_count + 1;

    EXCEPTION WHEN OTHERS THEN
      UPDATE private.scheduled_game_events AS e
      SET failure_count = e.failure_count + 1,
          attempt_count = e.attempt_count + 1,
          last_attempt_at = clock_timestamp(),
          last_error = SQLSTATE || ': ' || SQLERRM,
          scheduled_at = clock_timestamp()
            + make_interval(secs => LEAST(
                300,
                (5 * power(2, LEAST(e.failure_count, 6)))::double precision
              ))
      WHERE e.id = due_event.id;

      processed_count := processed_count + 1;
    END;
  END LOOP;

  RETURN processed_count;
END;
$function$;

COMMENT ON FUNCTION private.process_due_game_events(integer) IS
  'Processes scheduled travel, consumable, carrier cycle, future-reservation boarding and reservation-expiration events without client-side polling.';

REVOKE ALL ON FUNCTION private.process_due_game_events(integer)
  FROM PUBLIC, anon, authenticated, service_role;

