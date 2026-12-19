-- A ship stopped in open space may choose its last docked planet again.
-- origin_planet is then a reference planet, not the actual route start.
ALTER TABLE public.ship_planetary_travels
  ADD COLUMN origin_was_in_space boolean NOT NULL DEFAULT false;

ALTER TABLE public.ship_planetary_travels
  DROP CONSTRAINT ship_planetary_travels_different_planets,
  ADD CONSTRAINT ship_planetary_travels_different_planets
    CHECK (origin_planet <> destination_planet OR origin_was_in_space);

CREATE OR REPLACE FUNCTION private.start_planetary_travel(p_destination_planet smallint)
RETURNS public.ship_planetary_travels
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  current_player_id uuid := auth.uid();
  current_ship public.ships%ROWTYPE;
  travel_config public.planetary_travel_config%ROWTYPE;
  current_system public.systems%ROWTYPE;
  origin_body public.planets%ROWTYPE;
  destination_body public.planets%ROWTYPE;
  elapsed_units double precision;
  destination_phase double precision;
  arrival_phase double precision;
  destination_angle double precision;
  route_start_x double precision;
  route_start_y double precision;
  route_end_x double precision;
  route_end_y double precision;
  destination_departure_x double precision;
  destination_departure_y double precision;
  orbital_distance double precision;
  travel_seconds double precision;
  projected_fuel numeric;
  origin_was_in_space boolean;
  departure_time timestamptz := clock_timestamp();
  arrival_time timestamptz;
  created_travel public.ship_planetary_travels%ROWTYPE;
BEGIN
  IF current_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  PERFORM private.process_planetary_travel_ticks(current_player_id);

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
  ) THEN
    RAISE EXCEPTION 'SHIP_ALREADY_IN_TRANSIT' USING ERRCODE = '55000';
  END IF;

  IF current_ship.fuel <= 0 THEN
    RAISE EXCEPTION 'NO_FUEL_TO_MOVE' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO travel_config
  FROM public.planetary_travel_config
  WHERE singleton = true;

  IF NOT FOUND
     OR travel_config.orbital_time_unit_seconds IS NULL
     OR travel_config.ship_speed IS NULL
     OR travel_config.fuel_per_distance IS NULL THEN
    RAISE EXCEPTION 'TRAVEL_RULES_NOT_CONFIGURED' USING ERRCODE = '55000';
  END IF;

  SELECT * INTO current_system
  FROM public.systems
  WHERE x = current_ship.x AND y = current_ship.y AND z = current_ship.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_SYSTEM_NOT_FOUND' USING ERRCODE = '23503';
  END IF;

  SELECT * INTO destination_body
  FROM public.planets
  WHERE system_x = current_ship.x AND system_y = current_ship.y
    AND system_z = current_ship.z AND planet_number = p_destination_planet;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'DESTINATION_NOT_FOUND' USING ERRCODE = '22023';
  END IF;

  origin_was_in_space :=
    current_ship.space_x IS NOT NULL AND current_ship.space_y IS NOT NULL;

  IF NOT origin_was_in_space
     AND p_destination_planet = current_ship.planet_number THEN
    RAISE EXCEPTION 'DESTINATION_IS_CURRENT_PLANET' USING ERRCODE = '22023';
  END IF;

  elapsed_units := GREATEST(
    0,
    EXTRACT(EPOCH FROM (departure_time - current_system.orbit_epoch))::double precision
      / travel_config.orbital_time_unit_seconds::double precision
  );

  IF origin_was_in_space THEN
    route_start_x := current_ship.space_x::double precision;
    route_start_y := current_ship.space_y::double precision;
  ELSE
    SELECT * INTO origin_body
    FROM public.planets
    WHERE system_x = current_ship.x AND system_y = current_ship.y
      AND system_z = current_ship.z AND planet_number = current_ship.planet_number;

    route_start_x := origin_body.orbital_radius::double precision
      * cos(2 * pi() * (
        origin_body.initial_phase::double precision
          + elapsed_units / power(origin_body.orbital_radius::double precision, 1.5)
      ));
    route_start_y := origin_body.orbital_radius::double precision
      * sin(2 * pi() * (
        origin_body.initial_phase::double precision
          + elapsed_units / power(origin_body.orbital_radius::double precision, 1.5)
      ));
  END IF;

  destination_phase :=
    destination_body.initial_phase::double precision
      + elapsed_units / power(destination_body.orbital_radius::double precision, 1.5);
  destination_phase := destination_phase - floor(destination_phase);
  destination_angle := 2 * pi() * destination_phase;
  destination_departure_x :=
    destination_body.orbital_radius::double precision * cos(destination_angle);
  destination_departure_y :=
    destination_body.orbital_radius::double precision * sin(destination_angle);

  orbital_distance := round(
    sqrt(
      power(route_start_x - destination_departure_x, 2)
      + power(route_start_y - destination_departure_y, 2)
    )::numeric,
    8
  )::double precision;

  travel_seconds := orbital_distance
    / travel_config.ship_speed::double precision
    * travel_config.orbital_time_unit_seconds::double precision;
  arrival_time := departure_time + make_interval(secs => travel_seconds);
  projected_fuel := orbital_distance * travel_config.fuel_per_distance::double precision;

  arrival_phase :=
    destination_body.initial_phase::double precision
      + (elapsed_units + travel_seconds
          / travel_config.orbital_time_unit_seconds::double precision)
        / power(destination_body.orbital_radius::double precision, 1.5);
  arrival_phase := arrival_phase - floor(arrival_phase);
  destination_angle := 2 * pi() * arrival_phase;
  route_end_x :=
    destination_body.orbital_radius::double precision * cos(destination_angle);
  route_end_y :=
    destination_body.orbital_radius::double precision * sin(destination_angle);

  INSERT INTO public.ship_planetary_travels (
    ship_id, system_x, system_y, system_z,
    origin_planet, destination_planet, origin_was_in_space,
    distance, ship_speed, orbital_time_unit_seconds, fuel_cost,
    fuel_per_distance, fuel_consumed, fuel_accounted_until,
    route_start_x, route_start_y, route_end_x, route_end_y,
    departed_at, arrives_at, status
  )
  VALUES (
    current_ship.id, current_ship.x, current_ship.y, current_ship.z,
    current_ship.planet_number, p_destination_planet, origin_was_in_space,
    orbital_distance, travel_config.ship_speed,
    travel_config.orbital_time_unit_seconds, projected_fuel,
    travel_config.fuel_per_distance, 0, departure_time,
    route_start_x, route_start_y, route_end_x, route_end_y,
    departure_time, arrival_time, 'in_transit'
  )
  RETURNING * INTO created_travel;

  RETURN created_travel;
END;
$function$;

REVOKE ALL ON FUNCTION private.start_planetary_travel(smallint)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.start_planetary_travel(smallint)
  TO authenticated;
