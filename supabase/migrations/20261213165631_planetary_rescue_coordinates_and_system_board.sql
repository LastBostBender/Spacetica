CREATE TABLE public.ship_rescue_missions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  travel_id uuid NOT NULL UNIQUE
    REFERENCES public.ship_planetary_travels(id) ON DELETE CASCADE,
  ship_id uuid NOT NULL
    REFERENCES public.ships(id) ON DELETE CASCADE,
  stranded_player_id uuid NOT NULL
    REFERENCES public.profiles(id) ON DELETE CASCADE,
  system_x smallint NOT NULL,
  system_y smallint NOT NULL,
  system_z smallint NOT NULL,
  reference_planet_number smallint NOT NULL,
  side text NOT NULL CHECK (side = ANY (ARRAY['inner'::text, 'outer'::text])),
  coordinate text NOT NULL CHECK (coordinate ~ '^[A-F]([1-9]|1[0-2])$'),
  position_x numeric(18,8) NOT NULL,
  position_y numeric(18,8) NOT NULL,
  stranded_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'available',
  rescued_at timestamptz,
  rescued_by_player_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  CONSTRAINT ship_rescue_missions_reference_planet_fkey
    FOREIGN KEY (system_x, system_y, system_z, reference_planet_number)
    REFERENCES public.planets(system_x, system_y, system_z, planet_number)
    ON DELETE RESTRICT,
  CONSTRAINT ship_rescue_missions_resolution_state
    CHECK (
      (status = 'available' AND rescued_at IS NULL AND rescued_by_player_id IS NULL)
      OR
      (status = 'rescued' AND rescued_at IS NOT NULL AND rescued_by_player_id IS NOT NULL)
    )
);

COMMENT ON TABLE public.ship_rescue_missions IS
  'System-scoped rescue signals generated when a planetary flight runs out of fuel. Coordinates are local to reference_planet_number.';
COMMENT ON COLUMN public.ship_rescue_missions.position_x IS
  'Exact heliocentric X position at the fuel-depletion point, retained for rescue navigation.';
COMMENT ON COLUMN public.ship_rescue_missions.position_y IS
  'Exact heliocentric Y position at the fuel-depletion point, retained for rescue navigation.';

ALTER TABLE public.ship_rescue_missions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Rescue missions are managed through system-scoped RPCs"
  ON public.ship_rescue_missions
  FOR ALL
  TO anon, authenticated
  USING (false)
  WITH CHECK (false);

REVOKE ALL ON TABLE public.ship_rescue_missions FROM PUBLIC, anon, authenticated;

CREATE INDEX ship_rescue_missions_active_system_idx
  ON public.ship_rescue_missions (system_x, system_y, system_z, stranded_at)
  WHERE status = 'available';

CREATE OR REPLACE FUNCTION private.get_planetary_rescue_coordinate(
  p_system_x smallint,
  p_system_y smallint,
  p_system_z smallint,
  p_origin_planet smallint,
  p_destination_planet smallint,
  p_route_start_x numeric,
  p_route_start_y numeric,
  p_route_end_x numeric,
  p_route_end_y numeric,
  p_progress numeric,
  p_stopped_at timestamptz,
  p_orbital_time_unit_seconds numeric
)
RETURNS TABLE (
  reference_planet_number smallint,
  side text,
  coordinate text
)
LANGUAGE plpgsql
STABLE
SET search_path = ''
AS $function$
DECLARE
  v_system public.systems%ROWTYPE;
  v_origin public.planets%ROWTYPE;
  v_reference public.planets%ROWTYPE;
  v_planet public.planets%ROWTYPE;
  v_route_dx double precision;
  v_route_dy double precision;
  v_route_length_squared double precision;
  v_quadratic_b double precision;
  v_quadratic_c double precision;
  v_discriminant double precision;
  v_root_one double precision;
  v_root_two double precision;
  v_latest_crossing double precision := -1;
  v_root double precision;
  v_progress double precision;
  v_ship_x double precision;
  v_ship_y double precision;
  v_ship_radius double precision;
  v_elapsed_units double precision;
  v_reference_phase double precision;
  v_reference_angle double precision;
  v_ship_angle double precision;
  v_angular_offset double precision;
  v_radial_offset double precision;
  v_radial_velocity double precision;
  v_radial_gap double precision;
  v_radial_fraction double precision;
  v_radial_bin integer;
  v_row integer;
  v_column integer;
  v_column_letter text;
  v_side text;
BEGIN
  SELECT s.*
  INTO v_system
  FROM public.systems AS s
  WHERE s.x = p_system_x
    AND s.y = p_system_y
    AND s.z = p_system_z;

  IF NOT FOUND OR p_orbital_time_unit_seconds IS NULL
     OR p_orbital_time_unit_seconds <= 0 THEN
    RAISE EXCEPTION 'RESCUE_COORDINATE_SYSTEM_NOT_READY';
  END IF;

  SELECT p.*
  INTO v_origin
  FROM public.planets AS p
  WHERE p.system_x = p_system_x
    AND p.system_y = p_system_y
    AND p.system_z = p_system_z
    AND p.planet_number = p_origin_planet;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESCUE_COORDINATE_ORIGIN_NOT_FOUND';
  END IF;

  v_progress := greatest(0, least(1, coalesce(p_progress, 0)::double precision));
  v_route_dx := p_route_end_x::double precision - p_route_start_x::double precision;
  v_route_dy := p_route_end_y::double precision - p_route_start_y::double precision;
  v_route_length_squared := v_route_dx * v_route_dx + v_route_dy * v_route_dy;
  v_ship_x := p_route_start_x::double precision + v_progress * v_route_dx;
  v_ship_y := p_route_start_y::double precision + v_progress * v_route_dy;

  -- The last orbit crossed by the route segment up to the depletion point
  -- becomes the local map's reference planet.
  FOR v_planet IN
    SELECT p.*
    FROM public.planets AS p
    WHERE p.system_x = p_system_x
      AND p.system_y = p_system_y
      AND p.system_z = p_system_z
    ORDER BY p.planet_number
  LOOP
    v_root_one := NULL;
    v_root_two := NULL;
    v_quadratic_c :=
      p_route_start_x::double precision * p_route_start_x::double precision
      + p_route_start_y::double precision * p_route_start_y::double precision
      - v_planet.orbital_radius::double precision
        * v_planet.orbital_radius::double precision;

    IF v_route_length_squared > 1e-18 THEN
      v_quadratic_b := 2 * (
        p_route_start_x::double precision * v_route_dx
        + p_route_start_y::double precision * v_route_dy
      );
      v_discriminant :=
        v_quadratic_b * v_quadratic_b
        - 4 * v_route_length_squared * v_quadratic_c;

      IF v_discriminant >= -1e-10 THEN
        v_discriminant := greatest(0, v_discriminant);
        v_root_one :=
          (-v_quadratic_b - sqrt(v_discriminant))
          / (2 * v_route_length_squared);
        v_root_two :=
          (-v_quadratic_b + sqrt(v_discriminant))
          / (2 * v_route_length_squared);
      END IF;
    ELSIF abs(v_quadratic_c) <= 1e-8 THEN
      v_root_one := 0;
    END IF;

    IF v_root_one IS NOT NULL
       AND v_root_one >= -1e-8
       AND v_root_one <= v_progress + 1e-8 THEN
      v_root := greatest(0, least(v_progress, v_root_one));
      IF v_root > v_latest_crossing THEN
        v_latest_crossing := v_root;
        v_origin.planet_number := v_planet.planet_number;
      END IF;
    END IF;

    IF v_root_two IS NOT NULL
       AND v_root_two >= -1e-8
       AND v_root_two <= v_progress + 1e-8 THEN
      v_root := greatest(0, least(v_progress, v_root_two));
      IF v_root > v_latest_crossing THEN
        v_latest_crossing := v_root;
        v_origin.planet_number := v_planet.planet_number;
      END IF;
    END IF;
  END LOOP;

  SELECT p.*
  INTO v_reference
  FROM public.planets AS p
  WHERE p.system_x = p_system_x
    AND p.system_y = p_system_y
    AND p.system_z = p_system_z
    AND p.planet_number = v_origin.planet_number;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESCUE_COORDINATE_REFERENCE_NOT_FOUND';
  END IF;

  v_elapsed_units := greatest(
    0,
    extract(epoch FROM (p_stopped_at - v_system.orbit_epoch))::double precision
      / p_orbital_time_unit_seconds::double precision
  );
  v_reference_phase := v_reference.initial_phase::double precision
    + v_elapsed_units / power(v_reference.orbital_radius::double precision, 1.5);
  v_reference_phase := v_reference_phase - floor(v_reference_phase);
  v_reference_angle := 2 * pi() * v_reference_phase;

  v_ship_radius := sqrt(v_ship_x * v_ship_x + v_ship_y * v_ship_y);
  v_radial_offset := v_ship_radius - v_reference.orbital_radius::double precision;
  v_radial_velocity := CASE
    WHEN v_ship_radius > 1e-12
      THEN (v_ship_x * v_route_dx + v_ship_y * v_route_dy) / v_ship_radius
    ELSE 0
  END;

  IF v_radial_offset > 1e-8 THEN
    v_side := 'outer';
  ELSIF v_radial_offset < -1e-8 THEN
    v_side := 'inner';
  ELSIF v_radial_velocity > 1e-10 THEN
    v_side := 'outer';
  ELSIF v_radial_velocity < -1e-10 THEN
    v_side := 'inner';
  ELSE
    v_side := CASE
      WHEN p_destination_planet > p_origin_planet THEN 'outer'
      ELSE 'inner'
    END;
  END IF;

  IF v_side = 'outer' THEN
    SELECT p.orbital_radius::double precision - v_reference.orbital_radius::double precision
    INTO v_radial_gap
    FROM public.planets AS p
    WHERE p.system_x = p_system_x
      AND p.system_y = p_system_y
      AND p.system_z = p_system_z
      AND p.orbital_radius > v_reference.orbital_radius
    ORDER BY p.orbital_radius
    LIMIT 1;

    IF v_radial_gap IS NULL THEN
      SELECT v_reference.orbital_radius::double precision - p.orbital_radius::double precision
      INTO v_radial_gap
      FROM public.planets AS p
      WHERE p.system_x = p_system_x
        AND p.system_y = p_system_y
        AND p.system_z = p_system_z
        AND p.orbital_radius < v_reference.orbital_radius
      ORDER BY p.orbital_radius DESC
      LIMIT 1;
    END IF;
  ELSE
    SELECT v_reference.orbital_radius::double precision - p.orbital_radius::double precision
    INTO v_radial_gap
    FROM public.planets AS p
    WHERE p.system_x = p_system_x
      AND p.system_y = p_system_y
      AND p.system_z = p_system_z
      AND p.orbital_radius < v_reference.orbital_radius
    ORDER BY p.orbital_radius DESC
    LIMIT 1;

    IF v_radial_gap IS NULL THEN
      v_radial_gap := v_reference.orbital_radius::double precision;
    END IF;
  END IF;

  IF v_radial_gap IS NULL OR v_radial_gap <= 0 THEN
    v_radial_gap := greatest(1, v_reference.orbital_radius::double precision);
  END IF;

  v_radial_fraction := greatest(0, abs(v_radial_offset)) / v_radial_gap;
  v_radial_bin := greatest(0, least(5, floor(v_radial_fraction * 6)::integer));
  v_row := CASE WHEN v_side = 'inner'
    THEN 6 - v_radial_bin
    ELSE 7 + v_radial_bin
  END;

  v_ship_angle := CASE
    WHEN v_ship_radius > 1e-12 THEN atan2(v_ship_y, v_ship_x)
    ELSE v_reference_angle
  END;
  v_angular_offset := atan2(
    sin(v_ship_angle - v_reference_angle),
    cos(v_ship_angle - v_reference_angle)
  );
  v_column := greatest(
    1,
    least(6, floor((v_angular_offset + pi() / 2) / (pi() / 6))::integer + 1)
  );
  v_column_letter := chr(ascii('A') + v_column - 1);

  reference_planet_number := v_reference.planet_number;
  side := v_side;
  coordinate := v_column_letter || v_row::text;
  RETURN NEXT;
END;
$function$;

REVOKE ALL ON FUNCTION private.get_planetary_rescue_coordinate(
  smallint, smallint, smallint, smallint, smallint,
  numeric, numeric, numeric, numeric, numeric, timestamptz, numeric
) FROM PUBLIC, anon, authenticated;

DO $patch_planetary_travel_processor$
DECLARE
  v_definition text;
  v_anchor text;
  v_replacement text;
BEGIN
  v_definition := pg_get_functiondef(
    'private.process_planetary_travel_ticks(uuid)'::regprocedure
  );

  v_anchor := $anchor$  stopped_y numeric;
  completed_count integer := 0;$anchor$;
  IF position(v_anchor IN v_definition) = 0 THEN
    RAISE EXCEPTION 'PLANETARY_PROCESSOR_DECLARATION_ANCHOR_NOT_FOUND';
  END IF;
  v_replacement := $replacement$  stopped_y numeric;
  rescue_reference_planet smallint;
  rescue_side text;
  rescue_coordinate text;
  completed_count integer := 0;$replacement$;
  v_definition := replace(v_definition, v_anchor, v_replacement);

  v_anchor := $anchor$    IF fuel_delta > current_ship.fuel THEN$anchor$;
  IF position(v_anchor IN v_definition) = 0 THEN
    RAISE EXCEPTION 'PLANETARY_PROCESSOR_FUEL_ANCHOR_NOT_FOUND';
  END IF;
  v_definition := replace(
    v_definition,
    v_anchor,
    '    IF new_consumed < total_fuel AND fuel_delta >= current_ship.fuel THEN'
  );

  v_anchor := $anchor$      stopped_y := active_trip.route_start_y
        + progress * (active_trip.route_end_y - active_trip.route_start_y);

      UPDATE public.ships$anchor$;
  IF position(v_anchor IN v_definition) = 0 THEN
    RAISE EXCEPTION 'PLANETARY_PROCESSOR_POSITION_ANCHOR_NOT_FOUND';
  END IF;
  v_replacement := $replacement$      stopped_y := active_trip.route_start_y
        + progress * (active_trip.route_end_y - active_trip.route_start_y);

      SELECT c.reference_planet_number, c.side, c.coordinate
      INTO rescue_reference_planet, rescue_side, rescue_coordinate
      FROM private.get_planetary_rescue_coordinate(
        active_trip.system_x,
        active_trip.system_y,
        active_trip.system_z,
        active_trip.origin_planet,
        active_trip.destination_planet,
        active_trip.route_start_x,
        active_trip.route_start_y,
        active_trip.route_end_x,
        active_trip.route_end_y,
        progress,
        stopped_at,
        active_trip.orbital_time_unit_seconds
      ) AS c;

      UPDATE public.ships$replacement$;
  v_definition := replace(v_definition, v_anchor, v_replacement);

  v_anchor := $anchor$      UPDATE public.ship_planetary_travels
      SET fuel_consumed = new_consumed,
          fuel_accounted_until = stopped_at,
          completed_at = stopped_at,
          status = 'out_of_fuel'
      WHERE id = active_trip.id
        AND completed_at IS NULL;

      completed_count := completed_count + 1;$anchor$;
  IF position(v_anchor IN v_definition) = 0 THEN
    RAISE EXCEPTION 'PLANETARY_PROCESSOR_RESCUE_INSERT_ANCHOR_NOT_FOUND';
  END IF;
  v_replacement := $replacement$      UPDATE public.ship_planetary_travels
      SET fuel_consumed = new_consumed,
          fuel_accounted_until = stopped_at,
          completed_at = stopped_at,
          status = 'out_of_fuel'
      WHERE id = active_trip.id
        AND completed_at IS NULL;

      INSERT INTO public.ship_rescue_missions (
        travel_id, ship_id, stranded_player_id,
        system_x, system_y, system_z,
        reference_planet_number, side, coordinate,
        position_x, position_y, stranded_at
      )
      VALUES (
        active_trip.id, active_trip.ship_id, current_ship.player_id,
        active_trip.system_x, active_trip.system_y, active_trip.system_z,
        rescue_reference_planet, rescue_side, rescue_coordinate,
        round(stopped_x, 8), round(stopped_y, 8), stopped_at
      )
      ON CONFLICT (travel_id) DO NOTHING;

      completed_count := completed_count + 1;$replacement$;
  v_definition := replace(v_definition, v_anchor, v_replacement);

  EXECUTE v_definition;
END;
$patch_planetary_travel_processor$;

DO $patch_planetary_mission_board$
DECLARE
  v_definition text;
  v_anchor text;
  v_replacement text;
BEGIN
  v_definition := pg_get_functiondef(
    'private.get_planetary_demand_board()'::regprocedure
  );

  v_anchor := $anchor$  v_active_missions jsonb;
BEGIN$anchor$;
  IF position(v_anchor IN v_definition) = 0 THEN
    RAISE EXCEPTION 'MISSION_BOARD_DECLARATION_ANCHOR_NOT_FOUND';
  END IF;
  v_replacement := $replacement$  v_active_missions jsonb;
  v_available_rescue_missions jsonb;
BEGIN$replacement$;
  v_definition := replace(v_definition, v_anchor, v_replacement);

  v_anchor := $anchor$  RETURN jsonb_build_object(
    'system',$anchor$;
  IF position(v_anchor IN v_definition) = 0 THEN
    RAISE EXCEPTION 'MISSION_BOARD_RESCUE_QUERY_ANCHOR_NOT_FOUND';
  END IF;
  v_replacement := $replacement$  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', r.id,
        'ship_name', stranded_ship.name,
        'reference_planet_number', r.reference_planet_number,
        'reference_planet_name', reference_planet.name,
        'coordinate', r.coordinate,
        'side', r.side,
        'stranded_at', r.stranded_at
      )
      ORDER BY r.stranded_at, r.id
    ),
    '[]'::jsonb
  )
  INTO v_available_rescue_missions
  FROM public.ship_rescue_missions AS r
  JOIN public.ships AS stranded_ship ON stranded_ship.id = r.ship_id
  JOIN public.planets AS reference_planet
    ON reference_planet.system_x = r.system_x
   AND reference_planet.system_y = r.system_y
   AND reference_planet.system_z = r.system_z
   AND reference_planet.planet_number = r.reference_planet_number
  WHERE r.status = 'available'
    AND r.stranded_player_id <> v_user_id
    AND r.system_x = v_ship.x
    AND r.system_y = v_ship.y
    AND r.system_z = v_ship.z;

  RETURN jsonb_build_object(
    'system',$replacement$;
  v_definition := replace(v_definition, v_anchor, v_replacement);

  v_anchor := $anchor$    'active_missions', v_active_missions,
    'active_missions_count',$anchor$;
  IF position(v_anchor IN v_definition) = 0 THEN
    RAISE EXCEPTION 'MISSION_BOARD_RESCUE_RESULT_ANCHOR_NOT_FOUND';
  END IF;
  v_replacement := $replacement$    'active_missions', v_active_missions,
    'available_rescue_missions', v_available_rescue_missions,
    'active_missions_count',$replacement$;
  v_definition := replace(v_definition, v_anchor, v_replacement);

  EXECUTE v_definition;
END;
$patch_planetary_mission_board$;

DO $remove_zero_fuel_departure_guard$
DECLARE
  v_definition text;
  v_anchor text := $anchor$
  IF current_ship.fuel <= 0 THEN
    RAISE EXCEPTION 'NO_FUEL_TO_MOVE' USING ERRCODE = '22023';
  END IF;

$anchor$;
BEGIN
  v_definition := pg_get_functiondef(
    'private.start_planetary_travel(smallint)'::regprocedure
  );

  IF position(v_anchor IN v_definition) = 0 THEN
    RAISE EXCEPTION 'PLANETARY_ZERO_FUEL_GUARD_NOT_FOUND';
  END IF;

  v_definition := replace(
    v_definition,
    v_anchor,
    '  -- Fuel shortages are resolved during the flight by the server tick.' || chr(10) || chr(10)
  );
  EXECUTE v_definition;
END;
$remove_zero_fuel_departure_guard$;
