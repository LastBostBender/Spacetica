-- Module 5: carry boarded ships through the six-hour journey and commit
-- their destination locations automatically when the carrier arrives.

ALTER TABLE public.interstellar_carrier_reservations
  DROP CONSTRAINT interstellar_carrier_reservations_status_check,
  ADD CONSTRAINT interstellar_carrier_reservations_status_check
    CHECK (status IN (
      'reserved', 'cancelled', 'expired', 'boarded',
      'in_transit', 'disembarked', 'completed'
    )),
  ADD COLUMN departed_at timestamptz;

ALTER TABLE public.interstellar_carrier_reservations
  ADD CONSTRAINT interstellar_carrier_reservations_departure_status_check
  CHECK (
    (status IN ('in_transit', 'completed') AND departed_at IS NOT NULL)
    OR
    (status NOT IN ('in_transit', 'completed') AND departed_at IS NULL)
  );

COMMENT ON COLUMN public.interstellar_carrier_reservations.departed_at IS
  'Exact server-authoritative departure time of the carrier cycle that transported this passenger. NULL until the carrier actually departs.';

DROP INDEX public.interstellar_carrier_reservations_one_active_per_player;
CREATE UNIQUE INDEX interstellar_carrier_reservations_one_active_per_player
  ON public.interstellar_carrier_reservations (player_id)
  WHERE status IN ('reserved', 'boarded', 'in_transit');

DROP INDEX public.interstellar_carrier_reservations_one_active_per_ship;
CREATE UNIQUE INDEX interstellar_carrier_reservations_one_active_per_ship
  ON public.interstellar_carrier_reservations (ship_id)
  WHERE status IN ('reserved', 'boarded', 'in_transit');

CREATE OR REPLACE FUNCTION private.process_interstellar_carrier_cycles(
  p_as_of timestamptz DEFAULT NULL
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  tick_time timestamptz := COALESCE(p_as_of, clock_timestamp());
  due_carrier record;
  passenger_record record;
  ship_row public.ships%ROWTYPE;
  working_phase text;
  working_port_side text;
  working_phase_started_at timestamptz;
  working_passenger_count smallint;
  working_seat_capacity smallint;
  phase_deadline timestamptz;
  next_phase_started_at timestamptz;
  departure_cycle_started_at timestamptz;
  destination_x smallint;
  destination_y smallint;
  destination_z smallint;
  destination_jump_port smallint;
  origin_jump_port smallint;
  transitioned_passengers integer;
  arrived_passengers integer;
  expected_passengers integer;
  transitions_count integer := 0;
BEGIN
  FOR due_carrier IN
    SELECT
      c.id,
      c.a_x, c.a_y, c.a_z,
      c.b_x, c.b_y, c.b_z,
      c.phase,
      c.current_port_side,
      c.phase_started_at,
      c.passenger_count,
      c.seat_capacity
    FROM public.interstellar_carriers AS c
    WHERE
      (
        c.phase = 'loading'
        AND (
          c.passenger_count >= c.seat_capacity
          OR c.phase_started_at <= tick_time - interval '105 minutes'
        )
      )
      OR (
        c.phase = 'last_call'
        AND (
          c.passenger_count >= c.seat_capacity
          OR c.phase_started_at <= tick_time - interval '15 minutes'
        )
      )
      OR (
        c.phase = 'in_transit'
        AND c.phase_started_at <= tick_time - interval '6 hours'
      )
    ORDER BY c.phase_started_at, c.id
    FOR UPDATE OF c SKIP LOCKED
  LOOP
    working_phase := due_carrier.phase;
    working_port_side := due_carrier.current_port_side;
    working_phase_started_at := due_carrier.phase_started_at;
    working_passenger_count := due_carrier.passenger_count;
    working_seat_capacity := due_carrier.seat_capacity;

    LOOP
      IF working_phase = 'loading' THEN
        phase_deadline := working_phase_started_at + interval '105 minutes';

        IF working_passenger_count >= working_seat_capacity THEN
          next_phase_started_at := tick_time;
          departure_cycle_started_at := working_phase_started_at;

          UPDATE public.interstellar_carrier_reservations AS r
          SET status = 'in_transit',
              departed_at = next_phase_started_at
          WHERE r.carrier_id = due_carrier.id
            AND r.cycle_started_at = departure_cycle_started_at
            AND r.departure_port_side = working_port_side
            AND r.status = 'boarded';

          GET DIAGNOSTICS transitioned_passengers = ROW_COUNT;
          IF transitioned_passengers <> working_passenger_count THEN
            RAISE EXCEPTION
              'INTERSTELLAR_DEPARTURE_PASSENGER_MISMATCH: carrier %, count %, reservations %',
              due_carrier.id, working_passenger_count, transitioned_passengers
              USING ERRCODE = '23514';
          END IF;

          UPDATE public.interstellar_carriers AS c
          SET phase = 'in_transit',
              phase_started_at = next_phase_started_at
          WHERE c.id = due_carrier.id;

          working_phase := 'in_transit';
          working_phase_started_at := next_phase_started_at;
          transitions_count := transitions_count + 1;
          CONTINUE;

        ELSIF tick_time >= phase_deadline THEN
          UPDATE public.interstellar_carriers AS c
          SET phase = 'last_call',
              phase_started_at = phase_deadline
          WHERE c.id = due_carrier.id;

          working_phase := 'last_call';
          working_phase_started_at := phase_deadline;
          transitions_count := transitions_count + 1;
          CONTINUE;
        END IF;

        EXIT;

      ELSIF working_phase = 'last_call' THEN
        phase_deadline := working_phase_started_at + interval '15 minutes';

        IF working_passenger_count >= working_seat_capacity
           OR tick_time >= phase_deadline THEN
          next_phase_started_at := CASE
            WHEN tick_time >= phase_deadline THEN phase_deadline
            ELSE tick_time
          END;
          departure_cycle_started_at :=
            working_phase_started_at - interval '105 minutes';

          UPDATE public.interstellar_carrier_reservations AS r
          SET status = 'in_transit',
              departed_at = next_phase_started_at
          WHERE r.carrier_id = due_carrier.id
            AND r.cycle_started_at = departure_cycle_started_at
            AND r.departure_port_side = working_port_side
            AND r.status = 'boarded';

          GET DIAGNOSTICS transitioned_passengers = ROW_COUNT;
          IF transitioned_passengers <> working_passenger_count THEN
            RAISE EXCEPTION
              'INTERSTELLAR_DEPARTURE_PASSENGER_MISMATCH: carrier %, count %, reservations %',
              due_carrier.id, working_passenger_count, transitioned_passengers
              USING ERRCODE = '23514';
          END IF;

          UPDATE public.interstellar_carriers AS c
          SET phase = 'in_transit',
              phase_started_at = next_phase_started_at
          WHERE c.id = due_carrier.id;

          working_phase := 'in_transit';
          working_phase_started_at := next_phase_started_at;
          transitions_count := transitions_count + 1;
          CONTINUE;
        END IF;

        EXIT;

      ELSIF working_phase = 'in_transit' THEN
        phase_deadline := working_phase_started_at + interval '6 hours';

        IF tick_time >= phase_deadline THEN
          IF working_port_side = 'a' THEN
            destination_x := due_carrier.b_x;
            destination_y := due_carrier.b_y;
            destination_z := due_carrier.b_z;
          ELSE
            destination_x := due_carrier.a_x;
            destination_y := due_carrier.a_y;
            destination_z := due_carrier.a_z;
          END IF;

          SELECT s.jump_port_planet
          INTO destination_jump_port
          FROM public.systems AS s
          WHERE s.x = destination_x
            AND s.y = destination_y
            AND s.z = destination_z;

          IF NOT FOUND THEN
            RAISE EXCEPTION 'INTERSTELLAR_DESTINATION_SYSTEM_NOT_FOUND'
              USING ERRCODE = '23503';
          END IF;

          SELECT count(*)::integer
          INTO expected_passengers
          FROM public.interstellar_carrier_reservations AS r
          WHERE r.carrier_id = due_carrier.id
            AND r.departed_at = working_phase_started_at
            AND r.departure_port_side = working_port_side
            AND r.status = 'in_transit';

          IF expected_passengers <> working_passenger_count THEN
            RAISE EXCEPTION
              'INTERSTELLAR_ARRIVAL_PASSENGER_MISMATCH: carrier %, count %, reservations %',
              due_carrier.id, working_passenger_count, expected_passengers
              USING ERRCODE = '23514';
          END IF;

          arrived_passengers := 0;

          FOR passenger_record IN
            SELECT r.*
            FROM public.interstellar_carrier_reservations AS r
            WHERE r.carrier_id = due_carrier.id
              AND r.departed_at = working_phase_started_at
              AND r.departure_port_side = working_port_side
              AND r.status = 'in_transit'
            ORDER BY r.ship_id, r.id
            FOR UPDATE OF r
          LOOP
            IF passenger_record.arrival_x <> destination_x
               OR passenger_record.arrival_y <> destination_y
               OR passenger_record.arrival_z <> destination_z THEN
              RAISE EXCEPTION 'INTERSTELLAR_PASSENGER_DESTINATION_MISMATCH'
                USING ERRCODE = '23514';
            END IF;

            SELECT s.*
            INTO ship_row
            FROM public.ships AS s
            WHERE s.id = passenger_record.ship_id
            FOR UPDATE;

            IF NOT FOUND THEN
              RAISE EXCEPTION 'INTERSTELLAR_PASSENGER_SHIP_NOT_FOUND'
                USING ERRCODE = '23503';
            END IF;

            SELECT s.jump_port_planet
            INTO origin_jump_port
            FROM public.systems AS s
            WHERE s.x = passenger_record.departure_x
              AND s.y = passenger_record.departure_y
              AND s.z = passenger_record.departure_z;

            IF NOT FOUND
               OR ship_row.x <> passenger_record.departure_x
               OR ship_row.y <> passenger_record.departure_y
               OR ship_row.z <> passenger_record.departure_z
               OR ship_row.planet_number <> origin_jump_port THEN
              RAISE EXCEPTION 'INTERSTELLAR_PASSENGER_SHIP_LEFT_DEPARTURE_PORT'
                USING ERRCODE = '23514';
            END IF;

            IF EXISTS (
              SELECT 1
              FROM public.ship_planetary_travels AS t
              WHERE t.ship_id = ship_row.id
                AND t.completed_at IS NULL
            ) OR EXISTS (
              SELECT 1
              FROM public.ship_interplanetary_travels AS t
              WHERE t.ship_id = ship_row.id
                AND t.completed_at IS NULL
            ) THEN
              RAISE EXCEPTION 'INTERSTELLAR_PASSENGER_HAS_CONFLICTING_LOCAL_TRAVEL'
                USING ERRCODE = '23514';
            END IF;

            UPDATE public.ships AS s
            SET x = destination_x,
                y = destination_y,
                z = destination_z,
                planet_number = destination_jump_port,
                space_x = NULL,
                space_y = NULL,
                local_zone_side = NULL,
                local_zone_coordinate = NULL,
                local_zone_trip_id = NULL
            WHERE s.id = ship_row.id;

            UPDATE public.interstellar_carrier_reservations AS r
            SET status = 'completed',
                completed_at = phase_deadline
            WHERE r.id = passenger_record.id
              AND r.status = 'in_transit'
              AND r.departed_at = working_phase_started_at;

            IF NOT FOUND THEN
              RAISE EXCEPTION 'INTERSTELLAR_PASSENGER_ARRIVAL_RACE'
                USING ERRCODE = '40001';
            END IF;

            arrived_passengers := arrived_passengers + 1;
          END LOOP;

          IF arrived_passengers <> working_passenger_count THEN
            RAISE EXCEPTION
              'INTERSTELLAR_ARRIVAL_COMMIT_MISMATCH: carrier %, expected %, arrived %',
              due_carrier.id, working_passenger_count, arrived_passengers
              USING ERRCODE = '23514';
          END IF;

          working_port_side := CASE
            WHEN working_port_side = 'a' THEN 'b'
            ELSE 'a'
          END;

          UPDATE public.interstellar_carriers AS c
          SET phase = 'loading',
              current_port_side = working_port_side,
              phase_started_at = phase_deadline,
              passenger_count = 0
          WHERE c.id = due_carrier.id;

          working_phase := 'loading';
          working_phase_started_at := phase_deadline;
          working_passenger_count := 0;
          transitions_count := transitions_count + 1;
          CONTINUE;
        END IF;

        EXIT;

      ELSE
        RAISE EXCEPTION 'INVALID_INTERSTELLAR_CARRIER_PHASE: %', working_phase
          USING ERRCODE = '22000';
      END IF;
    END LOOP;
  END LOOP;

  RETURN transitions_count;
END;
$function$;

COMMENT ON FUNCTION private.process_interstellar_carrier_cycles(timestamptz) IS
  'Advances server-owned carrier cycles. At departure, boarded reservations become in_transit. After exactly six hours, passenger ships are moved atomically to the opposite system jump port and reservations become completed. Supports catch-up without schedule drift.';

REVOKE ALL ON FUNCTION private.process_interstellar_carrier_cycles(timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;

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

  SELECT r.*
  INTO initial_reservation
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = p_reservation_id
    AND r.player_id = player_id_value;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = initial_reservation.carrier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND'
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

  IF reservation_row.status IN ('cancelled', 'expired', 'disembarked', 'completed') THEN
    RETURN reservation_row;
  ELSIF reservation_row.status IN ('boarded', 'in_transit') THEN
    RAISE EXCEPTION 'CARRIER_TICKET_ALREADY_USED'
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

REVOKE ALL ON FUNCTION public.cancel_interstellar_carrier_reservation(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cancel_interstellar_carrier_reservation(uuid)
  TO authenticated;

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
  jump_port_planet_value smallint;
  scheduled_departure timestamptz;
  disembark_cutoff timestamptz;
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
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = initial_reservation.carrier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND'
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

  IF reservation_row.status <> 'boarded' THEN
    RAISE EXCEPTION 'PLAYER_IS_NOT_ONBOARD'
      USING ERRCODE = '55000';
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
    RAISE EXCEPTION 'CARRIER_HAS_DEPARTED'
      USING ERRCODE = '55000';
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

  SELECT s.jump_port_planet
  INTO jump_port_planet_value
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

  UPDATE public.interstellar_carriers AS c
  SET passenger_count = c.passenger_count - 1
  WHERE c.id = carrier_row.id
    AND c.passenger_count > 0;

  UPDATE public.interstellar_carrier_reservations AS r
  SET status = 'disembarked',
      disembarked_at = now_value,
      refunded_credits = 0
  WHERE r.id = reservation_row.id
    AND r.status = 'boarded'
  RETURNING r.* INTO reservation_row;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_DISEMBARK_RACE'
      USING ERRCODE = '40001';
  END IF;

  RETURN reservation_row;
END;
$function$;

REVOKE ALL ON FUNCTION public.disembark_interstellar_carrier(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.disembark_interstellar_carrier(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.start_planetary_travel(
  p_destination_planet smallint
)
RETURNS public.ship_planetary_travels
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  ship_id_value uuid;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  SELECT s.id INTO ship_id_value
  FROM public.ships AS s
  WHERE s.player_id = player_id_value;

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_id_value
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_planetary_travel(p_destination_planet);
END;
$function$;

CREATE OR REPLACE FUNCTION public.stop_planetary_travel()
RETURNS public.ship_planetary_travels
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  ship_id_value uuid;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  SELECT s.id INTO ship_id_value
  FROM public.ships AS s
  WHERE s.player_id = player_id_value;

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_id_value
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  RETURN private.stop_planetary_travel();
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_interplanetary_travel(
  p_coordinate text
)
RETURNS public.ship_interplanetary_travels
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  ship_id_value uuid;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  SELECT s.id INTO ship_id_value
  FROM public.ships AS s
  WHERE s.player_id = player_id_value;

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_id_value
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_interplanetary_travel(p_coordinate);
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_interplanetary_return()
RETURNS public.ship_interplanetary_travels
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  ship_id_value uuid;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  SELECT s.id INTO ship_id_value
  FROM public.ships AS s
  WHERE s.player_id = player_id_value;

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_id_value
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_interplanetary_return();
END;
$function$;
