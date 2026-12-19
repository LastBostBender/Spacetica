ALTER TABLE public.ship_interplanetary_travels
  DROP CONSTRAINT ship_interplanetary_travels_coordinate_check,
  DROP CONSTRAINT ship_interplanetary_travels_direction_check,
  DROP CONSTRAINT ship_interplanetary_travels_direction_reference;

ALTER TABLE public.ship_interplanetary_travels
  ADD CONSTRAINT ship_interplanetary_travels_coordinate_check
    CHECK (coordinate ~ '^[A-F]([1-9]|1[0-2])$'),
  ADD CONSTRAINT ship_interplanetary_travels_direction_check
    CHECK (direction IN ('outbound', 'relocating', 'returning')),
  ADD CONSTRAINT ship_interplanetary_travels_direction_reference
    CHECK (
      (direction IN ('outbound', 'relocating') AND return_of_trip_id IS NULL)
      OR (direction = 'returning' AND return_of_trip_id IS NOT NULL)
    );

ALTER TABLE public.ships
  DROP CONSTRAINT ships_local_zone_coordinate_check;

ALTER TABLE public.ships
  ADD CONSTRAINT ships_local_zone_coordinate_check
    CHECK (
      local_zone_coordinate IS NULL
      OR local_zone_coordinate ~ '^[A-F]([1-9]|1[0-2])$'
    );

CREATE OR REPLACE FUNCTION private.process_interplanetary_travel_ticks(
  p_player_id uuid DEFAULT NULL
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  tick_time timestamptz := clock_timestamp();
  active_trip record;
  current_ship public.ships%ROWTYPE;
  effective_until timestamptz;
  elapsed_seconds numeric;
  total_seconds numeric;
  total_fuel numeric;
  new_consumed numeric;
  fuel_delta numeric;
  progress numeric;
  stopped_at timestamptz;
  completed_count integer := 0;
BEGIN
  FOR active_trip IN
    SELECT t.*
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.completed_at IS NULL
      AND (p_player_id IS NULL OR s.player_id = p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t, s SKIP LOCKED
  LOOP
    SELECT * INTO current_ship
    FROM public.ships
    WHERE id = active_trip.ship_id
    FOR UPDATE;

    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    effective_until := LEAST(tick_time, active_trip.arrives_at);
    elapsed_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (effective_until - active_trip.fuel_accounted_until))::numeric
    );
    total_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (active_trip.arrives_at - active_trip.departed_at))::numeric
    );
    total_fuel := active_trip.fuel_cost;
    new_consumed := LEAST(
      total_fuel,
      active_trip.fuel_consumed
        + elapsed_seconds
          * active_trip.ship_speed
          / active_trip.orbital_time_unit_seconds
          * active_trip.fuel_per_distance
    );
    fuel_delta := GREATEST(0, new_consumed - active_trip.fuel_consumed);

    IF fuel_delta > current_ship.fuel THEN
      new_consumed := active_trip.fuel_consumed + current_ship.fuel;
      progress := CASE
        WHEN total_fuel > 0 THEN LEAST(1, new_consumed / total_fuel)
        ELSE 1
      END;
      stopped_at := active_trip.departed_at
        + make_interval(secs => (total_seconds * progress)::double precision);

      UPDATE public.ships
      SET fuel = 0,
          local_zone_side = CASE
            WHEN active_trip.direction = 'outbound' THEN active_trip.side
            ELSE local_zone_side
          END,
          local_zone_coordinate = CASE
            WHEN active_trip.direction = 'outbound' THEN active_trip.coordinate
            ELSE local_zone_coordinate
          END,
          local_zone_trip_id = CASE
            WHEN active_trip.direction = 'outbound' THEN active_trip.id
            ELSE local_zone_trip_id
          END
      WHERE id = active_trip.ship_id;

      UPDATE public.ship_interplanetary_travels
      SET fuel_consumed = new_consumed,
          fuel_accounted_until = stopped_at,
          completed_at = stopped_at,
          status = 'out_of_fuel'
      WHERE id = active_trip.id
        AND completed_at IS NULL;

      completed_count := completed_count + 1;
    ELSE
      UPDATE public.ships
      SET fuel = GREATEST(0, fuel - fuel_delta)
      WHERE id = active_trip.ship_id;

      UPDATE public.ship_interplanetary_travels
      SET fuel_consumed = new_consumed,
          fuel_accounted_until = effective_until
      WHERE id = active_trip.id
        AND completed_at IS NULL;

      IF effective_until >= active_trip.arrives_at
         OR new_consumed >= total_fuel THEN
        IF active_trip.direction = 'returning' THEN
          UPDATE public.ships
          SET local_zone_side = NULL,
              local_zone_coordinate = NULL,
              local_zone_trip_id = NULL,
              space_x = NULL,
              space_y = NULL
          WHERE id = active_trip.ship_id;
        ELSE
          UPDATE public.ships
          SET local_zone_side = active_trip.side,
              local_zone_coordinate = active_trip.coordinate,
              local_zone_trip_id = active_trip.id,
              space_x = NULL,
              space_y = NULL
          WHERE id = active_trip.ship_id;
        END IF;

        UPDATE public.ship_interplanetary_travels
        SET fuel_consumed = total_fuel,
            fuel_accounted_until = active_trip.arrives_at,
            completed_at = active_trip.arrives_at,
            status = 'arrived'
        WHERE id = active_trip.id
          AND completed_at IS NULL;

        completed_count := completed_count + 1;
      END IF;
    END IF;
  END LOOP;

  RETURN completed_count;
END;
$function$;

REVOKE ALL ON FUNCTION private.process_interplanetary_travel_ticks(uuid)
  FROM PUBLIC, anon, authenticated;

DROP FUNCTION IF EXISTS public.resolve_interplanetary_travel();
DROP FUNCTION IF EXISTS private.resolve_due_interplanetary_travels();

DROP FUNCTION IF EXISTS public.start_interplanetary_travel(text, text);
DROP FUNCTION IF EXISTS private.start_interplanetary_travel(text, text);

CREATE OR REPLACE FUNCTION private.start_interplanetary_travel(
  p_coordinate text
)
RETURNS public.ship_interplanetary_travels
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  current_player_id uuid := auth.uid();
  current_ship public.ships%ROWTYPE;
  current_system public.systems%ROWTYPE;
  travel_config public.planetary_travel_config%ROWTYPE;
  origin_body public.planets%ROWTYPE;
  reference_body public.planets%ROWTYPE;
  reference_planet_number smallint;
  target_side text;
  trip_direction text;
  cell_column integer;
  cell_row integer;
  origin_column integer;
  origin_row integer;
  lateral_steps integer;
  radial_steps integer;
  tier_steps integer;
  tier_percent smallint;
  elapsed_units double precision;
  origin_phase double precision;
  reference_phase double precision;
  origin_angle double precision;
  reference_angle double precision;
  origin_x double precision;
  origin_y double precision;
  reference_x double precision;
  reference_y double precision;
  reference_distance numeric(18,8);
  travel_distance numeric(18,8);
  travel_seconds double precision;
  projected_fuel numeric(18,8);
  departure_time timestamptz := clock_timestamp();
  arrival_time timestamptz;
  created_trip public.ship_interplanetary_travels%ROWTYPE;
BEGIN
  IF current_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  PERFORM private.process_interplanetary_travel_ticks(current_player_id);

  SELECT * INTO current_ship
  FROM public.ships
  WHERE player_id = current_player_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF p_coordinate IS NULL
     OR p_coordinate !~ '^[A-F]([1-9]|1[0-2])$' THEN
    RAISE EXCEPTION 'INVALID_INTERPLANETARY_COORDINATE' USING ERRCODE = '22023';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_planetary_travels
    WHERE ship_id = current_ship.id AND completed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'SHIP_ALREADY_IN_TRANSIT' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_interplanetary_travels
    WHERE ship_id = current_ship.id AND completed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'SHIP_ALREADY_IN_INTERPLANETARY_TRANSIT' USING ERRCODE = '55000';
  END IF;

  IF current_ship.local_zone_coordinate IS NULL THEN
    trip_direction := 'outbound';
    IF current_ship.local_zone_side IS NOT NULL
       OR current_ship.local_zone_trip_id IS NOT NULL
       OR current_ship.space_x IS NOT NULL
       OR current_ship.space_y IS NOT NULL THEN
      RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
    END IF;
  ELSE
    trip_direction := 'relocating';
    IF current_ship.local_zone_side IS NULL
       OR current_ship.local_zone_trip_id IS NULL THEN
      RAISE EXCEPTION 'INVALID_INTERPLANETARY_LOCATION' USING ERRCODE = '55000';
    END IF;
  END IF;

  IF current_ship.fuel <= 0 THEN
    RAISE EXCEPTION 'NO_FUEL_TO_MOVE' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO current_system
  FROM public.systems
  WHERE x = current_ship.x AND y = current_ship.y AND z = current_ship.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_SYSTEM_NOT_FOUND' USING ERRCODE = '23503';
  END IF;

  SELECT * INTO origin_body
  FROM public.planets
  WHERE system_x = current_ship.x AND system_y = current_ship.y
    AND system_z = current_ship.z AND planet_number = current_ship.planet_number;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_PLANET_NOT_FOUND' USING ERRCODE = '23503';
  END IF;

  cell_column := ascii(substr(p_coordinate, 1, 1)) - ascii('A') + 1;
  cell_row := substr(p_coordinate, 2)::integer;
  target_side := CASE WHEN cell_row <= 6 THEN 'inner' ELSE 'outer' END;

  IF trip_direction = 'relocating' THEN
    IF current_ship.local_zone_coordinate = p_coordinate THEN
      RAISE EXCEPTION 'DESTINATION_IS_CURRENT_COORDINATE' USING ERRCODE = '22023';
    END IF;

    origin_column := ascii(substr(current_ship.local_zone_coordinate, 1, 1)) - ascii('A') + 1;
    origin_row := substr(current_ship.local_zone_coordinate, 2)::integer;
    tier_steps := ABS(cell_column - origin_column) + ABS(cell_row - origin_row);
  ELSE
    lateral_steps := LEAST(ABS(cell_column - 3), ABS(cell_column - 4));
    radial_steps := LEAST(ABS(cell_row - 6), ABS(cell_row - 7));
    tier_steps := 1 + lateral_steps + radial_steps;
  END IF;

  tier_percent := CASE
    WHEN tier_steps <= 1 THEN 15
    WHEN tier_steps = 2 THEN 25
    WHEN tier_steps = 3 THEN 50
    ELSE 75
  END;

  IF target_side = 'inner' AND current_ship.planet_number > 1 THEN
    reference_planet_number := current_ship.planet_number - 1;
  ELSIF target_side = 'outer' AND current_ship.planet_number < current_system.planet_count THEN
    reference_planet_number := current_ship.planet_number + 1;
  ELSIF current_ship.planet_number = 1 THEN
    reference_planet_number := current_ship.planet_number + 1;
  ELSE
    reference_planet_number := current_ship.planet_number - 1;
  END IF;

  SELECT * INTO reference_body
  FROM public.planets
  WHERE system_x = current_ship.x AND system_y = current_ship.y
    AND system_z = current_ship.z AND planet_number = reference_planet_number;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'REFERENCE_PLANET_NOT_FOUND' USING ERRCODE = '23503';
  END IF;

  SELECT * INTO travel_config
  FROM public.planetary_travel_config
  WHERE singleton = true;

  IF NOT FOUND
     OR travel_config.orbital_time_unit_seconds IS NULL
     OR travel_config.ship_speed IS NULL
     OR travel_config.fuel_per_distance IS NULL
     OR travel_config.orbital_time_unit_seconds <= 0
     OR travel_config.ship_speed <= 0
     OR travel_config.fuel_per_distance <= 0 THEN
    RAISE EXCEPTION 'TRAVEL_RULES_NOT_CONFIGURED' USING ERRCODE = '55000';
  END IF;

  elapsed_units := GREATEST(
    0,
    EXTRACT(EPOCH FROM (departure_time - current_system.orbit_epoch))::double precision
      / travel_config.orbital_time_unit_seconds::double precision
  );

  origin_phase := origin_body.initial_phase::double precision
    + elapsed_units / power(origin_body.orbital_radius::double precision, 1.5);
  origin_phase := origin_phase - floor(origin_phase);
  reference_phase := reference_body.initial_phase::double precision
    + elapsed_units / power(reference_body.orbital_radius::double precision, 1.5);
  reference_phase := reference_phase - floor(reference_phase);

  origin_angle := 2 * pi() * origin_phase;
  reference_angle := 2 * pi() * reference_phase;
  origin_x := origin_body.orbital_radius::double precision * cos(origin_angle);
  origin_y := origin_body.orbital_radius::double precision * sin(origin_angle);
  reference_x := reference_body.orbital_radius::double precision * cos(reference_angle);
  reference_y := reference_body.orbital_radius::double precision * sin(reference_angle);

  reference_distance := round(
    sqrt(power(origin_x - reference_x, 2) + power(origin_y - reference_y, 2))::numeric,
    8
  );
  travel_distance := round(reference_distance * tier_percent / 100, 8);
  projected_fuel := round(travel_distance * travel_config.fuel_per_distance, 8);

  IF projected_fuel > current_ship.fuel THEN
    RAISE EXCEPTION 'INSUFFICIENT_FUEL' USING ERRCODE = '22023';
  END IF;

  travel_seconds := travel_distance::double precision
    / travel_config.ship_speed::double precision
    * travel_config.orbital_time_unit_seconds::double precision;
  arrival_time := departure_time + make_interval(secs => travel_seconds);

  INSERT INTO public.ship_interplanetary_travels (
    ship_id, system_x, system_y, system_z, origin_planet,
    side, coordinate, tier_percent, direction, reference_distance, distance,
    ship_speed, orbital_time_unit_seconds, fuel_per_distance, fuel_cost,
    fuel_consumed, fuel_accounted_until, departed_at, arrives_at, status
  )
  VALUES (
    current_ship.id, current_ship.x, current_ship.y, current_ship.z, current_ship.planet_number,
    target_side, p_coordinate, tier_percent, trip_direction, reference_distance, travel_distance,
    travel_config.ship_speed, travel_config.orbital_time_unit_seconds,
    travel_config.fuel_per_distance, projected_fuel, 0, departure_time,
    departure_time, arrival_time, 'in_transit'
  )
  RETURNING * INTO created_trip;

  RETURN created_trip;
END;
$function$;

REVOKE ALL ON FUNCTION private.start_interplanetary_travel(text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.start_interplanetary_travel(text)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.start_interplanetary_travel(
  p_coordinate text
)
RETURNS public.ship_interplanetary_travels
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.start_interplanetary_travel(p_coordinate);
$function$;

REVOKE ALL ON FUNCTION public.start_interplanetary_travel(text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_interplanetary_travel(text)
  TO authenticated;

CREATE OR REPLACE FUNCTION private.start_interplanetary_return()
RETURNS public.ship_interplanetary_travels
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  current_player_id uuid := auth.uid();
  current_ship public.ships%ROWTYPE;
  current_system public.systems%ROWTYPE;
  travel_config public.planetary_travel_config%ROWTYPE;
  origin_body public.planets%ROWTYPE;
  reference_body public.planets%ROWTYPE;
  reference_planet_number smallint;
  cell_column integer;
  cell_row integer;
  lateral_steps integer;
  radial_steps integer;
  tier_steps integer;
  tier_percent smallint;
  elapsed_units double precision;
  origin_phase double precision;
  reference_phase double precision;
  origin_angle double precision;
  reference_angle double precision;
  origin_x double precision;
  origin_y double precision;
  reference_x double precision;
  reference_y double precision;
  reference_distance numeric(18,8);
  travel_distance numeric(18,8);
  travel_seconds double precision;
  projected_fuel numeric(18,8);
  departure_time timestamptz := clock_timestamp();
  arrival_time timestamptz;
  created_trip public.ship_interplanetary_travels%ROWTYPE;
BEGIN
  IF current_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  PERFORM private.process_interplanetary_travel_ticks(current_player_id);

  SELECT * INTO current_ship
  FROM public.ships
  WHERE player_id = current_player_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_planetary_travels
    WHERE ship_id = current_ship.id AND completed_at IS NULL
  ) OR EXISTS (
    SELECT 1 FROM public.ship_interplanetary_travels
    WHERE ship_id = current_ship.id AND completed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'SHIP_ALREADY_IN_TRANSIT' USING ERRCODE = '55000';
  END IF;

  IF current_ship.local_zone_trip_id IS NULL
     OR current_ship.local_zone_side IS NULL
     OR current_ship.local_zone_coordinate IS NULL THEN
    RAISE EXCEPTION 'SHIP_NOT_IN_INTERPLANETARY_SPACE' USING ERRCODE = '55000';
  END IF;

  IF current_ship.fuel <= 0 THEN
    RAISE EXCEPTION 'NO_FUEL_TO_MOVE' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO current_system
  FROM public.systems
  WHERE x = current_ship.x AND y = current_ship.y AND z = current_ship.z;

  SELECT * INTO origin_body
  FROM public.planets
  WHERE system_x = current_ship.x AND system_y = current_ship.y
    AND system_z = current_ship.z AND planet_number = current_ship.planet_number;

  IF current_ship.local_zone_side = 'inner'
     AND current_ship.planet_number > 1 THEN
    reference_planet_number := current_ship.planet_number - 1;
  ELSIF current_ship.local_zone_side = 'outer'
     AND current_ship.planet_number < current_system.planet_count THEN
    reference_planet_number := current_ship.planet_number + 1;
  ELSIF current_ship.planet_number = 1 THEN
    reference_planet_number := current_ship.planet_number + 1;
  ELSE
    reference_planet_number := current_ship.planet_number - 1;
  END IF;

  SELECT * INTO reference_body
  FROM public.planets
  WHERE system_x = current_ship.x AND system_y = current_ship.y
    AND system_z = current_ship.z AND planet_number = reference_planet_number;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'REFERENCE_PLANET_NOT_FOUND' USING ERRCODE = '23503';
  END IF;

  SELECT * INTO travel_config
  FROM public.planetary_travel_config
  WHERE singleton = true;

  IF NOT FOUND
     OR travel_config.orbital_time_unit_seconds IS NULL
     OR travel_config.ship_speed IS NULL
     OR travel_config.fuel_per_distance IS NULL
     OR travel_config.orbital_time_unit_seconds <= 0
     OR travel_config.ship_speed <= 0
     OR travel_config.fuel_per_distance <= 0 THEN
    RAISE EXCEPTION 'TRAVEL_RULES_NOT_CONFIGURED' USING ERRCODE = '55000';
  END IF;

  cell_column := ascii(substr(current_ship.local_zone_coordinate, 1, 1)) - ascii('A') + 1;
  cell_row := substr(current_ship.local_zone_coordinate, 2)::integer;
  lateral_steps := LEAST(ABS(cell_column - 3), ABS(cell_column - 4));
  radial_steps := LEAST(ABS(cell_row - 6), ABS(cell_row - 7));
  tier_steps := 1 + lateral_steps + radial_steps;
  tier_percent := CASE
    WHEN tier_steps <= 1 THEN 15
    WHEN tier_steps = 2 THEN 25
    WHEN tier_steps = 3 THEN 50
    ELSE 75
  END;

  elapsed_units := GREATEST(
    0,
    EXTRACT(EPOCH FROM (departure_time - current_system.orbit_epoch))::double precision
      / travel_config.orbital_time_unit_seconds::double precision
  );

  origin_phase := origin_body.initial_phase::double precision
    + elapsed_units / power(origin_body.orbital_radius::double precision, 1.5);
  origin_phase := origin_phase - floor(origin_phase);
  reference_phase := reference_body.initial_phase::double precision
    + elapsed_units / power(reference_body.orbital_radius::double precision, 1.5);
  reference_phase := reference_phase - floor(reference_phase);

  origin_angle := 2 * pi() * origin_phase;
  reference_angle := 2 * pi() * reference_phase;
  origin_x := origin_body.orbital_radius::double precision * cos(origin_angle);
  origin_y := origin_body.orbital_radius::double precision * sin(origin_angle);
  reference_x := reference_body.orbital_radius::double precision * cos(reference_angle);
  reference_y := reference_body.orbital_radius::double precision * sin(reference_angle);

  reference_distance := round(
    sqrt(power(origin_x - reference_x, 2) + power(origin_y - reference_y, 2))::numeric,
    8
  );
  travel_distance := round(reference_distance * tier_percent / 100, 8);
  projected_fuel := round(travel_distance * travel_config.fuel_per_distance, 8);

  IF projected_fuel > current_ship.fuel THEN
    RAISE EXCEPTION 'INSUFFICIENT_FUEL' USING ERRCODE = '22023';
  END IF;

  travel_seconds := travel_distance::double precision
    / travel_config.ship_speed::double precision
    * travel_config.orbital_time_unit_seconds::double precision;
  arrival_time := departure_time + make_interval(secs => travel_seconds);

  INSERT INTO public.ship_interplanetary_travels (
    ship_id, system_x, system_y, system_z, origin_planet,
    side, coordinate, tier_percent, direction, return_of_trip_id,
    reference_distance, distance, ship_speed, orbital_time_unit_seconds,
    fuel_per_distance, fuel_cost, fuel_consumed, fuel_accounted_until,
    departed_at, arrives_at, status
  )
  VALUES (
    current_ship.id, current_ship.x, current_ship.y, current_ship.z,
    current_ship.planet_number, current_ship.local_zone_side,
    current_ship.local_zone_coordinate, tier_percent, 'returning',
    current_ship.local_zone_trip_id, reference_distance, travel_distance,
    travel_config.ship_speed, travel_config.orbital_time_unit_seconds,
    travel_config.fuel_per_distance, projected_fuel, 0, departure_time,
    departure_time, arrival_time, 'in_transit'
  )
  RETURNING * INTO created_trip;

  RETURN created_trip;
END;
$function$;

REVOKE ALL ON FUNCTION private.start_interplanetary_return()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.start_interplanetary_return()
  TO authenticated;

CREATE OR REPLACE FUNCTION public.start_interplanetary_return()
RETURNS public.ship_interplanetary_travels
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.start_interplanetary_return();
$function$;

REVOKE ALL ON FUNCTION public.start_interplanetary_return()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_interplanetary_return()
  TO authenticated;
