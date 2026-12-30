CREATE OR REPLACE FUNCTION private.schedule_local_consumables_event(
  p_trip_id uuid,
  p_travel_type text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  trip_row record;
  effective_until timestamptz;
  next_event_at timestamptz;
  food_rate_per_second numeric;
  water_rate_per_second numeric;
BEGIN
  IF p_travel_type = 'planetary' THEN
    SELECT
      t.id,
      t.arrives_at,
      t.completed_at,
      t.food_accounted_until,
      t.food_crew_count,
      t.food_consumption_multiplier,
      t.water_accounted_until,
      t.water_consumption_multiplier,
      s.player_id,
      s.food AS current_food,
      s.water AS current_water
    INTO trip_row
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.id = p_trip_id;

  ELSIF p_travel_type = 'interplanetary' THEN
    SELECT
      t.id,
      t.arrives_at,
      t.completed_at,
      t.food_accounted_until,
      t.food_crew_count,
      t.food_consumption_multiplier,
      t.water_accounted_until,
      t.water_consumption_multiplier,
      s.player_id,
      s.food AS current_food,
      s.water AS current_water
    INTO trip_row
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.id = p_trip_id;

  ELSE
    RAISE EXCEPTION 'INVALID_LOCAL_CONSUMABLE_TRAVEL_TYPE: %', p_travel_type
      USING ERRCODE = '22023';
  END IF;

  IF NOT FOUND THEN
    UPDATE private.scheduled_game_events AS e
    SET status = 'processed',
        processed_at = clock_timestamp(),
        last_error = NULL
    WHERE e.event_type = 'local_consumable_tick'
      AND e.aggregate_id = p_trip_id
      AND e.status = 'pending';
    RETURN;
  END IF;

  effective_until := LEAST(
    COALESCE(trip_row.completed_at, trip_row.arrives_at),
    trip_row.arrives_at
  );

  IF trip_row.food_accounted_until >= effective_until
     AND trip_row.water_accounted_until >= effective_until THEN
    UPDATE private.scheduled_game_events AS e
    SET status = 'processed',
        processed_at = clock_timestamp(),
        last_error = NULL
    WHERE e.event_type = 'local_consumable_tick'
      AND e.aggregate_id = p_trip_id
      AND e.status = 'pending';
    RETURN;
  END IF;

  IF trip_row.completed_at IS NOT NULL THEN
    next_event_at := clock_timestamp();
  ELSE
    next_event_at := trip_row.arrives_at;

    food_rate_per_second := (
      2::numeric
      * GREATEST(1, trip_row.food_crew_count)
      * GREATEST(0, trip_row.food_consumption_multiplier)
    ) / 60;

    water_rate_per_second := (
      2::numeric
      * GREATEST(1, trip_row.food_crew_count)
      * GREATEST(0, trip_row.water_consumption_multiplier)
    ) / 60;

    IF trip_row.current_food > 0 AND food_rate_per_second > 0 THEN
      next_event_at := LEAST(
        next_event_at,
        trip_row.food_accounted_until
          + make_interval(secs => (
              trip_row.current_food / food_rate_per_second
            )::double precision)
      );
    END IF;

    IF trip_row.current_water > 0 AND water_rate_per_second > 0 THEN
      next_event_at := LEAST(
        next_event_at,
        trip_row.water_accounted_until
          + make_interval(secs => (
              trip_row.current_water / water_rate_per_second
            )::double precision)
      );
    END IF;

    IF next_event_at <= clock_timestamp() THEN
      next_event_at := clock_timestamp() + interval '1 second';
    END IF;
  END IF;

  INSERT INTO private.scheduled_game_events AS existing_event (
    event_type,
    aggregate_id,
    player_id,
    scheduled_at,
    payload
  )
  VALUES (
    'local_consumable_tick',
    p_trip_id,
    trip_row.player_id,
    next_event_at,
    jsonb_build_object('travel_type', p_travel_type)
  )
  ON CONFLICT (event_type, aggregate_id)
  DO UPDATE SET
    player_id = EXCLUDED.player_id,
    scheduled_at = EXCLUDED.scheduled_at,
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

CREATE OR REPLACE FUNCTION private.enqueue_local_consumable_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM private.schedule_local_consumables_event(
    NEW.id,
    CASE TG_TABLE_NAME
      WHEN 'ship_planetary_travels' THEN 'planetary'
      WHEN 'ship_interplanetary_travels' THEN 'interplanetary'
      ELSE NULL
    END
  );
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS ship_planetary_travels_schedule_consumption
  ON public.ship_planetary_travels;
CREATE TRIGGER ship_planetary_travels_schedule_consumption
  AFTER INSERT OR UPDATE OF completed_at
  ON public.ship_planetary_travels
  FOR EACH ROW
  EXECUTE FUNCTION private.enqueue_local_consumable_event();

DROP TRIGGER IF EXISTS ship_interplanetary_travels_schedule_consumption
  ON public.ship_interplanetary_travels;
CREATE TRIGGER ship_interplanetary_travels_schedule_consumption
  AFTER INSERT OR UPDATE OF completed_at
  ON public.ship_interplanetary_travels
  FOR EACH ROW
  EXECUTE FUNCTION private.enqueue_local_consumable_event();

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
    SELECT e.id, e.event_type, e.aggregate_id, e.player_id, e.attempt_count, e.payload
    FROM private.scheduled_game_events AS e
    WHERE e.status = 'pending'
      AND e.scheduled_at <= clock_timestamp()
    ORDER BY e.scheduled_at, e.id
    FOR UPDATE SKIP LOCKED
    LIMIT batch_limit
  LOOP
    BEGIN
      IF due_event.event_type = 'local_consumable_tick' THEN
        PERFORM private.process_food_consumption_ticks(due_event.player_id);
        PERFORM private.process_water_consumption_ticks(due_event.player_id);
        PERFORM private.schedule_local_consumables_event(
          due_event.aggregate_id,
          due_event.payload->>'travel_type'
        );

        UPDATE private.scheduled_game_events AS e
        SET attempt_count = e.attempt_count + 1,
            last_attempt_at = clock_timestamp(),
            last_error = NULL
        WHERE e.id = due_event.id;

      ELSIF due_event.event_type = 'interstellar_carrier_cycles' THEN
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

REVOKE ALL ON FUNCTION private.schedule_local_consumables_event(uuid, text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.enqueue_local_consumable_event()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.process_due_game_events(integer)
  FROM PUBLIC, anon, authenticated;

DO $backfill_local_consumables$
DECLARE
  trip_row record;
BEGIN
  FOR trip_row IN
    SELECT t.id
    FROM public.ship_planetary_travels AS t
    WHERE t.food_accounted_until
        < LEAST(COALESCE(t.completed_at, t.arrives_at), t.arrives_at)
       OR t.water_accounted_until
        < LEAST(COALESCE(t.completed_at, t.arrives_at), t.arrives_at)
  LOOP
    PERFORM private.schedule_local_consumables_event(trip_row.id, 'planetary');
  END LOOP;

  FOR trip_row IN
    SELECT t.id
    FROM public.ship_interplanetary_travels AS t
    WHERE t.food_accounted_until
        < LEAST(COALESCE(t.completed_at, t.arrives_at), t.arrives_at)
       OR t.water_accounted_until
        < LEAST(COALESCE(t.completed_at, t.arrives_at), t.arrives_at)
  LOOP
    PERFORM private.schedule_local_consumables_event(trip_row.id, 'interplanetary');
  END LOOP;
END;
$backfill_local_consumables$;

DO $unschedule_local_consumption_worker$
DECLARE
  existing_job record;
BEGIN
  FOR existing_job IN
    SELECT jobid
    FROM cron.job
    WHERE jobname = 'spacetica-process-local-food-consumption'
  LOOP
    PERFORM cron.unschedule(existing_job.jobid);
  END LOOP;
END;
$unschedule_local_consumption_worker$;
