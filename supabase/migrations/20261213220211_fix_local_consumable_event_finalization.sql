CREATE OR REPLACE FUNCTION private.process_food_consumption_ticks(
  p_player_id uuid DEFAULT NULL
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_tick_time timestamptz := COALESCE(
    NULLIF(current_setting('spacetica.game_event_as_of', true), '')::timestamptz,
    clock_timestamp()
  );
  v_trip record;
  v_ship public.ships%ROWTYPE;
  v_effective_until timestamptz;
  v_elapsed_seconds numeric;
  v_food_due numeric(14,8);
  v_food_delta numeric(14,8);
  v_processed integer := 0;
BEGIN
  FOR v_trip IN
    SELECT t.id,t.ship_id,t.food_accounted_until,t.completed_at,t.arrives_at,
           t.food_crew_count,t.food_consumption_multiplier
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.food_accounted_until < LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id=p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    SELECT s.* INTO v_ship
    FROM public.ships AS s WHERE s.id=v_trip.ship_id FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    v_effective_until:=LEAST(
      v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at
    );
    v_elapsed_seconds:=GREATEST(
      0,EXTRACT(EPOCH FROM (v_effective_until-v_trip.food_accounted_until))::numeric
    );
    v_food_due:=(
      v_elapsed_seconds/60*2*v_trip.food_crew_count*v_trip.food_consumption_multiplier
    )::numeric(14,8);
    v_food_delta:=LEAST(v_ship.food,GREATEST(0,v_food_due));

    UPDATE public.ships SET food=GREATEST(0,food-v_food_delta) WHERE id=v_ship.id;
    UPDATE public.ship_planetary_travels
    SET food_consumed=food_consumed+v_food_delta,food_accounted_until=v_effective_until
    WHERE id=v_trip.id;
    v_processed:=v_processed+1;
  END LOOP;

  FOR v_trip IN
    SELECT t.id,t.ship_id,t.food_accounted_until,t.completed_at,t.arrives_at,
           t.food_crew_count,t.food_consumption_multiplier
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.food_accounted_until < LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id=p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    SELECT s.* INTO v_ship
    FROM public.ships AS s WHERE s.id=v_trip.ship_id FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    v_effective_until:=LEAST(
      v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at
    );
    v_elapsed_seconds:=GREATEST(
      0,EXTRACT(EPOCH FROM (v_effective_until-v_trip.food_accounted_until))::numeric
    );
    v_food_due:=(
      v_elapsed_seconds/60*2*v_trip.food_crew_count*v_trip.food_consumption_multiplier
    )::numeric(14,8);
    v_food_delta:=LEAST(v_ship.food,GREATEST(0,v_food_due));

    UPDATE public.ships SET food=GREATEST(0,food-v_food_delta) WHERE id=v_ship.id;
    UPDATE public.ship_interplanetary_travels
    SET food_consumed=food_consumed+v_food_delta,food_accounted_until=v_effective_until
    WHERE id=v_trip.id;
    v_processed:=v_processed+1;
  END LOOP;

  RETURN v_processed;
END;
$function$;

CREATE OR REPLACE FUNCTION private.process_water_consumption_ticks(
  p_player_id uuid DEFAULT NULL
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_tick_time timestamptz := COALESCE(
    NULLIF(current_setting('spacetica.game_event_as_of', true), '')::timestamptz,
    clock_timestamp()
  );
  v_trip record;
  v_ship public.ships%ROWTYPE;
  v_effective_until timestamptz;
  v_elapsed_seconds numeric;
  v_water_due numeric(14,8);
  v_water_delta numeric(14,8);
  v_processed integer := 0;
BEGIN
  FOR v_trip IN
    SELECT t.id,t.ship_id,t.water_accounted_until,t.completed_at,t.arrives_at,
           t.food_crew_count,t.water_consumption_multiplier
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.water_accounted_until < LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id=p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    SELECT s.* INTO v_ship
    FROM public.ships AS s WHERE s.id=v_trip.ship_id FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    v_effective_until:=LEAST(
      v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at
    );
    v_elapsed_seconds:=GREATEST(
      0,EXTRACT(EPOCH FROM (v_effective_until-v_trip.water_accounted_until))::numeric
    );
    v_water_due:=(
      v_elapsed_seconds/60*2*v_trip.food_crew_count*v_trip.water_consumption_multiplier
    )::numeric(14,8);
    v_water_delta:=LEAST(v_ship.water,GREATEST(0,v_water_due));

    UPDATE public.ships SET water=GREATEST(0,water-v_water_delta) WHERE id=v_ship.id;
    UPDATE public.ship_planetary_travels
    SET water_consumed=water_consumed+v_water_delta,water_accounted_until=v_effective_until
    WHERE id=v_trip.id;
    v_processed:=v_processed+1;
  END LOOP;

  FOR v_trip IN
    SELECT t.id,t.ship_id,t.water_accounted_until,t.completed_at,t.arrives_at,
           t.food_crew_count,t.water_consumption_multiplier
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.water_accounted_until < LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id=p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    SELECT s.* INTO v_ship
    FROM public.ships AS s WHERE s.id=v_trip.ship_id FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    v_effective_until:=LEAST(
      v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at
    );
    v_elapsed_seconds:=GREATEST(
      0,EXTRACT(EPOCH FROM (v_effective_until-v_trip.water_accounted_until))::numeric
    );
    v_water_due:=(
      v_elapsed_seconds/60*2*v_trip.food_crew_count*v_trip.water_consumption_multiplier
    )::numeric(14,8);
    v_water_delta:=LEAST(v_ship.water,GREATEST(0,v_water_due));

    UPDATE public.ships SET water=GREATEST(0,water-v_water_delta) WHERE id=v_ship.id;
    UPDATE public.ship_interplanetary_travels
    SET water_consumed=water_consumed+v_water_delta,water_accounted_until=v_effective_until
    WHERE id=v_trip.id;
    v_processed:=v_processed+1;
  END LOOP;

  RETURN v_processed;
END;
$function$;

CREATE OR REPLACE FUNCTION private.enqueue_local_consumable_finalization_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  player_id_value uuid;
BEGIN
  IF OLD.completed_at IS NOT NULL OR NEW.completed_at IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT s.player_id INTO player_id_value
  FROM public.ships AS s WHERE s.id=NEW.ship_id;
  IF NOT FOUND THEN RETURN NEW; END IF;

  INSERT INTO private.scheduled_game_events(
    event_type,aggregate_id,player_id,scheduled_at,payload
  )
  VALUES (
    'local_consumable_finalize',NEW.id,player_id_value,NEW.completed_at,
    jsonb_build_object(
      'travel_type',
      CASE TG_TABLE_NAME
        WHEN 'ship_planetary_travels' THEN 'planetary'
        WHEN 'ship_interplanetary_travels' THEN 'interplanetary'
      END
    )
  )
  ON CONFLICT (event_type,aggregate_id) DO NOTHING;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.process_local_consumable_game_event(
  p_event_id bigint,
  p_event_type text,
  p_trip_id uuid,
  p_player_id uuid,
  p_scheduled_at timestamptz,
  p_travel_type text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM set_config('spacetica.game_event_as_of',p_scheduled_at::text,true);
  PERFORM private.process_food_consumption_ticks(p_player_id);
  PERFORM private.process_water_consumption_ticks(p_player_id);
  PERFORM set_config('spacetica.game_event_as_of','',true);

  IF p_event_type='local_consumable_tick' THEN
    PERFORM private.schedule_local_consumables_event(p_trip_id,p_travel_type);
    UPDATE private.scheduled_game_events
    SET attempt_count=attempt_count+1,
        last_attempt_at=clock_timestamp(),
        last_error=NULL
    WHERE id=p_event_id;

  ELSIF p_event_type='local_consumable_finalize' THEN
    UPDATE private.scheduled_game_events
    SET status='processed',
        attempt_count=attempt_count+1,
        last_attempt_at=clock_timestamp(),
        last_error=NULL,
        processed_at=clock_timestamp()
    WHERE id=p_event_id;
  ELSE
    RAISE EXCEPTION 'UNKNOWN_LOCAL_CONSUMABLE_EVENT_TYPE: %',p_event_type
      USING ERRCODE='22023';
  END IF;
END;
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
  batch_limit integer := GREATEST(1,LEAST(COALESCE(p_batch_size,100),500));
BEGIN
  FOR due_event IN
    SELECT e.id,e.event_type,e.aggregate_id,e.player_id,e.attempt_count,e.payload,e.scheduled_at
    FROM private.scheduled_game_events AS e
    WHERE e.status='pending' AND e.scheduled_at<=clock_timestamp()
    ORDER BY e.scheduled_at,e.id
    FOR UPDATE SKIP LOCKED
    LIMIT batch_limit
  LOOP
    BEGIN
      IF due_event.event_type IN ('local_consumable_tick','local_consumable_finalize') THEN
        PERFORM private.process_local_consumable_game_event(
          due_event.id,
          due_event.event_type,
          due_event.aggregate_id,
          due_event.player_id,
          due_event.scheduled_at,
          due_event.payload->>'travel_type'
        );

      ELSIF due_event.event_type='interstellar_carrier_cycles' THEN
        PERFORM private.process_interstellar_carrier_cycles(clock_timestamp());
        next_carrier_event_at:=private.next_interstellar_carrier_cycle_at(clock_timestamp());

        UPDATE private.scheduled_game_events AS e
        SET status=CASE WHEN next_carrier_event_at IS NULL THEN 'processed' ELSE 'pending' END,
            scheduled_at=COALESCE(next_carrier_event_at,e.scheduled_at),
            attempt_count=e.attempt_count+1,
            last_attempt_at=clock_timestamp(),
            last_error=NULL,
            processed_at=CASE WHEN next_carrier_event_at IS NULL THEN clock_timestamp() ELSE NULL END
        WHERE e.id=due_event.id;

      ELSIF due_event.event_type='interstellar_carrier_reservation_expiration' THEN
        PERFORM private.process_interstellar_carrier_reservation_expiration(
          due_event.aggregate_id,clock_timestamp()
        );

        UPDATE private.scheduled_game_events AS e
        SET status='processed',
            attempt_count=e.attempt_count+1,
            last_attempt_at=clock_timestamp(),
            last_error=NULL,
            processed_at=clock_timestamp()
        WHERE e.id=due_event.id;

      ELSE
        current_player_id:=due_event.player_id;

        IF due_event.event_type='planetary_travel_tick' THEN
          SELECT s.player_id INTO current_player_id
          FROM public.ship_planetary_travels AS t
          JOIN public.ships AS s ON s.id=t.ship_id
          WHERE t.id=due_event.aggregate_id AND t.completed_at IS NULL;

          IF FOUND THEN
            PERFORM private.process_planetary_travel_ticks(current_player_id);
          END IF;

          SELECT t.completed_at,t.arrives_at,t.departed_at,t.fuel_cost,
                 t.fuel_accounted_until,s.fuel
          INTO trip_completed_at,trip_arrives_at,trip_departed_at,trip_fuel_cost,
               trip_fuel_accounted_until,ship_fuel
          FROM public.ship_planetary_travels AS t
          JOIN public.ships AS s ON s.id=t.ship_id
          WHERE t.id=due_event.aggregate_id;

        ELSIF due_event.event_type='interplanetary_travel_tick' THEN
          SELECT s.player_id INTO current_player_id
          FROM public.ship_interplanetary_travels AS t
          JOIN public.ships AS s ON s.id=t.ship_id
          WHERE t.id=due_event.aggregate_id AND t.completed_at IS NULL;

          IF FOUND THEN
            PERFORM private.process_interplanetary_travel_ticks(current_player_id);
          END IF;

          SELECT t.completed_at,t.arrives_at,t.departed_at,t.fuel_cost,
                 t.fuel_accounted_until,s.fuel
          INTO trip_completed_at,trip_arrives_at,trip_departed_at,trip_fuel_cost,
               trip_fuel_accounted_until,ship_fuel
          FROM public.ship_interplanetary_travels AS t
          JOIN public.ships AS s ON s.id=t.ship_id
          WHERE t.id=due_event.aggregate_id;

        ELSE
          RAISE EXCEPTION 'UNKNOWN_GAME_EVENT_TYPE: %',due_event.event_type;
        END IF;

        IF FOUND AND trip_completed_at IS NOT NULL AND current_player_id IS NOT NULL THEN
          PERFORM set_config('spacetica.game_event_as_of',trip_completed_at::text,true);
          PERFORM private.process_food_consumption_ticks(current_player_id);
          PERFORM private.process_water_consumption_ticks(current_player_id);
          PERFORM set_config('spacetica.game_event_as_of','',true);
        END IF;

        IF NOT FOUND OR trip_completed_at IS NOT NULL THEN
          UPDATE private.scheduled_game_events AS e
          SET status='processed',
              attempt_count=e.attempt_count+1,
              last_attempt_at=clock_timestamp(),
              last_error=NULL,
              processed_at=clock_timestamp()
          WHERE e.id=due_event.id;
        ELSE
          duration_seconds:=GREATEST(
            0,EXTRACT(EPOCH FROM (trip_arrives_at-trip_departed_at))::numeric
          );

          IF trip_fuel_cost>0 AND duration_seconds>0 THEN
            depletion_at:=trip_fuel_accounted_until
              + make_interval(secs=>(
                  GREATEST(0,ship_fuel)*duration_seconds/trip_fuel_cost
                )::double precision);
          ELSE
            depletion_at:=trip_arrives_at;
          END IF;

          next_run_at:=LEAST(trip_arrives_at,depletion_at);
          IF next_run_at<=clock_timestamp() THEN
            next_run_at:=clock_timestamp()+interval '1 second';
          END IF;

          UPDATE private.scheduled_game_events AS e
          SET scheduled_at=next_run_at,
              attempt_count=e.attempt_count+1,
              last_attempt_at=clock_timestamp(),
              last_error=NULL
          WHERE e.id=due_event.id;
        END IF;
      END IF;

      processed_count:=processed_count+1;

    EXCEPTION WHEN OTHERS THEN
      UPDATE private.scheduled_game_events AS e
      SET failure_count=e.failure_count+1,
          attempt_count=e.attempt_count+1,
          last_attempt_at=clock_timestamp(),
          last_error=SQLSTATE||': '||SQLERRM,
          scheduled_at=clock_timestamp()+make_interval(secs=>LEAST(
            300,(5*power(2,LEAST(e.failure_count,6)))::double precision))
      WHERE e.id=due_event.id;

      processed_count:=processed_count+1;
    END;
  END LOOP;

  RETURN processed_count;
END;
$function$;

CREATE OR REPLACE FUNCTION private.stop_planetary_travel()
RETURNS public.ship_planetary_travels
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  current_player_id uuid:=auth.uid();
  current_ship public.ships%ROWTYPE;
  active_trip public.ship_planetary_travels%ROWTYPE;
  stop_time timestamptz;
  total_seconds numeric;
  elapsed_seconds numeric;
  progress numeric;
  stopped_x numeric;
  stopped_y numeric;
  stopped_trip public.ship_planetary_travels%ROWTYPE;
BEGIN
  IF current_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501';
  END IF;

  PERFORM private.process_planetary_travel_ticks(current_player_id);

  SELECT * INTO current_ship
  FROM public.ships WHERE player_id=current_player_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT * INTO active_trip
  FROM public.ship_planetary_travels
  WHERE ship_id=current_ship.id AND completed_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'NO_ACTIVE_TRIP' USING ERRCODE='55000'; END IF;

  stop_time:=LEAST(active_trip.fuel_accounted_until,active_trip.arrives_at);

  PERFORM set_config('spacetica.game_event_as_of',stop_time::text,true);
  PERFORM private.process_food_consumption_ticks(current_player_id);
  PERFORM private.process_water_consumption_ticks(current_player_id);
  PERFORM set_config('spacetica.game_event_as_of','',true);

  total_seconds:=GREATEST(
    0,EXTRACT(EPOCH FROM (active_trip.arrives_at-active_trip.departed_at))::numeric
  );
  elapsed_seconds:=GREATEST(
    0,EXTRACT(EPOCH FROM (stop_time-active_trip.departed_at))::numeric
  );
  progress:=CASE WHEN total_seconds>0 THEN LEAST(1,elapsed_seconds/total_seconds) ELSE 1 END;

  IF progress>=1 THEN
    RAISE EXCEPTION 'TRIP_ALREADY_ARRIVED' USING ERRCODE='55000';
  END IF;

  stopped_x:=active_trip.route_start_x
    + progress*(active_trip.route_end_x-active_trip.route_start_x);
  stopped_y:=active_trip.route_start_y
    + progress*(active_trip.route_end_y-active_trip.route_start_y);

  UPDATE public.ships
  SET space_x=round(stopped_x,8),space_y=round(stopped_y,8)
  WHERE id=current_ship.id;

  UPDATE public.ship_planetary_travels
  SET completed_at=stop_time,fuel_accounted_until=stop_time,status='stopped'
  WHERE id=active_trip.id
  RETURNING * INTO stopped_trip;

  RETURN stopped_trip;
END;
$function$;

DROP TRIGGER IF EXISTS ship_planetary_travels_schedule_consumption
  ON public.ship_planetary_travels;
CREATE TRIGGER ship_planetary_travels_schedule_consumption
  AFTER INSERT ON public.ship_planetary_travels
  FOR EACH ROW EXECUTE FUNCTION private.enqueue_local_consumable_event();

DROP TRIGGER IF EXISTS ship_interplanetary_travels_schedule_consumption
  ON public.ship_interplanetary_travels;
CREATE TRIGGER ship_interplanetary_travels_schedule_consumption
  AFTER INSERT ON public.ship_interplanetary_travels
  FOR EACH ROW EXECUTE FUNCTION private.enqueue_local_consumable_event();

DROP TRIGGER IF EXISTS ship_planetary_travels_finalize_consumption
  ON public.ship_planetary_travels;
CREATE TRIGGER ship_planetary_travels_finalize_consumption
  AFTER UPDATE OF completed_at ON public.ship_planetary_travels
  FOR EACH ROW
  WHEN (OLD.completed_at IS NULL AND NEW.completed_at IS NOT NULL)
  EXECUTE FUNCTION private.enqueue_local_consumable_finalization_event();

DROP TRIGGER IF EXISTS ship_interplanetary_travels_finalize_consumption
  ON public.ship_interplanetary_travels;
CREATE TRIGGER ship_interplanetary_travels_finalize_consumption
  AFTER UPDATE OF completed_at ON public.ship_interplanetary_travels
  FOR EACH ROW
  WHEN (OLD.completed_at IS NULL AND NEW.completed_at IS NOT NULL)
  EXECUTE FUNCTION private.enqueue_local_consumable_finalization_event();

REVOKE ALL ON FUNCTION private.enqueue_local_consumable_finalization_event()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.process_local_consumable_game_event(bigint,text,uuid,uuid,timestamptz,text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.process_due_game_events(integer)
  FROM PUBLIC, anon, authenticated;
