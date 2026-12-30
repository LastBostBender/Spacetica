-- Preserve the origin of a local interplanetary cell when a planetary flight is
-- stopped manually. This is a normal navigation state, not a rescue state.

ALTER TABLE public.ships
  ADD COLUMN local_zone_planetary_trip_id uuid
    REFERENCES public.ship_planetary_travels(id) ON DELETE RESTRICT;

ALTER TABLE public.ship_interplanetary_travels
  ADD COLUMN return_of_planetary_trip_id uuid
    REFERENCES public.ship_planetary_travels(id) ON DELETE RESTRICT;

ALTER TABLE public.ships
  DROP CONSTRAINT ships_local_zone_state_check,
  ADD CONSTRAINT ships_local_zone_state_check CHECK (
    (
      local_zone_side IS NULL
      AND local_zone_coordinate IS NULL
      AND local_zone_trip_id IS NULL
      AND local_zone_planetary_trip_id IS NULL
    )
    OR
    (
      local_zone_side IS NOT NULL
      AND local_zone_coordinate IS NOT NULL
      AND num_nonnulls(local_zone_trip_id, local_zone_planetary_trip_id) = 1
    )
  );

ALTER TABLE public.ship_interplanetary_travels
  DROP CONSTRAINT ship_interplanetary_travels_direction_reference,
  ADD CONSTRAINT ship_interplanetary_travels_direction_reference CHECK (
    (
      direction IN ('outbound', 'relocating')
      AND return_of_trip_id IS NULL
      AND return_of_planetary_trip_id IS NULL
    )
    OR
    (
      direction = 'returning'
      AND num_nonnulls(return_of_trip_id, return_of_planetary_trip_id) = 1
    )
  );

COMMENT ON COLUMN public.ships.local_zone_planetary_trip_id IS
  'Planetary trip that produced the current local interplanetary coordinate when manually stopped in flight.';
COMMENT ON COLUMN public.ship_interplanetary_travels.return_of_planetary_trip_id IS
  'Planetary trip that produced the local interplanetary coordinate from which this return leg began.';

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
  coordinate_start_x numeric;
  coordinate_start_y numeric;
  coordinate_progress numeric;
  coordinate_origin_planet smallint;
  stopped_x numeric;
  stopped_y numeric;
  reference_planet_number smallint;
  zone_side text;
  zone_coordinate text;
  stopped_trip public.ship_planetary_travels%ROWTYPE;
BEGIN
  IF current_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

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
    SELECT 1 FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = current_ship.id AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = current_ship.id AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  PERFORM private.process_planetary_travel_ticks(current_player_id);

  SELECT * INTO active_trip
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
     AND active_trip.refueling_reference_planet_number IS NOT NULL
     AND progress >= active_trip.refueling_progress
     AND active_trip.refueling_progress < 1 THEN
    segment_progress := LEAST(
      1,
      GREATEST(
        0,
        (progress - active_trip.refueling_progress) / (1 - active_trip.refueling_progress)
      )
    );
    coordinate_start_x := active_trip.refueling_position_x;
    coordinate_start_y := active_trip.refueling_position_y;
    coordinate_progress := segment_progress;
    coordinate_origin_planet := active_trip.refueling_reference_planet_number;
    stopped_x := coordinate_start_x
      + coordinate_progress * (active_trip.route_end_x - coordinate_start_x);
    stopped_y := coordinate_start_y
      + coordinate_progress * (active_trip.route_end_y - coordinate_start_y);
  ELSE
    coordinate_start_x := active_trip.route_start_x;
    coordinate_start_y := active_trip.route_start_y;
    coordinate_progress := progress;
    coordinate_origin_planet := active_trip.origin_planet;
    stopped_x := coordinate_start_x
      + coordinate_progress * (active_trip.route_end_x - coordinate_start_x);
    stopped_y := coordinate_start_y
      + coordinate_progress * (active_trip.route_end_y - coordinate_start_y);
  END IF;

  SELECT c.reference_planet_number, c.side, c.coordinate
  INTO reference_planet_number, zone_side, zone_coordinate
  FROM private.get_planetary_rescue_coordinate(
    active_trip.system_x,
    active_trip.system_y,
    active_trip.system_z,
    coordinate_origin_planet,
    active_trip.destination_planet,
    coordinate_start_x,
    coordinate_start_y,
    active_trip.route_end_x,
    active_trip.route_end_y,
    coordinate_progress,
    stop_time,
    active_trip.orbital_time_unit_seconds
  ) AS c;

  UPDATE public.ships
  SET planet_number = reference_planet_number,
      space_x = NULL,
      space_y = NULL,
      local_zone_side = zone_side,
      local_zone_coordinate = zone_coordinate,
      local_zone_trip_id = NULL,
      local_zone_planetary_trip_id = active_trip.id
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
  RETURN private.stop_planetary_travel();
END;
$function$;

-- Permit return legs from either kind of persisted local-space origin.
DO $patch_return_function$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.start_interplanetary_return()'::regprocedure);

  v_old := $old$  IF current_ship.local_zone_trip_id IS NULL
     OR current_ship.local_zone_side IS NULL
     OR current_ship.local_zone_coordinate IS NULL THEN$old$;
  v_new := $new$  IF num_nonnulls(
       current_ship.local_zone_trip_id,
       current_ship.local_zone_planetary_trip_id
     ) <> 1
     OR current_ship.local_zone_side IS NULL
     OR current_ship.local_zone_coordinate IS NULL THEN$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'RETURN_LOCATION_GUARD_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$    ship_id, system_x, system_y, system_z, origin_planet,
    side, coordinate, tier_percent, direction, return_of_trip_id,
    reference_distance, distance, ship_speed, orbital_time_unit_seconds,$old$;
  v_new := $new$    ship_id, system_x, system_y, system_z, origin_planet,
    side, coordinate, tier_percent, direction, return_of_trip_id,
    return_of_planetary_trip_id, reference_distance, distance, ship_speed, orbital_time_unit_seconds,$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'RETURN_INSERT_COLUMNS_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$    current_ship.local_zone_coordinate, tier_percent, 'returning',
    current_ship.local_zone_trip_id, reference_distance, travel_distance,$old$;
  v_new := $new$    current_ship.local_zone_coordinate, tier_percent, 'returning',
    current_ship.local_zone_trip_id, current_ship.local_zone_planetary_trip_id,
    reference_distance, travel_distance,$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'RETURN_INSERT_VALUES_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  EXECUTE v_definition;
END;
$patch_return_function$;

-- A local cell can be used for relocation regardless of which trip created it.
DO $patch_relocation_function$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.start_interplanetary_travel(text)'::regprocedure);
  v_old := $old$    IF current_ship.local_zone_side IS NULL
       OR current_ship.local_zone_trip_id IS NULL THEN$old$;
  v_new := $new$    IF current_ship.local_zone_side IS NULL
       OR num_nonnulls(
         current_ship.local_zone_trip_id,
         current_ship.local_zone_planetary_trip_id
       ) <> 1 THEN$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'RELOCATION_LOCATION_GUARD_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END;
$patch_relocation_function$;

-- Once an interplanetary movement starts, the new interplanetary trip becomes
-- the location's origin; clear the planetary provenance on every transition.
DO $patch_interplanetary_processor$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.process_interplanetary_travel_ticks(uuid)'::regprocedure);

  v_old := $old$      UPDATE public.ships
      SET fuel = 0,
          local_zone_side = rescue_side,
          local_zone_coordinate = rescue_coordinate,
          local_zone_trip_id = active_trip.id$old$;
  v_new := $new$      UPDATE public.ships
      SET fuel = 0,
          local_zone_side = rescue_side,
          local_zone_coordinate = rescue_coordinate,
          local_zone_trip_id = active_trip.id,
          local_zone_planetary_trip_id = NULL$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'INTERPLANETARY_DRIFT_UPDATE_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$          SET local_zone_side = NULL,
              local_zone_coordinate = NULL,
              local_zone_trip_id = NULL,
              space_x = NULL,$old$;
  v_new := $new$          SET local_zone_side = NULL,
              local_zone_coordinate = NULL,
              local_zone_trip_id = NULL,
              local_zone_planetary_trip_id = NULL,
              space_x = NULL,$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'INTERPLANETARY_RETURN_CLEAR_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$          SET local_zone_side = active_trip.side,
              local_zone_coordinate = active_trip.coordinate,
              local_zone_trip_id = active_trip.id,
              space_x = NULL,$old$;
  v_new := $new$          SET local_zone_side = active_trip.side,
              local_zone_coordinate = active_trip.coordinate,
              local_zone_trip_id = active_trip.id,
              local_zone_planetary_trip_id = NULL,
              space_x = NULL,$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'INTERPLANETARY_ARRIVAL_UPDATE_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  EXECUTE v_definition;
END;
$patch_interplanetary_processor$;

CREATE OR REPLACE FUNCTION private.market_ship_is_docked(p_ship_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM public.ships AS s
    WHERE s.id = p_ship_id
      AND s.space_x IS NULL AND s.space_y IS NULL
      AND s.local_zone_trip_id IS NULL
      AND s.local_zone_planetary_trip_id IS NULL
      AND s.local_zone_side IS NULL
      AND s.local_zone_coordinate IS NULL
      AND NOT EXISTS (
        SELECT 1 FROM public.ship_planetary_travels AS t
        WHERE t.ship_id = s.id AND t.completed_at IS NULL
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels AS t
        WHERE t.ship_id = s.id AND t.completed_at IS NULL
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.interstellar_carrier_reservations AS r
        WHERE r.ship_id = s.id AND r.status IN ('boarded', 'in_transit')
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.interstellar_carrier_walkup_queue AS q
        WHERE q.ship_id = s.id AND q.status = 'waiting'
      )
  );
$function$;

CREATE OR REPLACE FUNCTION private.prevent_planetary_travel_from_local_space()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.ships AS s
    WHERE s.id = NEW.ship_id
      AND (
        s.local_zone_side IS NOT NULL
        OR s.local_zone_trip_id IS NOT NULL
        OR s.local_zone_planetary_trip_id IS NOT NULL
      )
  ) OR EXISTS (
    SELECT 1 FROM public.ship_interplanetary_travels AS t
    WHERE t.ship_id = NEW.ship_id AND t.completed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERPLANETARY_SPACE' USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.stop_planetary_travel() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.market_ship_is_docked(uuid) FROM PUBLIC, anon, authenticated;
