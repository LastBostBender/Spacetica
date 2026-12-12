-- Persistent planet-to-planet travel records and server-owned travel rules.

CREATE TABLE public.planetary_travel_config (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  orbital_time_unit_seconds numeric(18,6),
  ship_speed numeric(18,8),
  fuel_per_distance numeric(18,8),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT planetary_travel_config_positive_values CHECK (
    (orbital_time_unit_seconds IS NULL OR orbital_time_unit_seconds > 0)
    AND (ship_speed IS NULL OR ship_speed > 0)
    AND (fuel_per_distance IS NULL OR fuel_per_distance > 0)
  )
);

COMMENT ON TABLE public.planetary_travel_config IS
  'Server-owned travel balance. Values remain NULL until the simulation time scale, ship speed and fuel consumption are approved.';
COMMENT ON COLUMN public.planetary_travel_config.orbital_time_unit_seconds IS
  'Real seconds represented by one normalized orbital time unit.';
COMMENT ON COLUMN public.planetary_travel_config.ship_speed IS
  'Ship travel speed in normalized distance units per normalized orbital time unit.';
COMMENT ON COLUMN public.planetary_travel_config.fuel_per_distance IS
  'Fuel units consumed per normalized distance unit.';

INSERT INTO public.planetary_travel_config (singleton)
VALUES (true)
ON CONFLICT (singleton) DO NOTHING;

ALTER TABLE public.planetary_travel_config ENABLE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON TABLE public.planetary_travel_config FROM anon, authenticated, PUBLIC;
GRANT SELECT ON TABLE public.planetary_travel_config TO authenticated;

CREATE POLICY planetary_travel_config_read
  ON public.planetary_travel_config
  FOR SELECT TO authenticated
  USING (true);

CREATE TABLE public.ship_planetary_travels (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  system_x smallint NOT NULL,
  system_y smallint NOT NULL,
  system_z smallint NOT NULL,
  origin_planet smallint NOT NULL,
  destination_planet smallint NOT NULL,
  distance numeric(18,8) NOT NULL CHECK (distance >= 0),
  ship_speed numeric(18,8) NOT NULL CHECK (ship_speed > 0),
  fuel_cost integer NOT NULL CHECK (fuel_cost >= 0),
  departed_at timestamptz NOT NULL,
  arrives_at timestamptz NOT NULL,
  completed_at timestamptz,
  CONSTRAINT ship_planetary_travels_different_planets
    CHECK (origin_planet <> destination_planet),
  CONSTRAINT ship_planetary_travels_time_order
    CHECK (arrives_at >= departed_at),
  CONSTRAINT ship_planetary_travels_origin_fkey
    FOREIGN KEY (system_x, system_y, system_z, origin_planet)
    REFERENCES public.planets (system_x, system_y, system_z, planet_number)
    ON UPDATE RESTRICT ON DELETE RESTRICT,
  CONSTRAINT ship_planetary_travels_destination_fkey
    FOREIGN KEY (system_x, system_y, system_z, destination_planet)
    REFERENCES public.planets (system_x, system_y, system_z, planet_number)
    ON UPDATE RESTRICT ON DELETE RESTRICT
);

COMMENT ON TABLE public.ship_planetary_travels IS
  'Persistent ship transit records. Ship location changes only when the server resolves an elapsed arrival.';
COMMENT ON COLUMN public.ship_planetary_travels.distance IS
  'Orbital separation measured at departure. The destination is not chased during transit.';
COMMENT ON COLUMN public.ship_planetary_travels.arrives_at IS
  'Authoritative server arrival time. Overdue travel is resolved on the next authenticated state request.';

CREATE UNIQUE INDEX ship_planetary_travels_one_active_per_ship
  ON public.ship_planetary_travels (ship_id)
  WHERE completed_at IS NULL;
CREATE INDEX ship_planetary_travels_due_idx
  ON public.ship_planetary_travels (arrives_at)
  WHERE completed_at IS NULL;

ALTER TABLE public.ship_planetary_travels ENABLE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON TABLE public.ship_planetary_travels FROM anon, authenticated, PUBLIC;
GRANT SELECT ON TABLE public.ship_planetary_travels TO authenticated;

CREATE POLICY ship_planetary_travels_read_own
  ON public.ship_planetary_travels
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.ships AS s
      WHERE s.id = ship_planetary_travels.ship_id
        AND s.player_id = (SELECT auth.uid())
    )
  );

CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA private TO authenticated;

CREATE OR REPLACE FUNCTION private.resolve_due_planetary_travels()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  current_player_id uuid := auth.uid();
  due_trip record;
  resolved_count integer := 0;
BEGIN
  IF current_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  FOR due_trip IN
    SELECT t.id, t.ship_id, t.system_x, t.system_y, t.system_z, t.destination_planet
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE s.player_id = current_player_id
      AND t.completed_at IS NULL
      AND t.arrives_at <= clock_timestamp()
    ORDER BY t.arrives_at
    FOR UPDATE OF t, s SKIP LOCKED
  LOOP
    UPDATE public.ships
    SET x = due_trip.system_x,
        y = due_trip.system_y,
        z = due_trip.system_z,
        planet_number = due_trip.destination_planet
    WHERE id = due_trip.ship_id
      AND player_id = current_player_id;

    UPDATE public.ship_planetary_travels
    SET completed_at = clock_timestamp()
    WHERE id = due_trip.id
      AND completed_at IS NULL;

    resolved_count := resolved_count + 1;
  END LOOP;

  RETURN resolved_count;
END;
$function$;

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
  origin_phase double precision;
  destination_phase double precision;
  origin_angle double precision;
  destination_angle double precision;
  orbital_distance double precision;
  travel_units double precision;
  travel_seconds double precision;
  required_fuel integer;
  departure_time timestamptz := clock_timestamp();
  created_travel public.ship_planetary_travels%ROWTYPE;
BEGIN
  IF current_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  PERFORM private.resolve_due_planetary_travels();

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

  SELECT * INTO origin_body
  FROM public.planets
  WHERE system_x = current_ship.x AND system_y = current_ship.y
    AND system_z = current_ship.z AND planet_number = current_ship.planet_number;

  SELECT * INTO destination_body
  FROM public.planets
  WHERE system_x = current_ship.x AND system_y = current_ship.y
    AND system_z = current_ship.z AND planet_number = p_destination_planet;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'DESTINATION_NOT_FOUND' USING ERRCODE = '22023';
  END IF;

  IF p_destination_planet = current_ship.planet_number THEN
    RAISE EXCEPTION 'DESTINATION_IS_CURRENT_PLANET' USING ERRCODE = '22023';
  END IF;

  elapsed_units := GREATEST(
    0,
    EXTRACT(EPOCH FROM (departure_time - current_system.orbit_epoch))::double precision
      / travel_config.orbital_time_unit_seconds::double precision
  );

  origin_phase := mod(
    origin_body.initial_phase::double precision
      + elapsed_units / power(origin_body.orbital_radius::double precision, 1.5),
    1.0
  );
  destination_phase := mod(
    destination_body.initial_phase::double precision
      + elapsed_units / power(destination_body.orbital_radius::double precision, 1.5),
    1.0
  );

  origin_angle := 2 * pi() * origin_phase;
  destination_angle := 2 * pi() * destination_phase;
  orbital_distance := sqrt(
    power(
      origin_body.orbital_radius::double precision * cos(origin_angle)
        - destination_body.orbital_radius::double precision * cos(destination_angle), 2
    ) +
    power(
      origin_body.orbital_radius::double precision * sin(origin_angle)
        - destination_body.orbital_radius::double precision * sin(destination_angle), 2
    )
  );

  travel_units := orbital_distance / travel_config.ship_speed::double precision;
  travel_seconds := travel_units * travel_config.orbital_time_unit_seconds::double precision;
  required_fuel := ceil(orbital_distance * travel_config.fuel_per_distance::double precision)::integer;

  IF required_fuel > current_ship.fuel THEN
    RAISE EXCEPTION 'INSUFFICIENT_FUEL' USING ERRCODE = '22023';
  END IF;

  UPDATE public.ships SET fuel = fuel - required_fuel WHERE id = current_ship.id;

  INSERT INTO public.ship_planetary_travels (
    ship_id, system_x, system_y, system_z,
    origin_planet, destination_planet, distance,
    ship_speed, fuel_cost, departed_at, arrives_at
  )
  VALUES (
    current_ship.id, current_ship.x, current_ship.y, current_ship.z,
    current_ship.planet_number, p_destination_planet, orbital_distance,
    travel_config.ship_speed, required_fuel,
    departure_time, departure_time + make_interval(secs => travel_seconds)
  )
  RETURNING * INTO created_travel;

  RETURN created_travel;
END;
$function$;

REVOKE ALL ON FUNCTION private.resolve_due_planetary_travels() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.start_planetary_travel(smallint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.resolve_due_planetary_travels() TO authenticated;
GRANT EXECUTE ON FUNCTION private.start_planetary_travel(smallint) TO authenticated;

CREATE OR REPLACE FUNCTION public.resolve_planetary_travel()
RETURNS integer
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.resolve_due_planetary_travels();
$function$;

CREATE OR REPLACE FUNCTION public.start_planetary_travel(p_destination_planet smallint)
RETURNS public.ship_planetary_travels
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.start_planetary_travel(p_destination_planet);
$function$;

REVOKE ALL ON FUNCTION public.resolve_planetary_travel() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.start_planetary_travel(smallint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.resolve_planetary_travel() TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_planetary_travel(smallint) TO authenticated;
