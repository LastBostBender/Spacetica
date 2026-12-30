-- Track the actual fuel type in the ship tank and validate compatibility when changing engines.
ALTER TABLE public.ships
  ADD COLUMN IF NOT EXISTS fuel_type text;

COMMENT ON COLUMN public.ships.fuel_type IS
  'Fuel type currently held in the ship tank. A tank contains one fuel type at a time; NULL when empty.';

-- Infer the legacy tank type only when the installed engine has exactly one accepted type.
UPDATE public.ships AS s
SET fuel_type = (
  SELECT c.accepted_fuel_types[1]
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = s.id
    AND c.family = 'engine'
    AND cardinality(c.accepted_fuel_types) = 1
  ORDER BY m.installed_at, m.id
  LIMIT 1
)
WHERE s.fuel > 0
  AND s.fuel_type IS NULL;

CREATE OR REPLACE FUNCTION private.install_ship_module(p_module_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  s public.ships%ROWTYPE;
  packaged public.ship_module_inventory%ROWTYPE;
  c public.ship_module_catalog%ROWTYPE;
  primary_engine public.ship_modules%ROWTYPE;
  engine_count integer := 0;
  old_engine_physical numeric(12,2) := 0;
  old_engine_packaged numeric(12,2) := 0;
  occupied numeric(12,2) := 0;
  used_cargo numeric(12,2) := 0;
  used_after numeric(12,2) := 0;
  next_cargo numeric(12,2) := 0;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO s
  FROM public.ships
  WHERE player_id = uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT * INTO packaged
  FROM public.ship_module_inventory
  WHERE id = p_module_id
    AND ship_id = s.id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PACKAGED_MODULE_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO c
  FROM public.ship_module_catalog
  WHERE module_code = packaged.module_code
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MODULE_NOT_AVAILABLE' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(SUM(catalog.physical_volume_m3), 0)
  INTO occupied
  FROM public.ship_modules AS installed
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = installed.module_code
  WHERE installed.ship_id = s.id;

  used_cargo := private.ship_used_cargo_volume(s.id);

  IF c.family = 'engine' THEN
    SELECT
      COUNT(*)::integer,
      COALESCE(SUM(catalog.physical_volume_m3), 0),
      COALESCE(SUM(catalog.packaged_volume_m3), 0)
    INTO engine_count, old_engine_physical, old_engine_packaged
    FROM public.ship_modules AS installed
    JOIN public.ship_module_catalog AS catalog
      ON catalog.module_code = installed.module_code
    WHERE installed.ship_id = s.id
      AND catalog.family = 'engine';

    IF s.fuel > c.fuel_capacity THEN
      RAISE EXCEPTION 'INSUFFICIENT_ENGINE_FUEL_CAPACITY'
        USING ERRCODE = '23514';
    END IF;

    IF s.fuel > 0 AND s.fuel_type IS NULL THEN
      RAISE EXCEPTION 'SHIP_FUEL_TYPE_UNKNOWN'
        USING ERRCODE = '23514';
    END IF;

    IF s.fuel > 0 AND NOT (
      s.fuel_type = ANY(COALESCE(c.accepted_fuel_types, ARRAY[]::text[]))
    ) THEN
      RAISE EXCEPTION 'FUEL_NOT_COMPATIBLE_WITH_ENGINE'
        USING ERRCODE = '23514';
    END IF;

    IF occupied - old_engine_physical + c.physical_volume_m3 > s.hull_volume_m3 THEN
      RAISE EXCEPTION 'INSUFFICIENT_HULL_VOLUME' USING ERRCODE = '23514';
    END IF;

    used_after := used_cargo - c.packaged_volume_m3 + old_engine_packaged;
    IF used_after > s.cargo_capacity_m3 THEN
      RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
    END IF;

    IF engine_count > 0 THEN
      SELECT installed.*
      INTO primary_engine
      FROM public.ship_modules AS installed
      JOIN public.ship_module_catalog AS catalog
        ON catalog.module_code = installed.module_code
      WHERE installed.ship_id = s.id
        AND catalog.family = 'engine'
      ORDER BY installed.installed_at, installed.id
      LIMIT 1
      FOR UPDATE OF installed;

      INSERT INTO public.ship_module_inventory (id, ship_id, module_code)
      SELECT installed.id, installed.ship_id, installed.module_code
      FROM public.ship_modules AS installed
      JOIN public.ship_module_catalog AS catalog
        ON catalog.module_code = installed.module_code
      WHERE installed.ship_id = s.id
        AND catalog.family = 'engine';

      DELETE FROM public.ship_modules AS installed
      USING public.ship_module_catalog AS catalog
      WHERE installed.ship_id = s.id
        AND catalog.module_code = installed.module_code
        AND catalog.family = 'engine'
        AND installed.id <> primary_engine.id;

      UPDATE public.ship_modules
      SET id = packaged.id,
          module_code = packaged.module_code,
          installed_at = clock_timestamp()
      WHERE id = primary_engine.id
        AND ship_id = s.id;

      DELETE FROM public.ship_module_inventory
      WHERE id = packaged.id
        AND ship_id = s.id;
    ELSE
      INSERT INTO public.ship_modules (id, ship_id, module_code)
      VALUES (packaged.id, s.id, packaged.module_code);

      DELETE FROM public.ship_module_inventory
      WHERE id = packaged.id
        AND ship_id = s.id;
    END IF;

  ELSE
    IF occupied + c.physical_volume_m3 > s.hull_volume_m3 THEN
      RAISE EXCEPTION 'INSUFFICIENT_HULL_VOLUME' USING ERRCODE = '23514';
    END IF;

    IF c.family = 'cargo_bay' AND NOT EXISTS (
      SELECT 1
      FROM public.ship_modules AS installed
      JOIN public.ship_module_catalog AS catalog
        ON catalog.module_code = installed.module_code
      WHERE installed.ship_id = s.id
        AND catalog.family = 'cargo_bay'
    ) THEN
      next_cargo := s.cargo_capacity_m3 + c.cargo_capacity_m3;
      IF used_cargo > next_cargo THEN
        RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
      END IF;
    END IF;

    INSERT INTO public.ship_modules (id, ship_id, module_code)
    VALUES (packaged.id, s.id, packaged.module_code);

    DELETE FROM public.ship_module_inventory
    WHERE id = packaged.id
      AND ship_id = s.id;
  END IF;

  SELECT * INTO s
  FROM public.ships
  WHERE id = s.id;

  SELECT COALESCE(SUM(catalog.physical_volume_m3), 0)
  INTO occupied
  FROM public.ship_modules AS installed
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = installed.module_code
  WHERE installed.ship_id = s.id;

  RETURN jsonb_build_object(
    'module_id', packaged.id,
    'module_code', c.module_code,
    'module_name', c.name,
    'replaced_engine_count', CASE WHEN c.family = 'engine' THEN engine_count ELSE 0 END,
    'occupied_module_volume_m3', occupied,
    'hull_volume_m3', s.hull_volume_m3,
    'free_module_volume_m3', s.hull_volume_m3 - occupied
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.unpack_ship_fuel(p_good_code text, p_quantity integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_inventory_quantity integer;
  v_fuel_added numeric;
  v_new_fuel numeric;
  v_compatible boolean;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 1000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);

  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error', v_preparation.error_code);
  END IF;

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id = v_preparation.ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_preparation.travel_type = 'docked'
     AND NOT private.market_ship_is_docked(v_ship.id) THEN
    RETURN jsonb_build_object('error', 'SHIP_NOT_DOCKED_AT_PLANET');
  END IF;

  SELECT g.* INTO v_good
  FROM public.goods AS g
  WHERE g.code = p_good_code
    AND g.functional_type = 'fuel';

  IF NOT FOUND OR v_good.fuel_type IS NULL OR v_good.fuel_units_per_item IS NULL THEN
    RAISE EXCEPTION 'GOOD_IS_NOT_A_FUEL' USING ERRCODE = '22023';
  END IF;

  -- Fuel compatibility is catalog-driven for every engine module.
  -- Future engine types and fuel goods can be added through catalog data only.
  SELECT EXISTS (
    SELECT 1
    FROM public.ship_modules AS m
    JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
    WHERE m.ship_id = v_ship.id
      AND c.family = 'engine'
      AND v_good.fuel_type = ANY(COALESCE(c.accepted_fuel_types, ARRAY[]::text[]))
  ) INTO v_compatible;

  IF NOT v_compatible THEN
    RAISE EXCEPTION 'FUEL_NOT_COMPATIBLE_WITH_ENGINE' USING ERRCODE = '55000';
  END IF;

  IF v_ship.fuel > 0 AND v_ship.fuel_type IS NULL THEN
    RAISE EXCEPTION 'SHIP_FUEL_TYPE_UNKNOWN' USING ERRCODE = '23514';
  END IF;

  IF v_ship.fuel > 0 AND v_ship.fuel_type <> v_good.fuel_type THEN
    RAISE EXCEPTION 'FUEL_TYPE_MISMATCH' USING ERRCODE = '23514';
  END IF;

  SELECT i.quantity INTO v_inventory_quantity
  FROM public.ship_inventory AS i
  WHERE i.ship_id = v_ship.id
    AND i.good_code = v_good.code
  FOR UPDATE;

  IF NOT FOUND OR v_inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;

  v_fuel_added := p_quantity * v_good.fuel_units_per_item;
  v_new_fuel := v_ship.fuel + v_fuel_added;

  IF v_new_fuel > v_ship.max_fuel THEN
    RAISE EXCEPTION 'INSUFFICIENT_ENGINE_FUEL_CAPACITY' USING ERRCODE = '23514';
  END IF;

  IF v_inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory
    WHERE ship_id = v_ship.id AND good_code = v_good.code;
  ELSE
    UPDATE public.ship_inventory
    SET quantity = quantity - p_quantity, updated_at = clock_timestamp()
    WHERE ship_id = v_ship.id AND good_code = v_good.code;
  END IF;

  UPDATE public.ships
  SET fuel = v_new_fuel,
      fuel_type = v_good.fuel_type
  WHERE id = v_ship.id;

  IF v_preparation.travel_type = 'planetary' THEN
    UPDATE public.ship_planetary_travels
    SET fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at)
    WHERE id = v_preparation.trip_id AND completed_at IS NULL;
  ELSIF v_preparation.travel_type = 'interplanetary' THEN
    UPDATE public.ship_interplanetary_travels
    SET fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at)
    WHERE id = v_preparation.trip_id AND completed_at IS NULL;
  END IF;

  IF v_preparation.trip_id IS NOT NULL THEN
    PERFORM private.reschedule_ship_travel_tick(
      v_preparation.trip_id,
      v_preparation.travel_type
    );
  END IF;

  RETURN jsonb_build_object(
    'good_code', v_good.code,
    'quantity_consumed', p_quantity,
    'fuel_added', v_fuel_added,
    'fuel', v_new_fuel,
    'max_fuel', v_ship.max_fuel,
    'inventory_quantity', v_inventory_quantity - p_quantity
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.process_interplanetary_travel_ticks(p_player_id uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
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
  rescue_side text;
  rescue_coordinate text;
  origin_coordinate text;
  destination_coordinate text;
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

    -- Fuel consumption follows the actual trip duration, including the system's ring scale.
    new_consumed := CASE
      WHEN total_seconds > 0 THEN LEAST(
        total_fuel,
        active_trip.fuel_consumed + elapsed_seconds * total_fuel / total_seconds
      )
      ELSE total_fuel
    END;
    fuel_delta := GREATEST(0, new_consumed - active_trip.fuel_consumed);

    IF new_consumed < total_fuel
       AND fuel_delta >= current_ship.fuel THEN
      -- Stop at the exact point where the remaining fuel is exhausted.
      new_consumed := active_trip.fuel_consumed + current_ship.fuel;
      progress := CASE
        WHEN total_fuel > 0 THEN LEAST(1, new_consumed / total_fuel)
        ELSE 1
      END;
      stopped_at := active_trip.departed_at
        + make_interval(secs => (total_seconds * progress)::double precision);

      -- Resolve the last grid cell reached on this route. Outbound legs start
      -- at the planetary center; relocations start at the ship's persisted cell;
      -- return legs move from their origin cell back toward the planetary center.
      origin_coordinate := CASE
        WHEN active_trip.direction = 'outbound' THEN NULL
        WHEN active_trip.direction = 'returning' THEN active_trip.coordinate
        ELSE current_ship.local_zone_coordinate
      END;
      destination_coordinate := CASE
        WHEN active_trip.direction = 'returning' THEN NULL
        ELSE active_trip.coordinate
      END;

      SELECT position.side, position.coordinate
      INTO rescue_side, rescue_coordinate
      FROM private.interplanetary_drift_position(
        active_trip.direction,
        origin_coordinate,
        destination_coordinate,
        progress
      ) AS position;

      UPDATE public.ships
      SET fuel = 0,
          fuel_type = NULL,
          local_zone_side = rescue_side,
          local_zone_coordinate = rescue_coordinate,
          local_zone_trip_id = active_trip.id
      WHERE id = active_trip.ship_id;

      UPDATE public.ship_interplanetary_travels
      SET fuel_consumed = new_consumed,
          fuel_accounted_until = stopped_at,
          completed_at = stopped_at,
          status = 'out_of_fuel'
      WHERE id = active_trip.id
        AND completed_at IS NULL;

      INSERT INTO public.ship_rescue_missions (
        interplanetary_travel_id,
        ship_id,
        stranded_player_id,
        system_x,
        system_y,
        system_z,
        reference_planet_number,
        side,
        coordinate,
        position_x,
        position_y,
        stranded_at
      )
      VALUES (
        active_trip.id,
        active_trip.ship_id,
        current_ship.player_id,
        active_trip.system_x,
        active_trip.system_y,
        active_trip.system_z,
        active_trip.origin_planet,
        rescue_side,
        rescue_coordinate,
        NULL,
        NULL,
        stopped_at
      )
      ON CONFLICT (interplanetary_travel_id) DO NOTHING;

      completed_count := completed_count + 1;
    ELSE
      UPDATE public.ships
      SET fuel = GREATEST(0, fuel - fuel_delta),
          fuel_type = CASE
            WHEN GREATEST(0, fuel - fuel_delta) <= 0 THEN NULL
            ELSE fuel_type
          END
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

CREATE OR REPLACE FUNCTION private.process_planetary_travel_ticks(p_player_id uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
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
  stopped_x numeric;
  stopped_y numeric;
  rescue_reference_planet smallint;
  rescue_side text;
  rescue_coordinate text;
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
    total_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (
        active_trip.arrives_at - active_trip.departed_at
      ))::numeric
    );
    total_fuel := active_trip.fuel_cost;

    -- Consume the projected route cost evenly across its actual duration.
    -- This keeps depletion aligned with arrival time for every universe ring.
    new_consumed := CASE
      WHEN total_seconds > 0 THEN LEAST(
        total_fuel,
        active_trip.fuel_consumed
          + elapsed_seconds * total_fuel / total_seconds
      )
      ELSE total_fuel
    END;
    fuel_delta := GREATEST(0, new_consumed - active_trip.fuel_consumed);

    IF new_consumed < total_fuel
       AND fuel_delta >= current_ship.fuel THEN
      -- The ship reaches zero fuel before arrival. Freeze its exact route point.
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

      UPDATE public.ships
      SET fuel = 0,
          fuel_type = NULL,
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

      INSERT INTO public.ship_rescue_missions (
        travel_id,
        ship_id,
        stranded_player_id,
        system_x,
        system_y,
        system_z,
        reference_planet_number,
        side,
        coordinate,
        position_x,
        position_y,
        stranded_at
      )
      VALUES (
        active_trip.id,
        active_trip.ship_id,
        current_ship.player_id,
        active_trip.system_x,
        active_trip.system_y,
        active_trip.system_z,
        rescue_reference_planet,
        rescue_side,
        rescue_coordinate,
        round(stopped_x, 8),
        round(stopped_y, 8),
        stopped_at
      )
      ON CONFLICT (travel_id) DO NOTHING;

      completed_count := completed_count + 1;
    ELSE
      UPDATE public.ships
      SET fuel = GREATEST(0, fuel - fuel_delta),
          fuel_type = CASE
            WHEN GREATEST(0, fuel - fuel_delta) <= 0 THEN NULL
            ELSE fuel_type
          END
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

CREATE OR REPLACE FUNCTION public.get_ship_loadout()
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_occupied_volume numeric(8,2);
  v_used_cargo numeric(12,2);
  v_modules jsonb;
  v_packaged_modules jsonb;
  v_cargo_items jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(SUM(c.physical_volume_m3), 0)
  INTO v_occupied_volume
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = v_ship.id;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', m.id,
        'module_code', c.module_code,
        'family', c.family,
        'name', c.name,
        'tier', c.tier,
        'physical_volume_m3', c.physical_volume_m3,
        'packaged_volume_m3', c.packaged_volume_m3,
        'generation', c.generation,
        'cargo_capacity_m3', c.cargo_capacity_m3,
        'fuel_capacity', c.fuel_capacity,
        'food_capacity', c.food_capacity,
        'water_capacity', c.water_capacity,
        'crew_capacity', c.crew_capacity,
        'accepted_fuel_types', c.accepted_fuel_types,
        'properties', c.properties
      )
      ORDER BY c.family, m.installed_at, m.id
    ),
    '[]'::jsonb
  )
  INTO v_modules
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = v_ship.id;

  SELECT COALESCE(
    jsonb_agg(jsonb_build_object(
      'id', inventory.id,
      'module_code', c.module_code,
      'family', c.family,
      'name', c.name,
      'tier', c.tier,
      'generation', c.generation,
      'physical_volume_m3', c.physical_volume_m3,
      'packaged_volume_m3', c.packaged_volume_m3,
      'cargo_capacity_m3', c.cargo_capacity_m3,
      'fuel_capacity', c.fuel_capacity,
      'food_capacity', c.food_capacity,
      'water_capacity', c.water_capacity,
      'crew_capacity', c.crew_capacity,
      'accepted_fuel_types', c.accepted_fuel_types,
      'properties', c.properties
    ) ORDER BY c.family, inventory.packaged_at, inventory.id),
    '[]'::jsonb
  )
  INTO v_packaged_modules
  FROM public.ship_module_inventory AS inventory
  JOIN public.ship_module_catalog AS c ON c.module_code = inventory.module_code
  WHERE inventory.ship_id = v_ship.id;

  SELECT private.ship_used_cargo_volume(v_ship.id)
  INTO v_used_cargo;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'good_code', g.code,
        'name', g.name,
        'branch', g.branch,
        'functional_type', g.functional_type,
        'fuel_type', g.fuel_type,
        'fuel_units_per_item', g.fuel_units_per_item,
        'category', g.category,
        'food_units_per_item', g.food_units_per_item,
        'water_units_per_item', g.water_units_per_item,
        'quantity', i.quantity,
        'cargo_volume_m3', g.cargo_volume_m3,
        'total_volume_m3', i.quantity * g.cargo_volume_m3
      )
      ORDER BY g.name
    ),
    '[]'::jsonb
  )
  INTO v_cargo_items
  FROM public.ship_inventory AS i
  JOIN public.goods AS g ON g.code = i.good_code
  WHERE i.ship_id = v_ship.id;

  RETURN jsonb_build_object(
    'physical', jsonb_build_object(
      'hull_volume_m3', v_ship.hull_volume_m3,
      'occupied_volume_m3', v_occupied_volume,
      'free_volume_m3', v_ship.hull_volume_m3 - v_occupied_volume
    ),
    'modules', v_modules,
    'packaged_modules', v_packaged_modules,
    'cargo', jsonb_build_object(
      'capacity_m3', v_ship.cargo_capacity_m3,
      'used_m3', v_used_cargo,
      'free_m3', v_ship.cargo_capacity_m3 - v_used_cargo,
      'items', v_cargo_items
    ),
    'fuel', jsonb_build_object(
      'current', v_ship.fuel,
      'maximum', v_ship.max_fuel,
      'fuel_type', v_ship.fuel_type
    ),
    'food', jsonb_build_object(
      'current', v_ship.food,
      'maximum', v_ship.max_food
    ),
    'water', jsonb_build_object(
      'current', v_ship.water,
      'maximum', v_ship.max_water
    )
  );
END;
$function$;
