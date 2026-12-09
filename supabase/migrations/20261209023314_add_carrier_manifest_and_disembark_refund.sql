
CREATE OR REPLACE FUNCTION public.disembark_interstellar_carrier(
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
  jump_port_planet_value smallint;
  scheduled_departure timestamptz;
  disembark_cutoff timestamptz;
  now_value timestamptz;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT r.* INTO initial_reservation
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = p_reservation_id
    AND r.player_id = player_id_value;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT c.* INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = initial_reservation.carrier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT s.* INTO ship_row
  FROM public.ships AS s
  WHERE s.id = initial_reservation.ship_id
    AND s.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT r.* INTO reservation_row
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = p_reservation_id
    AND r.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF reservation_row.status <> 'boarded' THEN
    RAISE EXCEPTION 'PLAYER_IS_NOT_ONBOARD' USING ERRCODE = '55000';
  END IF;

  now_value := clock_timestamp();
  scheduled_departure := reservation_row.cycle_started_at + interval '120 minutes';
  disembark_cutoff := scheduled_departure - interval '5 minutes';

  IF carrier_row.phase NOT IN ('loading', 'last_call')
     OR carrier_row.current_port_side <> reservation_row.departure_port_side
     OR (
       carrier_row.phase = 'loading'
       AND carrier_row.phase_started_at <> reservation_row.cycle_started_at
     )
     OR (
       carrier_row.phase = 'last_call'
       AND carrier_row.phase_started_at <> reservation_row.cycle_started_at + interval '105 minutes'
     ) THEN
    RAISE EXCEPTION 'CARRIER_HAS_DEPARTED' USING ERRCODE = '55000';
  END IF;

  IF now_value >= disembark_cutoff THEN
    RAISE EXCEPTION 'DISEMBARK_LOCKED_WITHIN_FINAL_FIVE_MINUTES'
      USING ERRCODE = '55000';
  END IF;

  IF carrier_row.passenger_count >= carrier_row.seat_capacity THEN
    RAISE EXCEPTION 'CARRIER_ALREADY_FULL_AND_DEPARTING'
      USING ERRCODE = '55000';
  END IF;

  IF ship_row.x <> reservation_row.departure_x
     OR ship_row.y <> reservation_row.departure_y
     OR ship_row.z <> reservation_row.departure_z
     OR ship_row.space_x IS NOT NULL
     OR ship_row.space_y IS NOT NULL
     OR ship_row.local_zone_trip_id IS NOT NULL THEN
    RAISE EXCEPTION 'PASSENGER_SHIP_NOT_AT_DEPARTURE_PORT'
      USING ERRCODE = '55000';
  END IF;

  SELECT s.jump_port_planet INTO jump_port_planet_value
  FROM public.systems AS s
  WHERE s.x = ship_row.x
    AND s.y = ship_row.y
    AND s.z = ship_row.z;

  IF NOT FOUND OR ship_row.planet_number <> jump_port_planet_value THEN
    RAISE EXCEPTION 'PASSENGER_SHIP_NOT_AT_DEPARTURE_PORT'
      USING ERRCODE = '55000';
  END IF;

  IF carrier_row.passenger_count <= 0 THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_PASSENGER_COUNT_INVARIANT_VIOLATION'
      USING ERRCODE = '23514';
  END IF;

  SELECT p.cancellation_refund_percent INTO refund_percent_value
  FROM private.interstellar_carrier_reservation_policy AS p
  WHERE p.singleton = true;

  IF refund_percent_value IS NULL
     OR refund_percent_value < 0
     OR refund_percent_value > 100 THEN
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

  UPDATE public.interstellar_carriers AS c
  SET passenger_count = c.passenger_count - 1
  WHERE c.id = carrier_row.id
    AND c.passenger_count > 0;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_PASSENGER_COUNT_INVARIANT_VIOLATION'
      USING ERRCODE = '23514';
  END IF;

  UPDATE public.interstellar_carrier_reservations AS r
  SET status = 'disembarked',
      disembarked_at = now_value,
      refunded_credits = refund_value
  WHERE r.id = reservation_row.id
    AND r.status = 'boarded'
  RETURNING r.* INTO reservation_row;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_DISEMBARK_RACE'
      USING ERRCODE = '40001';
  END IF;

  PERFORM private.promote_interstellar_carrier_walkup_queue(carrier_row.id, now_value);
  RETURN reservation_row;
END;
$function$;

COMMENT ON FUNCTION public.disembark_interstellar_carrier(uuid) IS
  'Allows an onboard player to leave the carrier before the final five-minute departure lock and refunds the configured cancellation percentage (80% by default).';

REVOKE ALL ON FUNCTION public.disembark_interstellar_carrier(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.disembark_interstellar_carrier(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.get_interstellar_carrier_manifest()
RETURNS TABLE (
  seat_number smallint,
  ship_name text,
  ship_class text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  WITH player_trip AS (
    SELECT
      r.carrier_id,
      r.cycle_started_at,
      r.departure_port_side
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.player_id = (SELECT auth.uid())
      AND r.ship_id IN (
        SELECT s.id
        FROM public.ships AS s
        WHERE s.player_id = (SELECT auth.uid())
      )
      AND r.status IN ('boarded', 'in_transit')
    ORDER BY r.boarded_at DESC NULLS LAST, r.reserved_at DESC, r.id
    LIMIT 1
  ),
  passenger_rows AS (
    SELECT
      row_number() OVER (
        ORDER BY r.boarded_at NULLS LAST, r.reserved_at, r.id
      )::smallint AS seat_number,
      s.name AS ship_name,
      s.class AS ship_class
    FROM player_trip AS trip
    JOIN public.interstellar_carrier_reservations AS r
      ON r.carrier_id = trip.carrier_id
      AND r.cycle_started_at = trip.cycle_started_at
      AND r.departure_port_side = trip.departure_port_side
      AND r.status IN ('boarded', 'in_transit')
    JOIN public.ships AS s
      ON s.id = r.ship_id
  )
  SELECT
    seats.seat_number::smallint,
    passengers.ship_name,
    passengers.ship_class
  FROM generate_series(1, 50) AS seats(seat_number)
  LEFT JOIN passenger_rows AS passengers
    ON passengers.seat_number = seats.seat_number
  ORDER BY seats.seat_number;
$function$;

COMMENT ON FUNCTION public.get_interstellar_carrier_manifest() IS
  'Returns the 50-seat manifest only to a player whose own ship is boarded on the same carrier cycle; exposes passenger ship names and classes only.';

REVOKE ALL ON FUNCTION public.get_interstellar_carrier_manifest()
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_interstellar_carrier_manifest()
  TO authenticated;
