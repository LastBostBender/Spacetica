-- Complete the approved Manhattan-distance fare schedule and add the
-- transactional reservation layer for interstellar carriers.

UPDATE public.interstellar_carriers AS c
SET
  fare_from_a_credits =
    250000::bigint * greatest(
      abs(c.a_x::integer) + abs(c.a_y::integer) + abs(c.a_z::integer),
      abs(c.b_x::integer) + abs(c.b_y::integer) + abs(c.b_z::integer)
    )::bigint,
  fare_from_b_credits =
    250000::bigint * greatest(
      abs(c.a_x::integer) + abs(c.a_y::integer) + abs(c.a_z::integer),
      abs(c.b_x::integer) + abs(c.b_y::integer) + abs(c.b_z::integer)
    )::bigint;

COMMENT ON COLUMN public.interstellar_carriers.fare_from_a_credits IS
  'Ticket fare in integer credits for departures from endpoint A. The approved carrier tariff is 250,000 multiplied by the greater Manhattan distance of the route endpoints from [A,A,A].';
COMMENT ON COLUMN public.interstellar_carriers.fare_from_b_credits IS
  'Ticket fare in integer credits for departures from endpoint B. The approved carrier tariff is 250,000 multiplied by the greater Manhattan distance of the route endpoints from [A,A,A].';

CREATE TABLE public.interstellar_carrier_reservations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  carrier_id uuid NOT NULL
    REFERENCES public.interstellar_carriers(id) ON DELETE RESTRICT,
  player_id uuid NOT NULL
    REFERENCES public.profiles(id) ON DELETE CASCADE,
  ship_id uuid NOT NULL
    REFERENCES public.ships(id) ON DELETE RESTRICT,
  departure_port_side text NOT NULL
    CHECK (departure_port_side IN ('a', 'b')),
  departure_x smallint NOT NULL,
  departure_y smallint NOT NULL,
  departure_z smallint NOT NULL,
  arrival_x smallint NOT NULL,
  arrival_y smallint NOT NULL,
  arrival_z smallint NOT NULL,
  cycle_started_at timestamptz NOT NULL,
  reserved_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  reservation_expires_at timestamptz NOT NULL,
  ticket_fare_credits bigint NOT NULL CHECK (ticket_fare_credits > 0),
  refunded_credits bigint NOT NULL DEFAULT 0
    CHECK (refunded_credits >= 0 AND refunded_credits <= ticket_fare_credits),
  status text NOT NULL DEFAULT 'reserved'
    CHECK (status IN ('reserved', 'cancelled', 'expired', 'boarded', 'completed')),
  cancelled_at timestamptz,
  expired_at timestamptz,
  boarded_at timestamptz,
  completed_at timestamptz,
  CONSTRAINT interstellar_carrier_reservations_expiry_matches_cycle
    CHECK (reservation_expires_at = cycle_started_at + interval '105 minutes')
);

COMMENT ON TABLE public.interstellar_carrier_reservations IS
  'Player-owned, paid seat reservations for one carrier loading cycle. Boarding, transit and completion are advanced by later interstellar travel modules.';
COMMENT ON COLUMN public.interstellar_carrier_reservations.ticket_fare_credits IS
  'Immutable fare snapshot charged when the reservation was created.';
COMMENT ON COLUMN public.interstellar_carrier_reservations.refunded_credits IS
  'Exact integer credits returned by a pre-cutoff cancellation. Expired reservations are not refunded.';
COMMENT ON COLUMN public.interstellar_carrier_reservations.reservation_expires_at IS
  'Guaranteed reservation cutoff: exactly 105 minutes after the carrier loading cycle began.';

CREATE UNIQUE INDEX interstellar_carrier_reservations_one_active_per_player
  ON public.interstellar_carrier_reservations (player_id)
  WHERE status IN ('reserved', 'boarded');

CREATE UNIQUE INDEX interstellar_carrier_reservations_one_active_per_ship
  ON public.interstellar_carrier_reservations (ship_id)
  WHERE status IN ('reserved', 'boarded');

CREATE INDEX interstellar_carrier_reservations_capacity_idx
  ON public.interstellar_carrier_reservations
    (carrier_id, cycle_started_at, status, reservation_expires_at);

CREATE INDEX interstellar_carrier_reservations_player_history_idx
  ON public.interstellar_carrier_reservations (player_id, reserved_at DESC);

CREATE INDEX interstellar_carrier_reservations_expiry_idx
  ON public.interstellar_carrier_reservations (reservation_expires_at, id)
  WHERE status = 'reserved';

ALTER TABLE public.interstellar_carrier_reservations ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.interstellar_carrier_reservations
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.interstellar_carrier_reservations TO authenticated;

CREATE POLICY "Players can read their own interstellar reservations"
  ON public.interstellar_carrier_reservations
  FOR SELECT
  TO authenticated
  USING ((SELECT auth.uid()) = player_id);

-- The percentage is server-owned and configurable. The initial provisional
-- policy returns 80% of the ticket on cancellation before the reservation
-- cutoff; the remaining 20% is retained as a cancellation fee.
CREATE TABLE private.interstellar_carrier_reservation_policy (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  cancellation_refund_percent smallint NOT NULL
    CHECK (cancellation_refund_percent BETWEEN 1 AND 99),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE private.interstellar_carrier_reservation_policy ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.interstellar_carrier_reservation_policy
  FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO private.interstellar_carrier_reservation_policy
  (singleton, cancellation_refund_percent)
VALUES (true, 80);

COMMENT ON TABLE private.interstellar_carrier_reservation_policy IS
  'Server-only interstellar carrier reservation policy. The initial 80% cancellation refund is provisional and can be adjusted without changing reservation records.';

CREATE OR REPLACE FUNCTION public.reserve_interstellar_carrier(
  p_carrier_id uuid
)
RETURNS public.interstellar_carrier_reservations
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  ship_row public.ships%ROWTYPE;
  carrier_row public.interstellar_carriers%ROWTYPE;
  reservation_row public.interstellar_carrier_reservations%ROWTYPE;
  departure_x_value smallint;
  departure_y_value smallint;
  departure_z_value smallint;
  arrival_x_value smallint;
  arrival_y_value smallint;
  arrival_z_value smallint;
  fare_value bigint;
  reserved_seats integer;
  reservation_cutoff timestamptz;
  now_value timestamptz;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  -- Lock the player's ship first. This serializes concurrent reservation
  -- attempts by the same player, including attempts on different carriers.
  SELECT s.*
  INTO ship_row
  FROM public.ships AS s
  WHERE s.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  -- A previous reservation may have passed its cutoff before the expiry
  -- worker's next five-second tick. Release that player's unique active slot.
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
      AND r.status IN ('reserved', 'boarded')
  ) THEN
    RAISE EXCEPTION 'ACTIVE_INTERSTELLAR_RESERVATION_EXISTS'
      USING ERRCODE = '55000';
  END IF;

  IF ship_row.space_x IS NOT NULL
     OR ship_row.space_y IS NOT NULL
     OR ship_row.local_zone_trip_id IS NOT NULL
     OR EXISTS (
       SELECT 1
       FROM public.ship_planetary_travels AS t
       WHERE t.ship_id = ship_row.id
         AND t.completed_at IS NULL
     )
     OR EXISTS (
       SELECT 1
       FROM public.ship_interplanetary_travels AS t
       WHERE t.ship_id = ship_row.id
         AND t.completed_at IS NULL
     ) THEN
    RAISE EXCEPTION 'SHIP_MUST_BE_DOCKED_AT_A_PLANET'
      USING ERRCODE = '55000';
  END IF;

  -- Lock the carrier after the ship. All reservation requests for the same
  -- carrier therefore serialize before checking capacity and charging credits.
  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = p_carrier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  now_value := clock_timestamp();

  IF carrier_row.phase <> 'loading' THEN
    RAISE EXCEPTION 'RESERVATIONS_ONLY_DURING_LOADING'
      USING ERRCODE = '55000';
  END IF;

  reservation_cutoff := carrier_row.phase_started_at + interval '105 minutes';
  IF now_value >= reservation_cutoff THEN
    RAISE EXCEPTION 'RESERVATION_WINDOW_CLOSED'
      USING ERRCODE = '55000';
  END IF;

  IF carrier_row.current_port_side = 'a' THEN
    departure_x_value := carrier_row.a_x;
    departure_y_value := carrier_row.a_y;
    departure_z_value := carrier_row.a_z;
    arrival_x_value := carrier_row.b_x;
    arrival_y_value := carrier_row.b_y;
    arrival_z_value := carrier_row.b_z;
    fare_value := carrier_row.fare_from_a_credits;
  ELSE
    departure_x_value := carrier_row.b_x;
    departure_y_value := carrier_row.b_y;
    departure_z_value := carrier_row.b_z;
    arrival_x_value := carrier_row.a_x;
    arrival_y_value := carrier_row.a_y;
    arrival_z_value := carrier_row.a_z;
    fare_value := carrier_row.fare_from_b_credits;
  END IF;

  IF ship_row.x <> departure_x_value
     OR ship_row.y <> departure_y_value
     OR ship_row.z <> departure_z_value THEN
    RAISE EXCEPTION 'SHIP_NOT_IN_CARRIER_DEPARTURE_SYSTEM'
      USING ERRCODE = '55000';
  END IF;

  IF fare_value IS NULL THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_FARE_NOT_CONFIGURED'
      USING ERRCODE = '55000';
  END IF;

  SELECT count(*)::integer
  INTO reserved_seats
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.carrier_id = carrier_row.id
    AND r.cycle_started_at = carrier_row.phase_started_at
    AND r.departure_port_side = carrier_row.current_port_side
    AND r.status = 'reserved'
    AND r.reservation_expires_at > now_value;

  IF carrier_row.passenger_count + reserved_seats >= carrier_row.seat_capacity THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NO_RESERVED_SEATS_AVAILABLE'
      USING ERRCODE = '55000';
  END IF;

  IF ship_row.credits < fare_value THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS'
      USING ERRCODE = '22003';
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
    carrier_row.current_port_side,
    departure_x_value,
    departure_y_value,
    departure_z_value,
    arrival_x_value,
    arrival_y_value,
    arrival_z_value,
    carrier_row.phase_started_at,
    now_value,
    reservation_cutoff,
    fare_value,
    'reserved'
  )
  RETURNING * INTO reservation_row;

  RETURN reservation_row;
END;
$function$;

COMMENT ON FUNCTION public.reserve_interstellar_carrier(uuid) IS
  'Atomically reserves one seat for the authenticated player, validates that their ship is docked in the carrier origin system, and deducts the directional fare. Reservations are accepted only during loading and expire at the 105-minute cutoff.';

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
SET search_path = ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  initial_reservation public.interstellar_carrier_reservations%ROWTYPE;
  reservation_row public.interstellar_carrier_reservations%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  carrier_row public.interstellar_carriers%ROWTYPE;
  refund_percent_value smallint;
  refund_value bigint;
  now_value timestamptz;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  -- Read ownership and lock targets, then acquire locks in the same order as
  -- the booking function: ship, carrier, reservation.
  SELECT r.*
  INTO initial_reservation
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = p_reservation_id
    AND r.player_id = player_id_value;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  SELECT s.*
  INTO ship_row
  FROM public.ships AS s
  WHERE s.id = initial_reservation.ship_id
    AND s.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = initial_reservation.carrier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT r.*
  INTO reservation_row
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = p_reservation_id
    AND r.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  IF reservation_row.status IN ('cancelled', 'expired', 'completed') THEN
    RETURN reservation_row;
  ELSIF reservation_row.status = 'boarded' THEN
    RAISE EXCEPTION 'BOARDING_ALREADY_COMPLETED'
      USING ERRCODE = '55000';
  END IF;

  now_value := clock_timestamp();

  IF now_value >= reservation_row.reservation_expires_at
     OR carrier_row.phase <> 'loading'
     OR carrier_row.phase_started_at <> reservation_row.cycle_started_at
     OR carrier_row.current_port_side <> reservation_row.departure_port_side THEN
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
    RAISE EXCEPTION 'CANCELLATION_REFUND_POLICY_NOT_CONFIGURED'
      USING ERRCODE = '55000';
  END IF;

  refund_value := floor(
    reservation_row.ticket_fare_credits::numeric
    * refund_percent_value::numeric
    / 100
  )::bigint;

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

  RETURN reservation_row;
END;
$function$;

COMMENT ON FUNCTION public.cancel_interstellar_carrier_reservation(uuid) IS
  'Cancels the authenticated player''s unboarded reservation before its 105-minute cutoff and applies the configured partial refund. Reservations past cutoff expire without refund.';

REVOKE ALL ON FUNCTION public.cancel_interstellar_carrier_reservation(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cancel_interstellar_carrier_reservation(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION private.process_interstellar_carrier_reservation_expirations(
  p_as_of timestamptz DEFAULT NULL
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  tick_time timestamptz := COALESCE(p_as_of, clock_timestamp());
  expired_count integer := 0;
BEGIN
  WITH due_reservations AS (
    SELECT r.id
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.status = 'reserved'
      AND r.reservation_expires_at <= tick_time
    ORDER BY r.reservation_expires_at, r.id
    FOR UPDATE OF r SKIP LOCKED
    LIMIT 1000
  )
  UPDATE public.interstellar_carrier_reservations AS r
  SET status = 'expired',
      expired_at = r.reservation_expires_at
  FROM due_reservations AS d
  WHERE r.id = d.id;

  GET DIAGNOSTICS expired_count = ROW_COUNT;
  RETURN expired_count;
END;
$function$;

COMMENT ON FUNCTION private.process_interstellar_carrier_reservation_expirations(timestamptz) IS
  'Expires reserved interstellar carrier seats at the exact 105-minute cutoff. The worker runs independently of connected clients.';

REVOKE ALL ON FUNCTION private.process_interstellar_carrier_reservation_expirations(timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;

SELECT cron.schedule(
  'spacetica-expire-interstellar-carrier-reservations',
  '5 seconds',
  $$SELECT private.process_interstellar_carrier_reservation_expirations();$$
);
