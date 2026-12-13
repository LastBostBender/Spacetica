ALTER TABLE private.scheduled_game_events
  ALTER COLUMN player_id DROP NOT NULL;

ALTER TABLE private.scheduled_game_events
  ADD CONSTRAINT scheduled_game_events_player_scope_check
  CHECK (
    player_id IS NOT NULL
    OR event_type = 'interstellar_carrier_cycles'
  );

CREATE OR REPLACE FUNCTION private.enqueue_interstellar_carrier_cycle_wakeup(
  p_scheduled_at timestamptz
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF p_scheduled_at IS NULL THEN
    RETURN;
  END IF;

  INSERT INTO private.scheduled_game_events AS existing_event (
    event_type,
    aggregate_id,
    player_id,
    scheduled_at,
    payload
  )
  VALUES (
    'interstellar_carrier_cycles',
    '00000000-0000-0000-0000-000000000001'::uuid,
    NULL,
    p_scheduled_at,
    jsonb_build_object('scope', 'all_interstellar_carriers')
  )
  ON CONFLICT (event_type, aggregate_id)
  DO UPDATE SET
    player_id = NULL,
    scheduled_at = CASE
      WHEN existing_event.status = 'pending'
        THEN LEAST(existing_event.scheduled_at, EXCLUDED.scheduled_at)
      ELSE EXCLUDED.scheduled_at
    END,
    payload = EXCLUDED.payload,
    status = 'pending',
    attempt_count = CASE
      WHEN existing_event.status = 'pending' THEN existing_event.attempt_count
      ELSE 0
    END,
    failure_count = CASE
      WHEN existing_event.status = 'pending' THEN existing_event.failure_count
      ELSE 0
    END,
    last_attempt_at = CASE
      WHEN existing_event.status = 'pending' THEN existing_event.last_attempt_at
      ELSE NULL
    END,
    last_error = CASE
      WHEN existing_event.status = 'pending' THEN existing_event.last_error
      ELSE NULL
    END,
    processed_at = NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION private.enqueue_interstellar_carrier_cycle_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  event_time timestamptz := clock_timestamp();
  next_event_at timestamptz;
BEGIN
  IF NEW.phase = 'loading' THEN
    next_event_at := CASE
      WHEN NEW.passenger_count >= NEW.seat_capacity THEN event_time
      ELSE NEW.phase_started_at + interval '105 minutes'
    END;

  ELSIF NEW.phase = 'last_call' THEN
    IF EXISTS (
      SELECT 1
      FROM public.interstellar_carrier_walkup_queue AS q
      WHERE q.carrier_id = NEW.id
        AND q.cycle_started_at = NEW.phase_started_at - interval '105 minutes'
        AND q.departure_port_side = NEW.current_port_side
        AND q.status = 'waiting'
    ) THEN
      next_event_at := event_time;
    ELSE
      next_event_at := NEW.phase_started_at + interval '15 minutes';
    END IF;

  ELSE
    next_event_at := NEW.phase_started_at + interval '6 hours';
  END IF;

  PERFORM private.enqueue_interstellar_carrier_cycle_wakeup(next_event_at);
  RETURN NEW;
END;
$function$;

CREATE TRIGGER interstellar_carrier_enqueue_cycle_event
  AFTER INSERT OR UPDATE OF phase, phase_started_at, passenger_count
  ON public.interstellar_carriers
  FOR EACH ROW
  EXECUTE FUNCTION private.enqueue_interstellar_carrier_cycle_event();

CREATE OR REPLACE FUNCTION private.enqueue_interstellar_carrier_walkup_wakeup()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  carrier_row public.interstellar_carriers%ROWTYPE;
BEGIN
  IF NEW.status <> 'waiting' THEN
    RETURN NEW;
  END IF;

  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = NEW.carrier_id;

  IF FOUND
     AND carrier_row.phase = 'last_call'
     AND NEW.cycle_started_at = carrier_row.phase_started_at - interval '105 minutes'
     AND NEW.departure_port_side = carrier_row.current_port_side THEN
    PERFORM private.enqueue_interstellar_carrier_cycle_wakeup(clock_timestamp());
  END IF;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER interstellar_carrier_walkup_enqueue_cycle_event
  AFTER INSERT OR UPDATE OF status
  ON public.interstellar_carrier_walkup_queue
  FOR EACH ROW
  EXECUTE FUNCTION private.enqueue_interstellar_carrier_walkup_wakeup();

CREATE OR REPLACE FUNCTION private.enqueue_interstellar_carrier_reservation_expiration()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  reservation_id_value uuid;
  reservation_player_id uuid;
  reservation_status text;
  expiration_time timestamptz;
BEGIN
  IF TG_OP = 'DELETE' THEN
    reservation_id_value := OLD.id;

    UPDATE private.scheduled_game_events AS e
    SET status = 'processed',
        processed_at = clock_timestamp(),
        last_error = NULL
    WHERE e.event_type = 'interstellar_carrier_reservation_expiration'
      AND e.aggregate_id = reservation_id_value
      AND e.status = 'pending';

    RETURN OLD;
  END IF;

  reservation_id_value := NEW.id;

  SELECT r.player_id, r.status, r.reservation_expires_at
  INTO reservation_player_id, reservation_status, expiration_time
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = reservation_id_value;

  IF NOT FOUND THEN
    RETURN NEW;
  END IF;

  IF reservation_status = 'reserved' THEN
    INSERT INTO private.scheduled_game_events AS existing_event (
      event_type,
      aggregate_id,
      player_id,
      scheduled_at,
      payload
    )
    VALUES (
      'interstellar_carrier_reservation_expiration',
      reservation_id_value,
      reservation_player_id,
      expiration_time,
      jsonb_build_object('reservation_id', reservation_id_value)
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
  ELSE
    UPDATE private.scheduled_game_events AS e
    SET status = 'processed',
        processed_at = clock_timestamp(),
        last_error = NULL
    WHERE e.event_type = 'interstellar_carrier_reservation_expiration'
      AND e.aggregate_id = reservation_id_value
      AND e.status = 'pending';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER interstellar_reservation_schedule_expiration
  AFTER INSERT OR UPDATE OR DELETE
  ON public.interstellar_carrier_reservations
  FOR EACH ROW
  EXECUTE FUNCTION private.enqueue_interstellar_carrier_reservation_expiration();

CREATE OR REPLACE FUNCTION private.process_interstellar_carrier_reservation_expiration(
  p_reservation_id uuid,
  p_as_of timestamptz DEFAULT NULL
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  tick_time timestamptz := COALESCE(p_as_of, clock_timestamp());
  expired_count integer := 0;
BEGIN
  UPDATE public.interstellar_carrier_reservations AS r
  SET status = 'expired',
      expired_at = r.reservation_expires_at
  WHERE r.id = p_reservation_id
    AND r.status = 'reserved'
    AND r.reservation_expires_at <= tick_time;

  GET DIAGNOSTICS expired_count = ROW_COUNT;
  RETURN expired_count;
END;
$function$;

CREATE OR REPLACE FUNCTION private.next_interstellar_carrier_cycle_at(
  p_as_of timestamptz DEFAULT NULL
)
RETURNS timestamptz
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT min(candidate.next_event_at)
  FROM (
    SELECT
      CASE c.phase
        WHEN 'loading' THEN
          CASE
            WHEN c.passenger_count >= c.seat_capacity
              THEN COALESCE(p_as_of, clock_timestamp())
            ELSE c.phase_started_at + interval '105 minutes'
          END
        WHEN 'last_call' THEN
          CASE
            WHEN EXISTS (
              SELECT 1
              FROM public.interstellar_carrier_walkup_queue AS q
              WHERE q.carrier_id = c.id
                AND q.cycle_started_at = c.phase_started_at - interval '105 minutes'
                AND q.departure_port_side = c.current_port_side
                AND q.status = 'waiting'
            )
              THEN COALESCE(p_as_of, clock_timestamp())
            ELSE c.phase_started_at + interval '15 minutes'
          END
        WHEN 'in_transit' THEN c.phase_started_at + interval '6 hours'
      END AS next_event_at
    FROM public.interstellar_carriers AS c
  ) AS candidate
  WHERE candidate.next_event_at IS NOT NULL;
$function$;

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
    SELECT e.id, e.event_type, e.aggregate_id, e.player_id, e.attempt_count
    FROM private.scheduled_game_events AS e
    WHERE e.status = 'pending'
      AND e.scheduled_at <= clock_timestamp()
    ORDER BY e.scheduled_at, e.id
    FOR UPDATE SKIP LOCKED
    LIMIT batch_limit
  LOOP
    BEGIN
      IF due_event.event_type = 'interstellar_carrier_cycles' THEN
        PERFORM private.process_interstellar_carrier_cycles(clock_timestamp());

        next_carrier_event_at :=
          private.next_interstellar_carrier_cycle_at(clock_timestamp());

        UPDATE private.scheduled_game_events AS e
        SET status = CASE
              WHEN next_carrier_event_at IS NULL THEN 'processed'
              ELSE 'pending'
            END,
            scheduled_at = COALESCE(next_carrier_event_at, e.scheduled_at),
            attempt_count = e.attempt_count + 1,
            last_attempt_at = clock_timestamp(),
            last_error = NULL,
            processed_at = CASE
              WHEN next_carrier_event_at IS NULL THEN clock_timestamp()
              ELSE NULL
            END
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
        current_player_id := NULL;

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

REVOKE ALL ON FUNCTION private.enqueue_interstellar_carrier_cycle_wakeup(timestamptz)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.enqueue_interstellar_carrier_cycle_event()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.enqueue_interstellar_carrier_walkup_wakeup()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.enqueue_interstellar_carrier_reservation_expiration()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.process_interstellar_carrier_reservation_expiration(uuid, timestamptz)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.next_interstellar_carrier_cycle_at(timestamptz)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.process_due_game_events(integer)
  FROM PUBLIC, anon, authenticated;

SELECT private.enqueue_interstellar_carrier_cycle_wakeup(
  private.next_interstellar_carrier_cycle_at(clock_timestamp())
);

INSERT INTO private.scheduled_game_events (
  event_type,
  aggregate_id,
  player_id,
  scheduled_at,
  payload
)
SELECT
  'interstellar_carrier_reservation_expiration',
  r.id,
  r.player_id,
  r.reservation_expires_at,
  jsonb_build_object('reservation_id', r.id)
FROM public.interstellar_carrier_reservations AS r
WHERE r.status = 'reserved'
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

ALTER PUBLICATION supabase_realtime
  ADD TABLE public.interstellar_carriers, public.interstellar_carrier_reservations;

DO $unschedule_carrier_workers$
DECLARE
  existing_job record;
BEGIN
  FOR existing_job IN
    SELECT jobid
    FROM cron.job
    WHERE jobname IN (
      'spacetica-process-interstellar-carriers',
      'spacetica-expire-interstellar-carrier-reservations'
    )
  LOOP
    PERFORM cron.unschedule(existing_job.jobid);
  END LOOP;
END;
$unschedule_carrier-workers$;
