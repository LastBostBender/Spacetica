-- Planetary movement: one independent orbital phase lane per planet.
-- Travel fuel is consumed continuously by the server, not reserved upfront.
-- A stopped ship keeps its exact in-system coordinates and can start a new route.

ALTER TABLE public.ships
  ADD COLUMN space_x numeric(18,8),
  ADD COLUMN space_y numeric(18,8),
  ALTER COLUMN fuel DROP DEFAULT,
  ALTER COLUMN fuel TYPE numeric(18,8) USING fuel::numeric,
  ALTER COLUMN fuel SET DEFAULT 100;

ALTER TABLE public.ships
  ADD CONSTRAINT ships_space_position_pair
  CHECK (
    (space_x IS NULL AND space_y IS NULL)
    OR (space_x IS NOT NULL AND space_y IS NOT NULL)
  );

ALTER TABLE public.ship_planetary_travels
  ALTER COLUMN fuel_cost TYPE numeric(18,8) USING fuel_cost::numeric,
  ADD COLUMN fuel_per_distance numeric(18,8) NOT NULL DEFAULT 5
    CHECK (fuel_per_distance > 0),
  ADD COLUMN fuel_consumed numeric(18,8) NOT NULL DEFAULT 0
    CHECK (fuel_consumed >= 0),
  ADD COLUMN fuel_accounted_until timestamptz,
  ADD COLUMN route_start_x numeric(18,8),
  ADD COLUMN route_start_y numeric(18,8),
  ADD COLUMN route_end_x numeric(18,8),
  ADD COLUMN route_end_y numeric(18,8),
  ADD COLUMN status text NOT NULL DEFAULT 'in_transit'
    CHECK (status IN ('in_transit', 'arrived', 'stopped', 'out_of_fuel'));

-- Existing journeys paid their full fuel cost when they were started.
-- Mark that amount as already consumed so the new worker never charges them twice.
UPDATE public.ship_planetary_travels
SET fuel_consumed = fuel_cost,
    fuel_accounted_until = COALESCE(completed_at, departed_at),
    status = CASE WHEN completed_at IS NULL THEN 'in_transit' ELSE 'arrived' END;

-- Backfill orbital start/end coordinates for historical travel records.
WITH route_points AS (
  SELECT
    t.id,
    o.orbital_radius::double precision
      * cos(2 * pi() * (
        o.initial_phase::double precision
        + GREATEST(0, EXTRACT(EPOCH FROM (t.departed_at - s.orbit_epoch))::double precision
          / t.orbital_time_unit_seconds::double precision)
          / power(o.orbital_radius::double precision, 1.5)
        - floor(
          o.initial_phase::double precision
          + GREATEST(0, EXTRACT(EPOCH FROM (t.departed_at - s.orbit_epoch))::double precision
            / t.orbital_time_unit_seconds::double precision)
            / power(o.orbital_radius::double precision, 1.5)
        )
      )) AS start_x,
    o.orbital_radius::double precision
      * sin(2 * pi() * (
        o.initial_phase::double precision
        + GREATEST(0, EXTRACT(EPOCH FROM (t.departed_at - s.orbit_epoch))::double precision
          / t.orbital_time_unit_seconds::double precision)
          / power(o.orbital_radius::double precision, 1.5)
        - floor(
          o.initial_phase::double precision
          + GREATEST(0, EXTRACT(EPOCH FROM (t.departed_at - s.orbit_epoch))::double precision
            / t.orbital_time_unit_seconds::double precision)
            / power(o.orbital_radius::double precision, 1.5)
        )
      )) AS start_y,
    d.orbital_radius::double precision
      * cos(2 * pi() * (
        d.initial_phase::double precision
        + GREATEST(0, EXTRACT(EPOCH FROM (t.arrives_at - s.orbit_epoch))::double precision
          / t.orbital_time_unit_seconds::double precision)
          / power(d.orbital_radius::double precision, 1.5)
        - floor(
          d.initial_phase::double precision
          + GREATEST(0, EXTRACT(EPOCH FROM (t.arrives_at - s.orbit_epoch))::double precision
            / t.orbital_time_unit_seconds::double precision)
            / power(d.orbital_radius::double precision, 1.5)
        )
      )) AS end_x,
    d.orbital_radius::double precision
      * sin(2 * pi() * (
        d.initial_phase::double precision
        + GREATEST(0, EXTRACT(EPOCH FROM (t.arrives_at - s.orbit_epoch))::double precision
          / t.orbital_time_unit_seconds::double precision)
          / power(d.orbital_radius::double precision, 1.5)
        - floor(
          d.initial_phase::double precision
          + GREATEST(0, EXTRACT(EPOCH FROM (t.arrives_at - s.orbit_epoch))::double precision
            / t.orbital_time_unit_seconds::double precision)
            / power(d.orbital_radius::double precision, 1.5)
        )
      )) AS end_y
  FROM public.ship_planetary_travels t
  JOIN public.systems s
    ON s.x = t.system_x AND s.y = t.system_y AND s.z = t.system_z
  JOIN public.planets o
    ON o.system_x = t.system_x AND o.system_y = t.system_y
   AND o.system_z = t.system_z AND o.planet_number = t.origin_planet
  JOIN public.planets d
    ON d.system_x = t.system_x AND d.system_y = t.system_y
   AND d.system_z = t.system_z AND d.planet_number = t.destination_planet
)
UPDATE public.ship_planetary_travels t
SET route_start_x = round(r.start_x::numeric, 8),
    route_start_y = round(r.start_y::numeric, 8),
    route_end_x = round(r.end_x::numeric, 8),
    route_end_y = round(r.end_y::numeric, 8)
FROM route_points r
WHERE r.id = t.id;

ALTER TABLE public.ship_planetary_travels
  ALTER COLUMN fuel_accounted_until SET NOT NULL,
  ALTER COLUMN route_start_x SET NOT NULL,
  ALTER COLUMN route_start_y SET NOT NULL,
  ALTER COLUMN route_end_x SET NOT NULL,
  ALTER COLUMN route_end_y SET NOT NULL;

COMMENT ON COLUMN public.ships.space_x IS
  'Persisted X coordinate in the current system orbital plane when the ship is stopped in open space; NULL when docked or actively travelling.';
COMMENT ON COLUMN public.ships.space_y IS
  'Persisted Y coordinate in the current system orbital plane when the ship is stopped in open space; NULL when docked or actively travelling.';
COMMENT ON COLUMN public.ship_planetary_travels.fuel_cost IS
  'Projected total fuel use for the complete route; the ship is charged incrementally through fuel_consumed.';
COMMENT ON COLUMN public.ship_planetary_travels.fuel_consumed IS
  'Exact cumulative fuel already deducted from the ship while progressing along this route.';
COMMENT ON COLUMN public.ship_planetary_travels.fuel_accounted_until IS
  'Last authoritative server timestamp accounted for by the incremental fuel worker.';
COMMENT ON COLUMN public.ship_planetary_travels.route_start_x IS
  'Persisted starting X coordinate of the ship route in the system orbital plane.';
COMMENT ON COLUMN public.ship_planetary_travels.route_end_x IS
  'Fixed destination X coordinate evaluated for the arrival timestamp.';
COMMENT ON COLUMN public.ship_planetary_travels.status IS
  'Route outcome: in_transit, arrived, stopped, or out_of_fuel.';

CREATE OR REPLACE FUNCTION private.process_planetary_travel_ticks(p_player_id uuid DEFAULT NULL)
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
  total_fuel numeric;
  new_consumed numeric;
  fuel_delta numeric;
  progress numeric;
  stopped_at timestamptz;
  stopped_x numeric;
  stopped_y numeric;
  completed_count integer := 0;
BEGIN
  FOR active_trip IN
    SELECT t.*
    FROM public.ship_planetary_travels AS t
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
      EXTRACT(EPOCH FROM (
        effective_until - active_trip.fuel_accounted_until
      ))::numeric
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
        + (active_trip.arrives_at - active_trip.departed_at) * progress::double precision;
      stopped_x := active_trip.route_start_x
        + progress * (active_trip.route_end_x - active_trip.route_start_x);
      stopped_y := active_trip.route_start_y
        + progress * (active_trip.route_end_y - active_trip.route_start_y);

      UPDATE public.ships
      SET fuel = 0,
          space_x = round(stopped_x, 8),
          space_y = round(stopped_y, 8)
      WHERE id = active_trip.ship_id;

      UPDATE public.ship_planetary_travels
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

      UPDATE public.ship_planetary_travels
      SET fuel_consumed = new_consumed,
          fuel_accounted_until = effective_until
      WHERE id = active_trip.id
        AND completed_at IS NULL;

      IF effective_until >= active_trip.arrives_at
         OR new_consumed >= total_fuel THEN
        UPDATE public.ships
        SET x = active_trip.system_x,
            y = active_trip.system_y,
            z = active_trip.system_z,
            planet_number = active_trip.destination_planet,
            space_x = NULL,
            space_y = NULL
        WHERE id = active_trip.ship_id;

        UPDATE public.ship_planetary_travels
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

REVOKE ALL ON FUNCTION private.process_planetary_travel_ticks(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.resolve_due_planetary_travels()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  current_player_id uuid := auth.uid();
BEGIN
  IF current_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  RETURN private.process_planetary_travel_ticks(current_player_id);
END;
$function$;

REVOKE ALL ON FUNCTION private.resolve_due_planetary_travels()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.resolve_due_planetary_travels()
  TO authenticated;

CREATE OR REPLACE FUNCTION private.resolve_all_due_planetary_travels()
RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT private.process_planetary_travel_ticks(NULL);
$function$;

REVOKE ALL ON FUNCTION private.resolve_all_due_planetary_travels()
  FROM PUBLIC, anon, authenticated;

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

  IF current_ship.space_x IS NULL
     AND p_destination_planet = current_ship.planet_number THEN
    RAISE EXCEPTION 'DESTINATION_IS_CURRENT_PLANET' USING ERRCODE = '22023';
  END IF;

  elapsed_units := GREATEST(
    0,
    EXTRACT(EPOCH FROM (departure_time - current_system.orbit_epoch))::double precision
      / travel_config.orbital_time_unit_seconds::double precision
  );

  IF current_ship.space_x IS NOT NULL AND current_ship.space_y IS NOT NULL THEN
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
    origin_planet, destination_planet, distance,
    ship_speed, orbital_time_unit_seconds, fuel_cost,
    fuel_per_distance, fuel_consumed, fuel_accounted_until,
    route_start_x, route_start_y, route_end_x, route_end_y,
    departed_at, arrives_at, status
  )
  VALUES (
    current_ship.id, current_ship.x, current_ship.y, current_ship.z,
    current_ship.planet_number, p_destination_planet,
    orbital_distance,
    travel_config.ship_speed, travel_config.orbital_time_unit_seconds,
    projected_fuel, travel_config.fuel_per_distance, 0, departure_time,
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

CREATE OR REPLACE FUNCTION private.stop_planetary_travel()
RETURNS public.ship_planetary_travels
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  current_player_id uuid := auth.uid();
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

  SELECT * INTO active_trip
  FROM public.ship_planetary_travels
  WHERE ship_id = current_ship.id
    AND completed_at IS NULL
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NO_ACTIVE_TRIP' USING ERRCODE = '55000';
  END IF;

  stop_time := LEAST(active_trip.fuel_accounted_until, active_trip.arrives_at);
  total_seconds := GREATEST(
    0,
    EXTRACT(EPOCH FROM (active_trip.arrives_at - active_trip.departed_at))::numeric
  );
  elapsed_seconds := GREATEST(
    0,
    EXTRACT(EPOCH FROM (stop_time - active_trip.departed_at))::numeric
  );
  progress := CASE
    WHEN total_seconds > 0 THEN LEAST(1, elapsed_seconds / total_seconds)
    ELSE 1
  END;

  IF progress >= 1 THEN
    RAISE EXCEPTION 'TRIP_ALREADY_ARRIVED' USING ERRCODE = '55000';
  END IF;

  stopped_x := active_trip.route_start_x
    + progress * (active_trip.route_end_x - active_trip.route_start_x);
  stopped_y := active_trip.route_start_y
    + progress * (active_trip.route_end_y - active_trip.route_start_y);

  UPDATE public.ships
  SET space_x = round(stopped_x, 8),
      space_y = round(stopped_y, 8)
  WHERE id = current_ship.id;

  UPDATE public.ship_planetary_travels
  SET completed_at = stop_time,
      fuel_accounted_until = stop_time,
      status = 'stopped'
  WHERE id = active_trip.id
  RETURNING * INTO stopped_trip;

  RETURN stopped_trip;
END;
$function$;

REVOKE ALL ON FUNCTION private.stop_planetary_travel()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.stop_planetary_travel()
  TO authenticated;

CREATE OR REPLACE FUNCTION public.stop_planetary_travel()
RETURNS public.ship_planetary_travels
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.stop_planetary_travel();
$function$;

REVOKE ALL ON FUNCTION public.stop_planetary_travel()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.stop_planetary_travel()
  TO authenticated;

COMMENT ON FUNCTION private.process_planetary_travel_ticks(uuid) IS
  'Server-only worker that charges route fuel proportionally to actual elapsed travel and persists arrival or out-of-fuel stops.';
COMMENT ON FUNCTION private.stop_planetary_travel() IS
  'Accounts fuel to the current server timestamp, freezes the ship position in open space and closes the active route.';
