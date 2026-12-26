-- Persistent interplanetary-cell travel, fuel ticks and return-to-planet flow.

CREATE TABLE public.ship_interplanetary_travels (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  system_x smallint NOT NULL,
  system_y smallint NOT NULL,
  system_z smallint NOT NULL,
  origin_planet smallint NOT NULL,
  side text NOT NULL CHECK (side IN ('inner', 'outer')),
  coordinate text NOT NULL CHECK (coordinate ~ '^[A-F][1-6]$'),
  tier_percent smallint NOT NULL CHECK (tier_percent IN (15, 25, 50, 75)),
  direction text NOT NULL CHECK (direction IN ('outbound', 'returning')),
  return_of_trip_id uuid REFERENCES public.ship_interplanetary_travels(id) ON DELETE RESTRICT,
  reference_distance numeric(18,8) NOT NULL CHECK (reference_distance >= 0),
  distance numeric(18,8) NOT NULL CHECK (distance >= 0),
  ship_speed numeric(18,8) NOT NULL CHECK (ship_speed > 0),
  orbital_time_unit_seconds numeric(18,6) NOT NULL CHECK (orbital_time_unit_seconds > 0),
  fuel_per_distance numeric(18,8) NOT NULL CHECK (fuel_per_distance > 0),
  fuel_cost numeric(18,8) NOT NULL CHECK (fuel_cost >= 0),
  fuel_consumed numeric(18,8) NOT NULL DEFAULT 0 CHECK (fuel_consumed >= 0),
  fuel_accounted_until timestamptz NOT NULL,
  departed_at timestamptz NOT NULL,
  arrives_at timestamptz NOT NULL,
  completed_at timestamptz,
  status text NOT NULL DEFAULT 'in_transit'
    CHECK (status IN ('in_transit', 'arrived', 'out_of_fuel')),
  CONSTRAINT ship_interplanetary_travels_time_order
    CHECK (arrives_at >= departed_at),
  CONSTRAINT ship_interplanetary_travels_direction_reference
    CHECK (
      (direction = 'outbound' AND return_of_trip_id IS NULL)
      OR (direction = 'returning' AND return_of_trip_id IS NOT NULL)
    ),
  CONSTRAINT ship_interplanetary_travels_origin_fkey
    FOREIGN KEY (system_x, system_y, system_z, origin_planet)
    REFERENCES public.planets (system_x, system_y, system_z, planet_number)
    ON UPDATE RESTRICT ON DELETE RESTRICT
);

CREATE UNIQUE INDEX ship_interplanetary_travels_one_active_per_ship
  ON public.ship_interplanetary_travels (ship_id)
  WHERE completed_at IS NULL;
CREATE INDEX ship_interplanetary_travels_due_idx
  ON public.ship_interplanetary_travels (arrives_at)
  WHERE completed_at IS NULL;

ALTER TABLE public.ship_interplanetary_travels ENABLE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON TABLE public.ship_interplanetary_travels FROM anon, authenticated, PUBLIC;
GRANT SELECT ON TABLE public.ship_interplanetary_travels TO authenticated;

CREATE POLICY ship_interplanetary_travels_read_own
  ON public.ship_interplanetary_travels
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.ships AS s
      WHERE s.id = ship_interplanetary_travels.ship_id
        AND s.player_id = (SELECT auth.uid())
    )
  );

ALTER TABLE public.ships
  ADD COLUMN local_zone_side text,
  ADD COLUMN local_zone_coordinate text,
  ADD COLUMN local_zone_trip_id uuid;

ALTER TABLE public.ships
  ADD CONSTRAINT ships_local_zone_side_check
    CHECK (local_zone_side IS NULL OR local_zone_side IN ('inner', 'outer')),
  ADD CONSTRAINT ships_local_zone_coordinate_check
    CHECK (local_zone_coordinate IS NULL OR local_zone_coordinate ~ '^[A-F][1-6]$'),
  ADD CONSTRAINT ships_local_zone_trip_fkey
    FOREIGN KEY (local_zone_trip_id)
    REFERENCES public.ship_interplanetary_travels(id)
    ON DELETE RESTRICT,
  ADD CONSTRAINT ships_local_zone_state_check
    CHECK (
      (local_zone_side IS NULL AND local_zone_coordinate IS NULL AND local_zone_trip_id IS NULL)
      OR
      (local_zone_side IS NOT NULL AND local_zone_coordinate IS NOT NULL AND local_zone_trip_id IS NOT NULL)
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
        IF active_trip.direction = 'outbound' THEN
          UPDATE public.ships
          SET local_zone_side = active_trip.side,
              local_zone_coordinate = active_trip.coordinate,
              local_zone_trip_id = active_trip.id,
              space_x = NULL,
              space_y = NULL
          WHERE id = active_trip.ship_id;
        ELSE
          UPDATE public.ships
          SET local_zone_side = NULL,
              local_zone_coordinate = NULL,
              local_zone_trip_id = NULL,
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

CREATE OR REPLACE FUNCTION private.start_interplanetary_travel(
  p_side text,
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
  cell_column integer;
  cell_row integer;
  lateral_steps integer;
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

  IF p_side NOT IN ('inner', 'outer')
     OR p_coordinate !~ '^[A-F][1-6]$' THEN
    RAISE EXCEPTION 'INVALID_INTERPLANETARY_COORDINATE' USING ERRCODE = '22023';
  END IF;

  IF current_ship.local_zone_side IS NOT NULL
     OR current_ship.local_zone_trip_id IS NOT NULL THEN
    RAISE EXCEPTION 'SHIP_ALREADY_IN_INTERPLANETARY_SPACE' USING ERRCODE = '55000';
  END IF;

  IF current_ship.space_x IS NOT NULL OR current_ship.space_y IS NOT NULL THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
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

  SELECT * INTO travel_config
  FROM public.planetary_travel_config
  WHERE singleton = true;

  IF NOT FOUND
     OR travel_config.orbital_time_unit_seconds IS NULL
     OR travel_config.ship_speed IS NULL
     OR travel_config.fuel_per_distance IS NULL THEN
    RAISE EXCEPTION 'TRAVEL_RULES_NOT_CONFIGURED' USING ERRCODE = '55000';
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

  IF p_side = 'inner' AND current_ship.planet_number > 1 THEN
    reference_planet_number := current_ship.planet_number - 1;
  ELSIF p_side = 'outer' AND current_ship.planet_number < current_system.planet_count THEN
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

  cell_column := ascii(substr(p_coordinate, 1, 1)) - ascii('A') + 1;
  cell_row := substr(p_coordinate, 2, 1)::integer;
  lateral_steps := LEAST(ABS(cell_column - 3), ABS(cell_column - 4));
  tier_steps := cell_row + lateral_steps;
  tier_percent := CASE
    WHEN tier_steps = 1 THEN 15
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
    side, coordinate, tier_percent, direction, reference_distance, distance,
    ship_speed, orbital_time_unit_seconds, fuel_per_distance, fuel_cost,
    fuel_consumed, fuel_accounted_until, departed_at, arrives_at, status
  )
  VALUES (
    current_ship.id, current_ship.x, current_ship.y, current_ship.z, current_ship.planet_number,
    p_side, p_coordinate, tier_percent, 'outbound', reference_distance, travel_distance,
    travel_config.ship_speed, travel_config.orbital_time_unit_seconds,
    travel_config.fuel_per_distance, projected_fuel, 0, departure_time,
    departure_time, arrival_time, 'in_transit'
  )
  RETURNING * INTO created_trip;

  RETURN created_trip;
END;
$function$;

REVOKE ALL ON FUNCTION private.start_interplanetary_travel(text, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.start_interplanetary_travel(text, text)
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
  outbound_trip public.ship_interplanetary_travels%ROWTYPE;
  departure_time timestamptz := clock_timestamp();
  arrival_time timestamptz;
  travel_seconds double precision;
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

  SELECT * INTO outbound_trip
  FROM public.ship_interplanetary_travels
  WHERE id = current_ship.local_zone_trip_id
    AND ship_id = current_ship.id
    AND direction = 'outbound'
    AND completed_at IS NOT NULL
    AND status IN ('arrived', 'out_of_fuel');

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERPLANETARY_ORIGIN_NOT_FOUND' USING ERRCODE = '55000';
  END IF;

  IF outbound_trip.fuel_cost > current_ship.fuel THEN
    RAISE EXCEPTION 'INSUFFICIENT_FUEL' USING ERRCODE = '22023';
  END IF;

  travel_seconds := outbound_trip.distance::double precision
    / outbound_trip.ship_speed::double precision
    * outbound_trip.orbital_time_unit_seconds::double precision;
  arrival_time := departure_time + make_interval(secs => travel_seconds);

  INSERT INTO public.ship_interplanetary_travels (
    ship_id, system_x, system_y, system_z, origin_planet,
    side, coordinate, tier_percent, direction, return_of_trip_id,
    reference_distance, distance, ship_speed, orbital_time_unit_seconds,
    fuel_per_distance, fuel_cost, fuel_consumed, fuel_accounted_until,
    departed_at, arrives_at, status
  )
  VALUES (
    current_ship.id, outbound_trip.system_x, outbound_trip.system_y,
    outbound_trip.system_z, outbound_trip.origin_planet,
    outbound_trip.side, outbound_trip.coordinate, outbound_trip.tier_percent,
    'returning', outbound_trip.id, outbound_trip.reference_distance,
    outbound_trip.distance, outbound_trip.ship_speed,
    outbound_trip.orbital_time_unit_seconds, outbound_trip.fuel_per_distance,
    outbound_trip.fuel_cost, 0, departure_time, departure_time,
    arrival_time, 'in_transit'
  )
  RETURNING * INTO created_trip;

  RETURN created_trip;
END;
$function$;

REVOKE ALL ON FUNCTION private.start_interplanetary_return()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.start_interplanetary_return()
  TO authenticated;

CREATE OR REPLACE FUNCTION private.resolve_due_interplanetary_travels()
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

  RETURN private.process_interplanetary_travel_ticks(current_player_id);
END;
$function$;

CREATE OR REPLACE FUNCTION private.resolve_all_due_interplanetary_travels()
RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT private.process_interplanetary_travel_ticks(NULL);
$function$;

REVOKE ALL ON FUNCTION private.resolve_due_interplanetary_travels()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.resolve_due_interplanetary_travels()
  TO authenticated;
REVOKE ALL ON FUNCTION private.resolve_all_due_interplanetary_travels()
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.start_interplanetary_travel(p_side text, p_coordinate text)
RETURNS public.ship_interplanetary_travels
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.start_interplanetary_travel(p_side, p_coordinate);
$function$;

CREATE OR REPLACE FUNCTION public.start_interplanetary_return()
RETURNS public.ship_interplanetary_travels
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.start_interplanetary_return();
$function$;

CREATE OR REPLACE FUNCTION public.resolve_interplanetary_travel()
RETURNS integer
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.resolve_due_interplanetary_travels();
$function$;

REVOKE ALL ON FUNCTION public.start_interplanetary_travel(text, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_interplanetary_travel(text, text)
  TO authenticated;
REVOKE ALL ON FUNCTION public.start_interplanetary_return()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_interplanetary_return()
  TO authenticated;
REVOKE ALL ON FUNCTION public.resolve_interplanetary_travel()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.resolve_interplanetary_travel()
  TO authenticated;

CREATE OR REPLACE FUNCTION private.prevent_planetary_travel_from_local_space()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.ships AS s
    WHERE s.id = NEW.ship_id
      AND (
        s.local_zone_side IS NOT NULL
        OR s.local_zone_trip_id IS NOT NULL
      )
  ) OR EXISTS (
    SELECT 1
    FROM public.ship_interplanetary_travels AS t
    WHERE t.ship_id = NEW.ship_id
      AND t.completed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERPLANETARY_SPACE'
      USING ERRCODE = '55000';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.prevent_planetary_travel_from_local_space()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER ship_planetary_travel_requires_planetary_location
  BEFORE INSERT ON public.ship_planetary_travels
  FOR EACH ROW
  EXECUTE FUNCTION private.prevent_planetary_travel_from_local_space();

DO $schedule$
BEGIN
  IF EXISTS (
    SELECT 1 FROM cron.job
    WHERE jobname = 'spacetica-resolve-interplanetary-travels'
  ) THEN
    PERFORM cron.unschedule(jobid)
    FROM cron.job
    WHERE jobname = 'spacetica-resolve-interplanetary-travels';
  END IF;
END;
$schedule$;

SELECT cron.schedule(
  'spacetica-resolve-interplanetary-travels',
  '5 seconds',
  $$SELECT private.resolve_all_due_interplanetary_travels();$$
);
