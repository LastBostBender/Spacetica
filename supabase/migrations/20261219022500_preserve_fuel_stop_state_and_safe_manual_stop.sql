
CREATE OR REPLACE FUNCTION private.complete_ship_refueling(
  p_travel_type text,
  p_trip_id uuid,
  p_completed_at timestamptz DEFAULT clock_timestamp()
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE;
  v_session private.ship_refueling_sessions%ROWTYPE;
  v_trip_status text;
  v_trip_completed_at timestamptz;
BEGIN
  IF p_travel_type NOT IN ('planetary','interplanetary') OR p_trip_id IS NULL THEN
    RAISE EXCEPTION 'INVALID_REFUELING_TRIP' USING ERRCODE='22023';
  END IF;

  IF p_travel_type='planetary' THEN
    SELECT s.* INTO v_ship
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.id=p_trip_id
    FOR UPDATE OF t,s;

    SELECT t.status,t.completed_at
    INTO v_trip_status,v_trip_completed_at
    FROM public.ship_planetary_travels AS t
    WHERE t.id=p_trip_id;
  ELSE
    SELECT s.* INTO v_ship
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.id=p_trip_id
    FOR UPDATE OF t,s;

    SELECT t.status,t.completed_at
    INTO v_trip_status,v_trip_completed_at
    FROM public.ship_interplanetary_travels AS t
    WHERE t.id=p_trip_id;
  END IF;

  IF NOT FOUND OR v_trip_completed_at IS NOT NULL OR v_trip_status<>'refueling' THEN
    RETURN false;
  END IF;

  SELECT * INTO v_session
  FROM private.ship_refueling_sessions
  WHERE travel_type=p_travel_type
    AND travel_id=p_trip_id
    AND completed_at IS NULL
  ORDER BY started_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND OR v_session.completes_at>p_completed_at THEN
    RETURN false;
  END IF;

  UPDATE public.ships
  SET fuel=LEAST(max_fuel,fuel+v_session.fuel_units_added)
  WHERE id=v_ship.id;

  UPDATE private.ship_refueling_sessions
  SET completed_at=v_session.completes_at
  WHERE id=v_session.id;

  IF p_travel_type='planetary' THEN
    UPDATE public.ship_planetary_travels
    SET status='in_transit',
        refueling_started_at=NULL,
        refueling_until=NULL,
        fuel_accounted_until=GREATEST(fuel_accounted_until,v_session.completes_at),
        fuel_warning_at=CASE
          WHEN v_ship.fuel+v_session.fuel_units_added > v_ship.max_fuel*0.10
            THEN NULL
          ELSE fuel_warning_at
        END
    WHERE id=p_trip_id AND completed_at IS NULL;
  ELSE
    UPDATE public.ship_interplanetary_travels
    SET status='in_transit',
        refueling_started_at=NULL,
        refueling_until=NULL,
        fuel_accounted_until=GREATEST(fuel_accounted_until,v_session.completes_at),
        fuel_warning_at=CASE
          WHEN v_ship.fuel+v_session.fuel_units_added > v_ship.max_fuel*0.10
            THEN NULL
          ELSE fuel_warning_at
        END
    WHERE id=p_trip_id AND completed_at IS NULL;
  END IF;

  PERFORM private.reschedule_ship_travel_tick(p_trip_id,p_travel_type);
  RETURN true;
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
  segment_progress numeric;
  stopped_x numeric;
  stopped_y numeric;
  stopped_trip public.ship_planetary_travels%ROWTYPE;
BEGIN
  IF current_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501';
  END IF;

  PERFORM private.process_planetary_travel_ticks(current_player_id);

  SELECT * INTO current_ship
  FROM public.ships
  WHERE player_id=current_player_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT * INTO active_trip
  FROM public.ship_planetary_travels
  WHERE ship_id=current_ship.id AND completed_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NO_ACTIVE_TRIP' USING ERRCODE='55000';
  END IF;

  IF active_trip.status='refueling' THEN
    RAISE EXCEPTION 'REFUELING_STOP_IN_PROGRESS' USING ERRCODE='55000';
  END IF;

  stop_time:=LEAST(active_trip.fuel_accounted_until,active_trip.arrives_at);

  PERFORM set_config('spacetica.game_event_as_of',stop_time::text,true);
  PERFORM private.process_food_consumption_ticks(current_player_id);
  PERFORM private.process_water_consumption_ticks(current_player_id);
  PERFORM set_config('spacetica.game_event_as_of','',true);

  total_seconds:=GREATEST(
    0,
    EXTRACT(EPOCH FROM (active_trip.arrives_at-active_trip.departed_at))::numeric
      - COALESCE(active_trip.fuel_paused_seconds,0)
  );
  elapsed_seconds:=GREATEST(
    0,
    EXTRACT(EPOCH FROM (stop_time-active_trip.departed_at))::numeric
      - COALESCE(active_trip.fuel_paused_seconds,0)
  );
  progress:=CASE
    WHEN total_seconds>0 THEN LEAST(1,elapsed_seconds/total_seconds)
    ELSE 1
  END;

  IF progress>=1 THEN
    RAISE EXCEPTION 'TRIP_ALREADY_ARRIVED' USING ERRCODE='55000';
  END IF;

  IF active_trip.refueling_progress IS NOT NULL
     AND active_trip.refueling_position_x IS NOT NULL
     AND active_trip.refueling_position_y IS NOT NULL
     AND progress>=active_trip.refueling_progress
     AND active_trip.refueling_progress<1 THEN
    segment_progress:=LEAST(
      1,
      GREATEST(
        0,
        (progress-active_trip.refueling_progress)/(1-active_trip.refueling_progress)
      )
    );
    stopped_x:=active_trip.refueling_position_x
      + segment_progress*(active_trip.route_end_x-active_trip.refueling_position_x);
    stopped_y:=active_trip.refueling_position_y
      + segment_progress*(active_trip.route_end_y-active_trip.refueling_position_y);
  ELSE
    stopped_x:=active_trip.route_start_x
      + progress*(active_trip.route_end_x-active_trip.route_start_x);
    stopped_y:=active_trip.route_start_y
      + progress*(active_trip.route_end_y-active_trip.route_start_y);
  END IF;

  UPDATE public.ships
  SET space_x=round(stopped_x,8),space_y=round(stopped_y,8)
  WHERE id=current_ship.id;

  UPDATE public.ship_planetary_travels
  SET completed_at=stop_time,
      fuel_accounted_until=stop_time,
      status='stopped',
      refueling_started_at=NULL,
      refueling_until=NULL
  WHERE id=active_trip.id
  RETURNING * INTO stopped_trip;

  RETURN stopped_trip;
END;
$function$;

REVOKE ALL ON FUNCTION private.complete_ship_refueling(text,uuid,timestamptz) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.stop_planetary_travel() FROM PUBLIC,anon,authenticated;
