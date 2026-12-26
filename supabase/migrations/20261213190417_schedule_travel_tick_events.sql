CREATE TABLE private.scheduled_game_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event_type text NOT NULL,
  aggregate_id uuid NOT NULL,
  player_id uuid NOT NULL,
  scheduled_at timestamptz NOT NULL,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'processed')),
  attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  failure_count integer NOT NULL DEFAULT 0 CHECK (failure_count >= 0),
  last_attempt_at timestamptz,
  last_error text,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  processed_at timestamptz,
  CONSTRAINT scheduled_game_events_aggregate_unique
    UNIQUE (event_type, aggregate_id)
);

ALTER TABLE private.scheduled_game_events ENABLE ROW LEVEL SECURITY;

CREATE POLICY scheduled_game_events_deny_clients
  ON private.scheduled_game_events
  FOR ALL
  TO anon, authenticated
  USING (false)
  WITH CHECK (false);

REVOKE ALL ON TABLE private.scheduled_game_events FROM PUBLIC, anon, authenticated;
REVOKE ALL ON SEQUENCE private.scheduled_game_events_id_seq FROM PUBLIC, anon, authenticated;

CREATE INDEX scheduled_game_events_due_idx
  ON private.scheduled_game_events (scheduled_at, id)
  WHERE status = 'pending';

CREATE OR REPLACE FUNCTION private.enqueue_planetary_travel_tick()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  ship_player_id uuid;
  ship_fuel numeric;
  duration_seconds numeric;
  depletion_at timestamptz;
  next_at timestamptz;
BEGIN
  SELECT s.player_id, s.fuel
  INTO ship_player_id, ship_fuel
  FROM public.ships AS s
  WHERE s.id = NEW.ship_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'TRAVEL_EVENT_SHIP_NOT_FOUND';
  END IF;

  duration_seconds := GREATEST(
    0,
    EXTRACT(EPOCH FROM (NEW.arrives_at - NEW.departed_at))::numeric
  );

  IF NEW.fuel_cost > 0 AND duration_seconds > 0 THEN
    depletion_at := NEW.fuel_accounted_until
      + make_interval(
          secs => (
            GREATEST(0, ship_fuel) * duration_seconds / NEW.fuel_cost
          )::double precision
        );
  ELSE
    depletion_at := NEW.arrives_at;
  END IF;

  next_at := LEAST(
    NEW.arrives_at,
    depletion_at,
    clock_timestamp() + interval '5 seconds'
  );

  INSERT INTO private.scheduled_game_events (
    event_type, aggregate_id, player_id, scheduled_at, payload
  )
  VALUES (
    'planetary_travel_tick',
    NEW.id,
    ship_player_id,
    next_at,
    jsonb_build_object('travel_type', 'planetary')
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

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.enqueue_planetary_travel_tick()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER ship_planetary_travels_enqueue_tick
  AFTER INSERT ON public.ship_planetary_travels
  FOR EACH ROW
  EXECUTE FUNCTION private.enqueue_planetary_travel_tick();

CREATE OR REPLACE FUNCTION private.enqueue_interplanetary_travel_tick()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  ship_player_id uuid;
  ship_fuel numeric;
  duration_seconds numeric;
  depletion_at timestamptz;
  next_at timestamptz;
BEGIN
  SELECT s.player_id, s.fuel
  INTO ship_player_id, ship_fuel
  FROM public.ships AS s
  WHERE s.id = NEW.ship_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'TRAVEL_EVENT_SHIP_NOT_FOUND';
  END IF;

  duration_seconds := GREATEST(
    0,
    EXTRACT(EPOCH FROM (NEW.arrives_at - NEW.departed_at))::numeric
  );

  IF NEW.fuel_cost > 0 AND duration_seconds > 0 THEN
    depletion_at := NEW.fuel_accounted_until
      + make_interval(
          secs => (
            GREATEST(0, ship_fuel) * duration_seconds / NEW.fuel_cost
          )::double precision
        );
  ELSE
    depletion_at := NEW.arrives_at;
  END IF;

  next_at := LEAST(
    NEW.arrives_at,
    depletion_at,
    clock_timestamp() + interval '5 seconds'
  );

  INSERT INTO private.scheduled_game_events (
    event_type, aggregate_id, player_id, scheduled_at, payload
  )
  VALUES (
    'interplanetary_travel_tick',
    NEW.id,
    ship_player_id,
    next_at,
    jsonb_build_object('travel_type', 'interplanetary')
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

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.enqueue_interplanetary_travel_tick()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER ship_interplanetary_travels_enqueue_tick
  AFTER INSERT ON public.ship_interplanetary_travels
  FOR EACH ROW
  EXECUTE FUNCTION private.enqueue_interplanetary_travel_tick();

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
            + make_interval(
                secs => (
                  GREATEST(0, ship_fuel)
                  * duration_seconds
                  / trip_fuel_cost
                )::double precision
              );
        ELSE
          depletion_at := trip_arrives_at;
        END IF;

        next_run_at := LEAST(
          trip_arrives_at,
          depletion_at,
          clock_timestamp() + interval '5 seconds'
        );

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

      processed_count := processed_count + 1;

    EXCEPTION WHEN OTHERS THEN
      UPDATE private.scheduled_game_events AS e
      SET failure_count = e.failure_count + 1,
          attempt_count = e.attempt_count + 1,
          last_attempt_at = clock_timestamp(),
          last_error = SQLSTATE || ': ' || SQLERRM,
          scheduled_at = clock_timestamp()
            + make_interval(
                secs => LEAST(
                  300,
                  (5 * power(2, LEAST(e.failure_count, 6)))::double precision
                )
              )
      WHERE e.id = due_event.id;

      processed_count := processed_count + 1;
    END;
  END LOOP;

  RETURN processed_count;
END;
$function$;

REVOKE ALL ON FUNCTION private.process_due_game_events(integer)
  FROM PUBLIC, anon, authenticated;

INSERT INTO private.scheduled_game_events (
  event_type, aggregate_id, player_id, scheduled_at, payload
)
SELECT
  'planetary_travel_tick',
  t.id,
  s.player_id,
  LEAST(
    t.arrives_at,
    CASE
      WHEN t.fuel_cost > 0
        THEN t.fuel_accounted_until
          + make_interval(
              secs => (
                GREATEST(0, s.fuel)
                * GREATEST(0, EXTRACT(EPOCH FROM (t.arrives_at - t.departed_at)))
                / t.fuel_cost
              )::double precision
            )
      ELSE t.arrives_at
    END,
    clock_timestamp() + interval '5 seconds'
  ),
  jsonb_build_object('travel_type', 'planetary')
FROM public.ship_planetary_travels AS t
JOIN public.ships AS s ON s.id = t.ship_id
WHERE t.completed_at IS NULL
ON CONFLICT (event_type, aggregate_id) DO NOTHING;

INSERT INTO private.scheduled_game_events (
  event_type, aggregate_id, player_id, scheduled_at, payload
)
SELECT
  'interplanetary_travel_tick',
  t.id,
  s.player_id,
  LEAST(
    t.arrives_at,
    CASE
      WHEN t.fuel_cost > 0
        THEN t.fuel_accounted_until
          + make_interval(
              secs => (
                GREATEST(0, s.fuel)
                * GREATEST(0, EXTRACT(EPOCH FROM (t.arrives_at - t.departed_at)))
                / t.fuel_cost
              )::double precision
            )
      ELSE t.arrives_at
    END,
    clock_timestamp() + interval '5 seconds'
  ),
  jsonb_build_object('travel_type', 'interplanetary')
FROM public.ship_interplanetary_travels AS t
JOIN public.ships AS s ON s.id = t.ship_id
WHERE t.completed_at IS NULL
ON CONFLICT (event_type, aggregate_id) DO NOTHING;

ALTER PUBLICATION supabase_realtime
  ADD TABLE public.ship_planetary_travels, public.ship_interplanetary_travels;

DO $unschedule_travel_workers$
DECLARE
  existing_job record;
BEGIN
  FOR existing_job IN
    SELECT jobid
    FROM cron.job
    WHERE jobname IN (
      'spacetica-resolve-planetary-travels',
      'spacetica-resolve-interplanetary-travels',
      'spacetica-process-due-game-events'
    )
  LOOP
    PERFORM cron.unschedule(existing_job.jobid);
  END LOOP;
END;
$unschedule_travel_workers$;

SELECT cron.schedule(
  'spacetica-process-due-game-events',
  '5 seconds',
  'SELECT private.process_due_game_events(100);'
);
