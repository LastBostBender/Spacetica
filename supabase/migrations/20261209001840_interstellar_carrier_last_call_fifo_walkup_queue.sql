ALTER TABLE public.interstellar_carrier_reservations
  ADD COLUMN boarding_source text NOT NULL DEFAULT 'reservation';

ALTER TABLE public.interstellar_carrier_reservations
  ADD CONSTRAINT interstellar_carrier_reservations_boarding_source_check
  CHECK (boarding_source IN ('reservation', 'walkup'));

CREATE TABLE public.interstellar_carrier_walkup_queue (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  queue_number bigint GENERATED ALWAYS AS IDENTITY UNIQUE,
  carrier_id uuid NOT NULL REFERENCES public.interstellar_carriers(id) ON DELETE RESTRICT,
  player_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE RESTRICT,
  departure_port_side text NOT NULL CHECK (departure_port_side IN ('a', 'b')),
  cycle_started_at timestamptz NOT NULL,
  queued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  status text NOT NULL DEFAULT 'waiting'
    CHECK (status IN ('waiting', 'boarded', 'cancelled', 'missed', 'rejected')),
  reservation_id uuid UNIQUE REFERENCES public.interstellar_carrier_reservations(id) ON DELETE RESTRICT,
  boarded_at timestamptz,
  closed_at timestamptz,
  failure_code text,
  CONSTRAINT interstellar_carrier_walkup_queue_state_check CHECK (
    (status = 'waiting'
      AND reservation_id IS NULL
      AND boarded_at IS NULL
      AND closed_at IS NULL
      AND failure_code IS NULL)
    OR
    (status = 'boarded'
      AND reservation_id IS NOT NULL
      AND boarded_at IS NOT NULL
      AND closed_at IS NOT NULL
      AND failure_code IS NULL)
    OR
    (status IN ('cancelled', 'missed', 'rejected')
      AND reservation_id IS NULL
      AND boarded_at IS NULL
      AND closed_at IS NOT NULL)
  )
);

CREATE INDEX interstellar_carrier_walkup_queue_fifo_idx
  ON public.interstellar_carrier_walkup_queue
    (carrier_id, cycle_started_at, departure_port_side, queue_number)
  WHERE status = 'waiting';

CREATE UNIQUE INDEX interstellar_carrier_walkup_queue_one_waiting_ship_idx
  ON public.interstellar_carrier_walkup_queue (ship_id)
  WHERE status = 'waiting';

CREATE UNIQUE INDEX interstellar_carrier_walkup_queue_one_waiting_player_idx
  ON public.interstellar_carrier_walkup_queue (player_id)
  WHERE status = 'waiting';

ALTER TABLE public.interstellar_carrier_walkup_queue ENABLE ROW LEVEL SECURITY;

CREATE POLICY interstellar_carrier_walkup_queue_select_own
  ON public.interstellar_carrier_walkup_queue
  FOR SELECT TO authenticated
  USING (player_id = (SELECT auth.uid()));

REVOKE ALL ON TABLE public.interstellar_carrier_walkup_queue FROM anon, authenticated;
GRANT SELECT ON TABLE public.interstellar_carrier_walkup_queue TO authenticated;

CREATE OR REPLACE FUNCTION private.close_interstellar_carrier_walkup_queue_on_departure()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  cycle_started_at_value timestamptz;
BEGIN
  IF OLD.phase IN ('loading', 'last_call')
     AND NEW.phase = 'in_transit' THEN
    cycle_started_at_value := CASE
      WHEN OLD.phase = 'loading' THEN OLD.phase_started_at
      ELSE OLD.phase_started_at - interval '105 minutes'
    END;

    UPDATE public.interstellar_carrier_walkup_queue AS q
    SET status = 'missed',
        closed_at = NEW.phase_started_at,
        failure_code = 'CARRIER_DEPARTED'
    WHERE q.carrier_id = NEW.id
      AND q.cycle_started_at = cycle_started_at_value
      AND q.departure_port_side = OLD.current_port_side
      AND q.status = 'waiting';
  END IF;

  RETURN NEW;
END;
$function$

REVOKE ALL ON FUNCTION private.close_interstellar_carrier_walkup_queue_on_departure()
  FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER interstellar_carrier_close_walkup_queue_on_departure
  AFTER UPDATE OF phase ON public.interstellar_carriers
  FOR EACH ROW
  WHEN (OLD.phase IS DISTINCT FROM NEW.phase AND NEW.phase = 'in_transit')
  EXECUTE FUNCTION private.close_interstellar_carrier_walkup_queue_on_departure();

CREATE OR REPLACE FUNCTION private.depart_interstellar_carrier_if_full(p_carrier_id uuid, p_as_of timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  carrier_row public.interstellar_carriers%ROWTYPE;
  cycle_started_at_value timestamptz;
  transitioned_passengers integer;
  departure_time timestamptz := COALESCE(p_as_of, clock_timestamp());
BEGIN
  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = p_carrier_id
  FOR UPDATE;

  IF NOT FOUND
     OR carrier_row.phase NOT IN ('loading', 'last_call')
     OR carrier_row.passenger_count < carrier_row.seat_capacity THEN
    RETURN false;
  END IF;

  cycle_started_at_value := CASE
    WHEN carrier_row.phase = 'loading' THEN carrier_row.phase_started_at
    ELSE carrier_row.phase_started_at - interval '105 minutes'
  END;

  UPDATE public.interstellar_carrier_reservations AS r
  SET status = 'in_transit',
      departed_at = departure_time
  WHERE r.carrier_id = carrier_row.id
    AND r.cycle_started_at = cycle_started_at_value
    AND r.departure_port_side = carrier_row.current_port_side
    AND r.status = 'boarded';

  GET DIAGNOSTICS transitioned_passengers = ROW_COUNT;

  IF transitioned_passengers <> carrier_row.passenger_count THEN
    RAISE EXCEPTION
      'INTERSTELLAR_DEPARTURE_PASSENGER_MISMATCH: carrier %, count %, reservations %',
      carrier_row.id, carrier_row.passenger_count, transitioned_passengers
      USING ERRCODE = '23514';
  END IF;

  UPDATE public.interstellar_carriers AS c
  SET phase = 'in_transit',
      phase_started_at = departure_time
  WHERE c.id = carrier_row.id
    AND c.phase IN ('loading', 'last_call')
    AND c.passenger_count = c.seat_capacity;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_FULL_DEPARTURE_RACE'
      USING ERRCODE = '40001';
  END IF;

  RETURN true;
END;
$function$

CREATE OR REPLACE FUNCTION private.try_board_interstellar_carrier_ship(p_ship_id uuid, p_as_of timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  tick_time timestamptz := COALESCE(p_as_of, clock_timestamp());
  ship_row public.ships%ROWTYPE;
  reservation_row public.interstellar_carrier_reservations%ROWTYPE;
  carrier_row public.interstellar_carriers%ROWTYPE;
  jump_port_planet_value smallint;
  active_reserved_seats integer;
BEGIN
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

  SELECT r.*
  INTO reservation_row
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.ship_id = ship_row.id
    AND r.status = 'reserved'
    AND r.reservation_expires_at > tick_time
  ORDER BY r.reserved_at, r.id
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = reservation_row.carrier_id
  FOR UPDATE;

  IF NOT FOUND
     OR carrier_row.phase <> 'loading'
     OR carrier_row.phase_started_at <> reservation_row.cycle_started_at
     OR carrier_row.current_port_side <> reservation_row.departure_port_side
     OR tick_time >= reservation_row.reservation_expires_at THEN
    RETURN NULL;
  END IF;

  IF ship_row.x <> reservation_row.departure_x
     OR ship_row.y <> reservation_row.departure_y
     OR ship_row.z <> reservation_row.departure_z THEN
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

  SELECT count(*)::integer
  INTO active_reserved_seats
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.carrier_id = carrier_row.id
    AND r.cycle_started_at = reservation_row.cycle_started_at
    AND r.departure_port_side = reservation_row.departure_port_side
    AND r.status = 'reserved'
    AND r.reservation_expires_at > tick_time;

  IF carrier_row.passenger_count + active_reserved_seats > carrier_row.seat_capacity THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_CAPACITY_INVARIANT_VIOLATION'
      USING ERRCODE = '23514';
  END IF;

  IF carrier_row.passenger_count >= carrier_row.seat_capacity THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_CAPACITY_INVARIANT_VIOLATION'
      USING ERRCODE = '23514';
  END IF;

  UPDATE public.interstellar_carriers AS c
  SET passenger_count = c.passenger_count + 1
  WHERE c.id = carrier_row.id
    AND c.phase = 'loading'
    AND c.phase_started_at = reservation_row.cycle_started_at
    AND c.current_port_side = reservation_row.departure_port_side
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
$function$

CREATE OR REPLACE FUNCTION private.promote_interstellar_carrier_walkup_queue(p_carrier_id uuid, p_as_of timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  tick_time timestamptz := COALESCE(p_as_of, clock_timestamp());
  carrier_row public.interstellar_carriers%ROWTYPE;
  queue_row public.interstellar_carrier_walkup_queue%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  reservation_row public.interstellar_carrier_reservations%ROWTYPE;
  departure_x_value smallint;
  departure_y_value smallint;
  departure_z_value smallint;
  arrival_x_value smallint;
  arrival_y_value smallint;
  arrival_z_value smallint;
  jump_port_planet_value smallint;
  fare_value bigint;
  boarded_count integer := 0;
BEGIN
  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = p_carrier_id
  FOR UPDATE;

  IF NOT FOUND
     OR carrier_row.phase <> 'last_call'
     OR tick_time >= carrier_row.phase_started_at + interval '15 minutes' THEN
    RETURN 0;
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

  IF fare_value IS NULL OR fare_value <= 0 THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_FARE_NOT_CONFIGURED'
      USING ERRCODE = '55000';
  END IF;

  LOOP
    EXIT WHEN carrier_row.phase <> 'last_call';

    IF carrier_row.passenger_count >= carrier_row.seat_capacity THEN
      PERFORM private.depart_interstellar_carrier_if_full(carrier_row.id, tick_time);
      EXIT;
    END IF;

    SELECT q.*
    INTO queue_row
    FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.carrier_id = carrier_row.id
      AND q.cycle_started_at = carrier_row.phase_started_at - interval '105 minutes'
      AND q.departure_port_side = carrier_row.current_port_side
      AND q.status = 'waiting'
    ORDER BY q.queue_number
    LIMIT 1
    FOR UPDATE SKIP LOCKED;

    IF NOT FOUND THEN
      EXIT;
    END IF;

    SELECT s.*
    INTO ship_row
    FROM public.ships AS s
    WHERE s.id = queue_row.ship_id
      AND s.player_id = queue_row.player_id
    FOR UPDATE;

    IF NOT FOUND THEN
      UPDATE public.interstellar_carrier_walkup_queue AS q
      SET status = 'rejected',
          closed_at = tick_time,
          failure_code = 'PLAYER_SHIP_NOT_FOUND'
      WHERE q.id = queue_row.id;
      CONTINUE;
    END IF;

    IF ship_row.x <> departure_x_value
       OR ship_row.y <> departure_y_value
       OR ship_row.z <> departure_z_value
       OR ship_row.space_x IS NOT NULL
       OR ship_row.space_y IS NOT NULL
       OR ship_row.local_zone_trip_id IS NOT NULL
       OR EXISTS (
         SELECT 1 FROM public.ship_planetary_travels AS t
         WHERE t.ship_id = ship_row.id AND t.completed_at IS NULL
       )
       OR EXISTS (
         SELECT 1 FROM public.ship_interplanetary_travels AS t
         WHERE t.ship_id = ship_row.id AND t.completed_at IS NULL
       ) THEN
      UPDATE public.interstellar_carrier_walkup_queue AS q
      SET status = 'rejected',
          closed_at = tick_time,
          failure_code = 'SHIP_NOT_AT_DEPARTURE_PORT'
      WHERE q.id = queue_row.id;
      CONTINUE;
    END IF;

    SELECT s.jump_port_planet
    INTO jump_port_planet_value
    FROM public.systems AS s
    WHERE s.x = departure_x_value
      AND s.y = departure_y_value
      AND s.z = departure_z_value;

    IF NOT FOUND OR ship_row.planet_number <> jump_port_planet_value THEN
      UPDATE public.interstellar_carrier_walkup_queue AS q
      SET status = 'rejected',
          closed_at = tick_time,
          failure_code = 'SHIP_NOT_AT_DEPARTURE_PORT'
      WHERE q.id = queue_row.id;
      CONTINUE;
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.interstellar_carrier_reservations AS r
      WHERE r.ship_id = ship_row.id
        AND r.status IN ('reserved', 'boarded', 'in_transit')
    ) THEN
      UPDATE public.interstellar_carrier_walkup_queue AS q
      SET status = 'rejected',
          closed_at = tick_time,
          failure_code = 'ACTIVE_INTERSTELLAR_RESERVATION_EXISTS'
      WHERE q.id = queue_row.id;
      CONTINUE;
    END IF;

    UPDATE public.ships AS s
    SET credits = s.credits - fare_value
    WHERE s.id = ship_row.id
      AND s.credits >= fare_value
    RETURNING s.* INTO ship_row;

    IF NOT FOUND THEN
      UPDATE public.interstellar_carrier_walkup_queue AS q
      SET status = 'rejected',
          closed_at = tick_time,
          failure_code = 'INSUFFICIENT_CREDITS'
      WHERE q.id = queue_row.id;
      CONTINUE;
    END IF;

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
      status,
      boarded_at,
      boarding_source
    )
    VALUES (
      carrier_row.id,
      queue_row.player_id,
      queue_row.ship_id,
      carrier_row.current_port_side,
      departure_x_value,
      departure_y_value,
      departure_z_value,
      arrival_x_value,
      arrival_y_value,
      arrival_z_value,
      queue_row.cycle_started_at,
      queue_row.queued_at,
      queue_row.cycle_started_at + interval '105 minutes',
      fare_value,
      'boarded',
      tick_time,
      'walkup'
    )
    RETURNING * INTO reservation_row;

    UPDATE public.interstellar_carriers AS c
    SET passenger_count = c.passenger_count + 1
    WHERE c.id = carrier_row.id
      AND c.phase = 'last_call'
      AND c.current_port_side = queue_row.departure_port_side
      AND c.passenger_count < c.seat_capacity
    RETURNING c.* INTO carrier_row;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'INTERSTELLAR_CARRIER_WALKUP_BOARDING_RACE'
        USING ERRCODE = '40001';
    END IF;

    UPDATE public.interstellar_carrier_walkup_queue AS q
    SET status = 'boarded',
        reservation_id = reservation_row.id,
        boarded_at = tick_time,
        closed_at = tick_time
    WHERE q.id = queue_row.id
      AND q.status = 'waiting';

    IF NOT FOUND THEN
      RAISE EXCEPTION 'INTERSTELLAR_WALKUP_QUEUE_PROMOTION_RACE'
        USING ERRCODE = '40001';
    END IF;

    boarded_count := boarded_count + 1;

    IF carrier_row.passenger_count >= carrier_row.seat_capacity THEN
      PERFORM private.depart_interstellar_carrier_if_full(carrier_row.id, tick_time);
      EXIT;
    END IF;
  END LOOP;

  RETURN boarded_count;
END;
$function$

CREATE OR REPLACE FUNCTION public.join_interstellar_carrier_walkup_queue(p_carrier_id uuid)
 RETURNS interstellar_carrier_walkup_queue
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  carrier_row public.interstellar_carriers%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  queue_row public.interstellar_carrier_walkup_queue%ROWTYPE;
  jump_port_planet_value smallint;
  now_value timestamptz;
  cycle_started_at_value timestamptz;
  departure_x_value smallint;
  departure_y_value smallint;
  departure_z_value smallint;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = p_carrier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  now_value := clock_timestamp();

  IF carrier_row.phase <> 'last_call'
     OR now_value >= carrier_row.phase_started_at + interval '15 minutes' THEN
    RAISE EXCEPTION 'CARRIER_NOT_ACCEPTING_WALKUP_BOARDING'
      USING ERRCODE = '55000';
  END IF;

  cycle_started_at_value := carrier_row.phase_started_at - interval '105 minutes';

  IF carrier_row.current_port_side = 'a' THEN
    departure_x_value := carrier_row.a_x;
    departure_y_value := carrier_row.a_y;
    departure_z_value := carrier_row.a_z;
  ELSE
    departure_x_value := carrier_row.b_x;
    departure_y_value := carrier_row.b_y;
    departure_z_value := carrier_row.b_z;
  END IF;

  SELECT s.*
  INTO ship_row
  FROM public.ships AS s
  WHERE s.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.interstellar_carrier_reservations AS r
  SET status = 'expired',
      expired_at = r.reservation_expires_at
  WHERE r.player_id = player_id_value
    AND r.ship_id = ship_row.id
    AND r.status = 'reserved'
    AND r.reservation_expires_at <= now_value;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_row.id
      AND r.status IN ('reserved', 'boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'ACTIVE_INTERSTELLAR_RESERVATION_EXISTS'
      USING ERRCODE = '55000';
  END IF;

  IF ship_row.x <> departure_x_value
     OR ship_row.y <> departure_y_value
     OR ship_row.z <> departure_z_value
     OR ship_row.space_x IS NOT NULL
     OR ship_row.space_y IS NOT NULL
     OR ship_row.local_zone_trip_id IS NOT NULL THEN
    RAISE EXCEPTION 'SHIP_NOT_AT_CARRIER_JUMP_PORT'
      USING ERRCODE = '55000';
  END IF;

  SELECT s.jump_port_planet
  INTO jump_port_planet_value
  FROM public.systems AS s
  WHERE s.x = departure_x_value
    AND s.y = departure_y_value
    AND s.z = departure_z_value;

  IF NOT FOUND OR ship_row.planet_number <> jump_port_planet_value THEN
    RAISE EXCEPTION 'SHIP_NOT_AT_CARRIER_JUMP_PORT'
      USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_planetary_travels AS t
    WHERE t.ship_id = ship_row.id AND t.completed_at IS NULL
  ) OR EXISTS (
    SELECT 1 FROM public.ship_interplanetary_travels AS t
    WHERE t.ship_id = ship_row.id AND t.completed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'SHIP_MUST_BE_DOCKED_AT_A_PLANET'
      USING ERRCODE = '55000';
  END IF;

  SELECT q.*
  INTO queue_row
  FROM public.interstellar_carrier_walkup_queue AS q
  WHERE q.carrier_id = carrier_row.id
    AND q.cycle_started_at = cycle_started_at_value
    AND q.departure_port_side = carrier_row.current_port_side
    AND q.ship_id = ship_row.id
    AND q.status = 'waiting'
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    RETURN queue_row;
  END IF;

  INSERT INTO public.interstellar_carrier_walkup_queue (
    carrier_id,
    player_id,
    ship_id,
    departure_port_side,
    cycle_started_at
  )
  VALUES (
    carrier_row.id,
    player_id_value,
    ship_row.id,
    carrier_row.current_port_side,
    cycle_started_at_value
  )
  RETURNING * INTO queue_row;

  PERFORM private.promote_interstellar_carrier_walkup_queue(carrier_row.id, now_value);

  SELECT q.*
  INTO queue_row
  FROM public.interstellar_carrier_walkup_queue AS q
  WHERE q.id = queue_row.id;

  RETURN queue_row;
END;
$function$

CREATE OR REPLACE FUNCTION public.cancel_interstellar_carrier_walkup_queue(p_queue_entry_id uuid)
 RETURNS interstellar_carrier_walkup_queue
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  initial_queue_row public.interstellar_carrier_walkup_queue%ROWTYPE;
  queue_row public.interstellar_carrier_walkup_queue%ROWTYPE;
  carrier_row public.interstellar_carriers%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  now_value timestamptz;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT q.*
  INTO initial_queue_row
  FROM public.interstellar_carrier_walkup_queue AS q
  WHERE q.id = p_queue_entry_id
    AND q.player_id = player_id_value;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_WALKUP_QUEUE_ENTRY_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = initial_queue_row.carrier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  SELECT s.*
  INTO ship_row
  FROM public.ships AS s
  WHERE s.id = initial_queue_row.ship_id
    AND s.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT q.*
  INTO queue_row
  FROM public.interstellar_carrier_walkup_queue AS q
  WHERE q.id = p_queue_entry_id
    AND q.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_WALKUP_QUEUE_ENTRY_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  IF queue_row.status <> 'waiting' THEN
    RETURN queue_row;
  END IF;

  now_value := clock_timestamp();

  UPDATE public.interstellar_carrier_walkup_queue AS q
  SET status = 'cancelled',
      closed_at = now_value
  WHERE q.id = queue_row.id
    AND q.status = 'waiting'
  RETURNING q.* INTO queue_row;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_WALKUP_QUEUE_CANCELLATION_RACE'
      USING ERRCODE = '40001';
  END IF;

  RETURN queue_row;
END;
$function$

CREATE OR REPLACE FUNCTION public.get_interstellar_carrier_walkup_queue_position(p_carrier_id uuid)
 RETURNS TABLE(queue_entry_id uuid, status text, queue_position bigint, queued_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT
    q.id,
    q.status,
    CASE
      WHEN q.status = 'waiting' THEN
        1 + (
          SELECT count(*)::bigint
          FROM public.interstellar_carrier_walkup_queue AS ahead
          WHERE ahead.carrier_id = q.carrier_id
            AND ahead.cycle_started_at = q.cycle_started_at
            AND ahead.departure_port_side = q.departure_port_side
            AND ahead.status = 'waiting'
            AND ahead.queue_number < q.queue_number
        )
      ELSE 0::bigint
    END,
    q.queued_at
  FROM public.interstellar_carrier_walkup_queue AS q
  WHERE q.player_id = auth.uid()
    AND q.carrier_id = p_carrier_id
  ORDER BY q.queued_at DESC, q.queue_number DESC
  LIMIT 1;
$function$

CREATE OR REPLACE FUNCTION public.disembark_interstellar_carrier(p_reservation_id uuid)
 RETURNS interstellar_carrier_reservations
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

  PERFORM private.promote_interstellar_carrier_walkup_queue(carrier_row.id, now_value);

  RETURN reservation_row;
END;
$function$

CREATE OR REPLACE FUNCTION public.start_planetary_travel(p_destination_planet smallint)
 RETURNS ship_planetary_travels
 LANGUAGE plpgsql
 SET search_path TO ''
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

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_id_value AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_planetary_travel(p_destination_planet);
END;
$function$

CREATE OR REPLACE FUNCTION public.stop_planetary_travel()
 RETURNS ship_planetary_travels
 LANGUAGE plpgsql
 SET search_path TO ''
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

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_id_value AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  RETURN private.stop_planetary_travel();
END;
$function$

CREATE OR REPLACE FUNCTION public.start_interplanetary_travel(p_coordinate text)
 RETURNS ship_interplanetary_travels
 LANGUAGE plpgsql
 SET search_path TO ''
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

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_id_value AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_interplanetary_travel(p_coordinate);
END;
$function$

CREATE OR REPLACE FUNCTION public.start_interplanetary_return()
 RETURNS ship_interplanetary_travels
 LANGUAGE plpgsql
 SET search_path TO ''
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

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_id_value AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_interplanetary_return();
END;
$function$
