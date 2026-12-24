
CREATE OR REPLACE FUNCTION private.stop_planetary_travel()
RETURNS public.ship_planetary_travels
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  current_player_id uuid := auth.uid();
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
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  -- Lock in the same order as the scheduled travel processor: trip, then ship.
  -- The public wrapper must not pre-lock the ship before this function runs.
  SELECT t.*
  INTO active_trip
  FROM public.ship_planetary_travels AS t
  JOIN public.ships AS s ON s.id = t.ship_id
  WHERE s.player_id = current_player_id
    AND t.completed_at IS NULL
  ORDER BY t.departed_at DESC
  LIMIT 1
  FOR UPDATE OF t;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NO_ACTIVE_TRIP' USING ERRCODE = '55000';
  END IF;

  SELECT *
  INTO current_ship
  FROM public.ships
  WHERE id = active_trip.ship_id
    AND player_id = current_player_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = current_ship.id
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = current_ship.id
      AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  -- Reconcile fuel only after both locks are held in the canonical order.
  -- This also closes the small accounting gap between the last scheduled tick
  -- and the user's stop request.
  PERFORM private.process_planetary_travel_ticks(current_player_id);

  SELECT *
  INTO active_trip
  FROM public.ship_planetary_travels
  WHERE id = active_trip.id
  FOR UPDATE;

  IF active_trip.completed_at IS NOT NULL THEN
    RETURN active_trip;
  END IF;

  IF active_trip.status = 'out_of_fuel' THEN
    RETURN active_trip;
  END IF;

  IF active_trip.status = 'refueling' THEN
    RAISE EXCEPTION 'REFUELING_STOP_IN_PROGRESS' USING ERRCODE = '55000';
  END IF;

  stop_time := LEAST(active_trip.fuel_accounted_until, active_trip.arrives_at);

  PERFORM set_config('spacetica.game_event_as_of', stop_time::text, true);
  PERFORM private.process_food_consumption_ticks(current_player_id);
  PERFORM private.process_water_consumption_ticks(current_player_id);
  PERFORM set_config('spacetica.game_event_as_of', '', true);

  total_seconds := GREATEST(
    0,
    EXTRACT(EPOCH FROM (active_trip.arrives_at - active_trip.departed_at))::numeric
      - COALESCE(active_trip.fuel_paused_seconds, 0)
  );
  elapsed_seconds := GREATEST(
    0,
    EXTRACT(EPOCH FROM (stop_time - active_trip.departed_at))::numeric
      - COALESCE(active_trip.fuel_paused_seconds, 0)
  );
  progress := CASE
    WHEN total_seconds > 0 THEN LEAST(1, elapsed_seconds / total_seconds)
    ELSE 1
  END;

  IF progress >= 1 THEN
    RAISE EXCEPTION 'TRIP_ALREADY_ARRIVED' USING ERRCODE = '55000';
  END IF;

  IF active_trip.refueling_progress IS NOT NULL
     AND active_trip.refueling_position_x IS NOT NULL
     AND active_trip.refueling_position_y IS NOT NULL
     AND progress >= active_trip.refueling_progress
     AND active_trip.refueling_progress < 1 THEN
    segment_progress := LEAST(
      1,
      GREATEST(
        0,
        (progress - active_trip.refueling_progress) / (1 - active_trip.refueling_progress)
      )
    );
    stopped_x := active_trip.refueling_position_x
      + segment_progress * (active_trip.route_end_x - active_trip.refueling_position_x);
    stopped_y := active_trip.refueling_position_y
      + segment_progress * (active_trip.route_end_y - active_trip.refueling_position_y);
  ELSE
    stopped_x := active_trip.route_start_x
      + progress * (active_trip.route_end_x - active_trip.route_start_x);
    stopped_y := active_trip.route_start_y
      + progress * (active_trip.route_end_y - active_trip.route_start_y);
  END IF;

  -- A stopped planetary flight remains in open space. Do not change
  -- planet_number or clear the persisted orbital coordinates.
  UPDATE public.ships
  SET space_x = round(stopped_x, 8),
      space_y = round(stopped_y, 8)
  WHERE id = current_ship.id;

  UPDATE public.ship_planetary_travels
  SET completed_at = stop_time,
      fuel_accounted_until = stop_time,
      status = 'stopped',
      refueling_started_at = NULL,
      refueling_until = NULL
  WHERE id = active_trip.id
  RETURNING * INTO stopped_trip;

  RETURN stopped_trip;
END;
$function$;

CREATE OR REPLACE FUNCTION public.stop_planetary_travel()
RETURNS public.ship_planetary_travels
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  -- Ownership, carrier restrictions, and locking are handled inside the
  -- private routine using the trip -> ship lock order.
  RETURN private.stop_planetary_travel();
END;
$function$;
