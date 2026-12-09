ALTER FUNCTION private.process_interstellar_carrier_cycles(timestamptz)
  RENAME TO process_interstellar_carrier_cycles_core;

CREATE OR REPLACE FUNCTION private.process_interstellar_carrier_cycles(p_as_of timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  tick_time timestamptz := COALESCE(p_as_of, clock_timestamp());
  queued_carrier record;
  transitions_count integer;
BEGIN
  FOR queued_carrier IN
    SELECT c.id
    FROM public.interstellar_carriers AS c
    WHERE c.phase = 'last_call'
      AND EXISTS (
        SELECT 1
        FROM public.interstellar_carrier_walkup_queue AS q
        WHERE q.carrier_id = c.id
          AND q.cycle_started_at = c.phase_started_at - interval '105 minutes'
          AND q.departure_port_side = c.current_port_side
          AND q.status = 'waiting'
      )
    ORDER BY c.phase_started_at, c.id
    FOR UPDATE OF c SKIP LOCKED
  LOOP
    PERFORM private.promote_interstellar_carrier_walkup_queue(
      queued_carrier.id,
      tick_time
    );
  END LOOP;

  transitions_count :=
    private.process_interstellar_carrier_cycles_core(tick_time);

  RETURN transitions_count;
END;
$function$;

COMMENT ON FUNCTION private.process_interstellar_carrier_cycles(timestamptz) IS
  'Processes FIFO walk-up queues before advancing carrier cycle boundaries, then delegates to the authoritative cycle processor. Runs on the existing five-second server schedule.';

REVOKE ALL ON FUNCTION private.process_interstellar_carrier_cycles(timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION private.process_interstellar_carrier_cycles_core(timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;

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
  WHERE q.player_id = player_id_value
    AND q.status = 'waiting'
  ORDER BY q.queue_number
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    IF queue_row.carrier_id = carrier_row.id
       AND queue_row.cycle_started_at = cycle_started_at_value
       AND queue_row.departure_port_side = carrier_row.current_port_side THEN
      RETURN queue_row;
    END IF;

    RAISE EXCEPTION 'ACTIVE_INTERSTELLAR_WALKUP_QUEUE_EXISTS'
      USING ERRCODE = '55000';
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

  RETURN queue_row;
END;
$function$;

CREATE OR REPLACE FUNCTION public.reserve_interstellar_carrier(p_carrier_id uuid)
 RETURNS interstellar_carrier_reservations
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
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
    AND r.status = 'reserved'
    AND r.reservation_expires_at <= clock_timestamp();

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.player_id = player_id_value
      AND r.status IN ('reserved', 'boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'ACTIVE_INTERSTELLAR_RESERVATION_EXISTS'
      USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_row.id
      AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE'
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

  SELECT r.*
  INTO reservation_row
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = reservation_row.id;

  RETURN reservation_row;
END;
$function$;
