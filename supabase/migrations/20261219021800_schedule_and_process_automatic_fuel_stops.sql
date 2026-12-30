
DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  -- Planetary processor: recognize the one-minute technical stop.
  v_definition:=pg_get_functiondef('private.process_planetary_travel_ticks(uuid)'::regprocedure);

  v_old:=$old$
    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    effective_until := LEAST(tick_time, active_trip.arrives_at);
$old$;
  v_new:=$new$
    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    IF active_trip.status='refueling' THEN
      IF active_trip.refueling_until IS NULL OR active_trip.refueling_until>tick_time THEN
        CONTINUE;
      END IF;
      PERFORM private.complete_ship_refueling('planetary',active_trip.id,tick_time);
      SELECT * INTO active_trip
      FROM public.ship_planetary_travels
      WHERE id=active_trip.id;
      SELECT * INTO current_ship
      FROM public.ships
      WHERE id=active_trip.ship_id
      FOR UPDATE;
      IF NOT FOUND THEN
        CONTINUE;
      END IF;
    END IF;

    effective_until := LEAST(tick_time, active_trip.arrives_at);
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'PLANETARY_PROCESSOR_LOOP_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:=$old$
    total_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (
        active_trip.arrives_at - active_trip.departed_at
      ))::numeric
    );
$old$;
  v_new:=$new$
    total_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (
        active_trip.arrives_at - active_trip.departed_at
      ))::numeric - active_trip.fuel_paused_seconds
    );
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'PLANETARY_PROCESSOR_DURATION_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:='    IF new_consumed < total_fuel'||E'\n'||
         '       AND fuel_delta >= current_ship.fuel THEN';
  v_new:=$new$
    IF new_consumed < total_fuel
       AND current_ship.fuel > 0
       AND active_trip.fuel_warning_at IS NULL
       AND GREATEST(0,current_ship.fuel-fuel_delta) <= current_ship.max_fuel*0.10 THEN
      fuel_delta := GREATEST(0,current_ship.fuel-current_ship.max_fuel*0.10);
      new_consumed := active_trip.fuel_consumed+fuel_delta;

      UPDATE public.ships
      SET fuel=GREATEST(0,current_ship.fuel-fuel_delta)
      WHERE id=active_trip.ship_id;

      UPDATE public.ship_planetary_travels
      SET fuel_consumed=new_consumed,
          fuel_accounted_until=tick_time,
          fuel_warning_at=tick_time
      WHERE id=active_trip.id AND completed_at IS NULL;

      IF NOT private.begin_ship_refueling('planetary',active_trip.id,tick_time) THEN
        PERFORM private.reschedule_ship_travel_tick(active_trip.id,'planetary');
      END IF;

      completed_count:=completed_count+1;
      CONTINUE;
    END IF;

    IF new_consumed < total_fuel
       AND fuel_delta >= current_ship.fuel THEN
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'PLANETARY_PROCESSOR_DEPLETION_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:=$old$
      stopped_at := active_trip.departed_at
        + (active_trip.arrives_at - active_trip.departed_at) * progress::double precision;
$old$;
  v_new:=$new$
      stopped_at := active_trip.departed_at
        + make_interval(secs => (
            total_seconds*progress+active_trip.fuel_paused_seconds
          )::double precision);
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'PLANETARY_PROCESSOR_STOP_TIME_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;

  -- Interplanetary processor: same stop semantics and preserved zone progress.
  v_definition:=pg_get_functiondef('private.process_interplanetary_travel_ticks(uuid)'::regprocedure);

  v_old:=$old$
    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    effective_until := LEAST(tick_time, active_trip.arrives_at);
$old$;
  v_new:=$new$
    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    IF active_trip.status='refueling' THEN
      IF active_trip.refueling_until IS NULL OR active_trip.refueling_until>tick_time THEN
        CONTINUE;
      END IF;
      PERFORM private.complete_ship_refueling('interplanetary',active_trip.id,tick_time);
      SELECT * INTO active_trip
      FROM public.ship_interplanetary_travels
      WHERE id=active_trip.id;
      SELECT * INTO current_ship
      FROM public.ships
      WHERE id=active_trip.ship_id
      FOR UPDATE;
      IF NOT FOUND THEN
        CONTINUE;
      END IF;
    END IF;

    effective_until := LEAST(tick_time, active_trip.arrives_at);
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'INTERPLANETARY_PROCESSOR_LOOP_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:=$old$
    total_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (active_trip.arrives_at - active_trip.departed_at))::numeric
    );
$old$;
  v_new:=$new$
    total_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (active_trip.arrives_at - active_trip.departed_at))::numeric
        - active_trip.fuel_paused_seconds
    );
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'INTERPLANETARY_PROCESSOR_DURATION_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:='    IF new_consumed < total_fuel'||E'\n'||
         '       AND fuel_delta >= current_ship.fuel THEN';
  v_new:=$new$
    IF new_consumed < total_fuel
       AND current_ship.fuel > 0
       AND active_trip.fuel_warning_at IS NULL
       AND GREATEST(0,current_ship.fuel-fuel_delta) <= current_ship.max_fuel*0.10 THEN
      fuel_delta := GREATEST(0,current_ship.fuel-current_ship.max_fuel*0.10);
      new_consumed := active_trip.fuel_consumed+fuel_delta;

      UPDATE public.ships
      SET fuel=GREATEST(0,current_ship.fuel-fuel_delta)
      WHERE id=active_trip.ship_id;

      UPDATE public.ship_interplanetary_travels
      SET fuel_consumed=new_consumed,
          fuel_accounted_until=tick_time,
          fuel_warning_at=tick_time
      WHERE id=active_trip.id AND completed_at IS NULL;

      IF NOT private.begin_ship_refueling('interplanetary',active_trip.id,tick_time) THEN
        PERFORM private.reschedule_ship_travel_tick(active_trip.id,'interplanetary');
      END IF;

      completed_count:=completed_count+1;
      CONTINUE;
    END IF;

    IF new_consumed < total_fuel
       AND fuel_delta >= current_ship.fuel THEN
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'INTERPLANETARY_PROCESSOR_DEPLETION_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:=$old$
      stopped_at := active_trip.departed_at
        + make_interval(secs => (total_seconds * progress)::double precision);
$old$;
  v_new:=$new$
      stopped_at := active_trip.departed_at
        + make_interval(secs => (
            total_seconds*progress+active_trip.fuel_paused_seconds
          )::double precision);
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'INTERPLANETARY_PROCESSOR_STOP_TIME_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END
$migration$;

-- Due event execution waits for the refueling deadline or the next 10 percent boundary.
DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition:=pg_get_functiondef('private.process_due_game_events(integer)'::regprocedure);

  v_old:='  ship_fuel numeric;'||E'\n'||
         '  duration_seconds numeric;'||E'\n'||
         '  depletion_at timestamptz;';
  v_new:='  ship_fuel numeric;'||E'\n'||
         '  ship_max_fuel numeric;'||E'\n'||
         '  trip_fuel_paused_seconds numeric;'||E'\n'||
         '  trip_fuel_warning_at timestamptz;'||E'\n'||
         '  trip_status text;'||E'\n'||
         '  trip_refueling_until timestamptz;'||E'\n'||
         '  energy_until_event numeric;'||E'\n'||
         '  duration_seconds numeric;'||E'\n'||
         '  depletion_at timestamptz;';
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'DUE_EVENT_DECLARATION_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:='            t.fuel_accounted_until,'||E'\n'||
         '            s.fuel'||E'\n'||
         '          INTO'||E'\n'||
         '            trip_completed_at,'||E'\n'||
         '            trip_arrives_at,'||E'\n'||
         '            trip_departed_at,'||E'\n'||
         '            trip_fuel_cost,'||E'\n'||
         '            trip_fuel_accounted_until,'||E'\n'||
         '            ship_fuel';
  v_new:='            t.fuel_accounted_until,'||E'\n'||
         '            s.fuel,'||E'\n'||
         '            s.max_fuel,'||E'\n'||
         '            t.fuel_paused_seconds,'||E'\n'||
         '            t.fuel_warning_at,'||E'\n'||
         '            t.status,'||E'\n'||
         '            t.refueling_until'||E'\n'||
         '          INTO'||E'\n'||
         '            trip_completed_at,'||E'\n'||
         '            trip_arrives_at,'||E'\n'||
         '            trip_departed_at,'||E'\n'||
         '            trip_fuel_cost,'||E'\n'||
         '            trip_fuel_accounted_until,'||E'\n'||
         '            ship_fuel,'||E'\n'||
         '            ship_max_fuel,'||E'\n'||
         '            trip_fuel_paused_seconds,'||E'\n'||
         '            trip_fuel_warning_at,'||E'\n'||
         '            trip_status,'||E'\n'||
         '            trip_refueling_until';
  IF (length(v_definition)-length(replace(v_definition,v_old,'')))/length(v_old)<>2 THEN
    RAISE EXCEPTION 'DUE_EVENT_SELECT_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:=$old$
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
$old$;
  v_new:=$new$
          duration_seconds := GREATEST(
            0,
            EXTRACT(EPOCH FROM (trip_arrives_at-trip_departed_at))::numeric
              - COALESCE(trip_fuel_paused_seconds,0)
          );

          IF trip_status='refueling' AND trip_refueling_until IS NOT NULL THEN
            next_run_at:=trip_refueling_until;
          ELSE
            IF trip_fuel_cost>0 AND duration_seconds>0 THEN
              energy_until_event:=CASE
                WHEN trip_fuel_warning_at IS NULL
                  THEN GREATEST(0,ship_fuel-ship_max_fuel*0.10)
                ELSE GREATEST(0,ship_fuel)
              END;

              depletion_at:=trip_fuel_accounted_until
                + make_interval(secs => (
                    energy_until_event*duration_seconds/trip_fuel_cost
                  )::double precision);
            ELSE
              depletion_at:=trip_arrives_at;
            END IF;

            next_run_at:=LEAST(trip_arrives_at,depletion_at);
          END IF;
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'DUE_EVENT_SCHEDULE_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END
$migration$;

-- Manual mid-flight transfers cannot bypass the one-minute technical stop.
DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition:=pg_get_functiondef('private.transfer_liquid_tank_to_engine(uuid,numeric)'::regprocedure);
  v_old:=$old$
  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error', v_preparation.error_code);
  END IF;
$old$;
  v_new:=$new$
  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error', v_preparation.error_code);
  END IF;

  IF v_preparation.travel_type IN ('planetary','interplanetary') THEN
    RETURN jsonb_build_object('error','FUEL_TRANSFER_REQUIRES_REFUELING_STOP');
  END IF;
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'ENGINE_TRANSFER_GUARD_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END
$migration$;

COMMENT ON FUNCTION private.begin_ship_refueling(text,uuid,timestamptz) IS
  'Starts an automatic 60-second engine refueling stop at 10 percent reserve. Withdraws as much compatible liquid fuel from installed reserve tanks as the engine can accept.';
COMMENT ON FUNCTION private.complete_ship_refueling(text,uuid,timestamptz) IS
  'Completes a technical refueling stop and resumes the same route; it does not mark the ship as stranded.';
