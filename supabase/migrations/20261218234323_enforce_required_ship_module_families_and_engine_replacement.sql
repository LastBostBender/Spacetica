-- Enforce required module families, one installed engine, and recoverable cargo-bay removal.

CREATE OR REPLACE FUNCTION private.ship_used_cargo_volume(p_ship_id uuid)
 RETURNS numeric
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT
    COALESCE((
      SELECT SUM(i.quantity * g.cargo_volume_m3)
      FROM public.ship_inventory AS i
      JOIN public.goods AS g ON g.code = i.good_code
      WHERE i.ship_id = p_ship_id
    ), 0)
    +
    COALESCE((
      SELECT SUM(c.packaged_volume_m3)
      FROM public.ship_module_inventory AS i
      JOIN public.ship_module_catalog AS c ON c.module_code = i.module_code
      WHERE i.ship_id = p_ship_id
        AND NOT (
          c.family = 'cargo_bay'
          AND NOT EXISTS (
            SELECT 1
            FROM public.ship_modules AS installed
            JOIN public.ship_module_catalog AS installed_catalog
              ON installed_catalog.module_code = installed.module_code
            WHERE installed.ship_id = p_ship_id
              AND installed_catalog.family = 'cargo_bay'
          )
          AND i.id = (
            SELECT recovery.id
            FROM public.ship_module_inventory AS recovery
            JOIN public.ship_module_catalog AS recovery_catalog
              ON recovery_catalog.module_code = recovery.module_code
            WHERE recovery.ship_id = p_ship_id
              AND recovery_catalog.family = 'cargo_bay'
            ORDER BY recovery.packaged_at, recovery.id
            LIMIT 1
          )
        )
    ), 0);
$function$;


CREATE OR REPLACE FUNCTION private.enforce_single_installed_engine()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  target_family text;
  excluded_id uuid;
BEGIN
  SELECT c.family
  INTO target_family
  FROM public.ship_module_catalog AS c
  WHERE c.module_code = NEW.module_code;

  IF target_family = 'engine' THEN
    IF TG_OP = 'UPDATE' THEN
      excluded_id := OLD.id;
    ELSE
      excluded_id := NEW.id;
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.ship_modules AS installed
      JOIN public.ship_module_catalog AS c
        ON c.module_code = installed.module_code
      WHERE installed.ship_id = NEW.ship_id
        AND c.family = 'engine'
        AND installed.id IS DISTINCT FROM excluded_id
    ) THEN
      RAISE EXCEPTION 'ENGINE_ALREADY_INSTALLED'
        USING ERRCODE = '23505';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;


CREATE OR REPLACE FUNCTION private.buy_ship_module(p_module_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_id_value uuid;
  initial_ship public.ships%ROWTYPE;
  s public.ships%ROWTYPE;
  c public.ship_module_catalog%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  used_cargo numeric(12,2);
  occupied_volume numeric(12,2);
  total bigint;
  spread bigint;
  packaged_id uuid;
  direct_install boolean := false;
  new_cargo_capacity numeric(12,2);
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_module_code IS NULL OR btrim(p_module_code) = '' THEN
    RAISE EXCEPTION 'INVALID_MODULE' USING ERRCODE = '22023';
  END IF;

  SELECT id INTO ship_id_value
  FROM public.ships
  WHERE player_id = uid;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO initial_ship
  FROM public.ships
  WHERE id = ship_id_value;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO t
  FROM public.bank_treasuries
  WHERE system_x = initial_ship.x
    AND system_y = initial_ship.y
    AND system_z = initial_ship.z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO s
  FROM public.ships
  WHERE id = ship_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF s.x <> initial_ship.x OR s.y <> initial_ship.y OR s.z <> initial_ship.z THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE = '40001';
  END IF;

  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT * INTO c
  FROM public.ship_module_catalog
  WHERE module_code = p_module_code
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MODULE_NOT_AVAILABLE_AT_ASTILLERO' USING ERRCODE = '22023';
  END IF;

  used_cargo := private.ship_used_cargo_volume(s.id);

  SELECT COALESCE(SUM(catalog.physical_volume_m3), 0)
  INTO occupied_volume
  FROM public.ship_modules AS installed
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = installed.module_code
  WHERE installed.ship_id = s.id;

  direct_install := c.family = 'cargo_bay'
    AND NOT EXISTS (
      SELECT 1
      FROM public.ship_modules AS installed
      JOIN public.ship_module_catalog AS catalog
        ON catalog.module_code = installed.module_code
      WHERE installed.ship_id = s.id
        AND catalog.family = 'cargo_bay'
    );

  IF direct_install THEN
    IF EXISTS (
      SELECT 1
      FROM public.ship_module_inventory AS inventory
      JOIN public.ship_module_catalog AS catalog
        ON catalog.module_code = inventory.module_code
      WHERE inventory.ship_id = s.id
        AND catalog.family = 'cargo_bay'
    ) THEN
      RAISE EXCEPTION 'CARGO_BAY_RECOVERY_MODULE_AVAILABLE'
        USING ERRCODE = '55000';
    END IF;

    IF occupied_volume + c.physical_volume_m3 > s.hull_volume_m3 THEN
      RAISE EXCEPTION 'INSUFFICIENT_HULL_VOLUME' USING ERRCODE = '23514';
    END IF;

    IF used_cargo > c.cargo_capacity_m3 THEN
      RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
    END IF;
  ELSE
    IF used_cargo + c.packaged_volume_m3 > s.cargo_capacity_m3 THEN
      RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
    END IF;
  END IF;

  total := round(c.reference_price_credits * 1.10)::bigint;
  spread := greatest(0, total - c.reference_price_credits);

  IF s.credits < total THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '23514';
  END IF;

  UPDATE public.ships
  SET credits = credits - total
  WHERE id = s.id;

  IF direct_install THEN
    INSERT INTO public.ship_modules (ship_id, module_code)
    VALUES (s.id, c.module_code)
    RETURNING id INTO packaged_id;
    new_cargo_capacity := c.cargo_capacity_m3;
  ELSE
    INSERT INTO public.ship_module_inventory (ship_id, module_code)
    VALUES (s.id, c.module_code)
    RETURNING id INTO packaged_id;
    new_cargo_capacity := s.cargo_capacity_m3;
  END IF;

  IF spread > 0 THEN
    UPDATE public.bank_treasuries
    SET treasury_credits = treasury_credits + spread,
        updated_at = clock_timestamp()
    WHERE system_x = s.x
      AND system_y = s.y
      AND system_z = s.z;
  END IF;

  INSERT INTO public.bank_transactions (
    system_x, system_y, system_z, player_id, ship_id, event_type,
    amount_credits, treasury_delta_credits, ship_delta_credits, metadata
  )
  VALUES (
    s.x, s.y, s.z, uid, s.id, 'ship_module_purchase',
    total, spread, -total,
    jsonb_build_object(
      'module_code', c.module_code,
      'module_name', c.name,
      'unit_price_credits', total,
      'channel', 'astillero',
      'packaged', NOT direct_install,
      'installed', direct_install
    )
  );

  RETURN jsonb_build_object(
    'module_id', packaged_id,
    'module_code', c.module_code,
    'module_name', c.name,
    'packaged', NOT direct_install,
    'installed', direct_install,
    'packaged_volume_m3', CASE WHEN direct_install THEN 0 ELSE c.packaged_volume_m3 END,
    'unit_price_credits', total,
    'total_credits', total,
    'credits', s.credits - total,
    'used_cargo_m3', used_cargo + CASE WHEN direct_install THEN 0 ELSE c.packaged_volume_m3 END,
    'cargo_capacity_m3', new_cargo_capacity,
    'free_cargo_m3', new_cargo_capacity - used_cargo
  );
END;
$function$;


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


CREATE OR REPLACE FUNCTION private.remove_ship_module(p_module_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  s public.ships%ROWTYPE;
  installed public.ship_modules%ROWTYPE;
  c public.ship_module_catalog%ROWTYPE;
  family_count integer := 0;
  used_before numeric(12,2) := 0;
  used_after numeric(12,2) := 0;
  next_cargo numeric(12,2) := 0;
  next_fuel integer;
  next_food integer;
  next_water integer;
  occupied_after numeric(12,2) := 0;
  is_last_cargo_bay boolean := false;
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

  SELECT * INTO installed
  FROM public.ship_modules
  WHERE id = p_module_id
    AND ship_id = s.id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INSTALLED_MODULE_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO c
  FROM public.ship_module_catalog
  WHERE module_code = installed.module_code
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MODULE_NOT_AVAILABLE' USING ERRCODE = 'P0002';
  END IF;

  SELECT COUNT(*)::integer
  INTO family_count
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND catalog.family = c.family;

  IF c.family <> 'cargo_bay' AND family_count <= 1 THEN
    RAISE EXCEPTION 'MODULE_FAMILY_REQUIRED'
      USING ERRCODE = '23514';
  END IF;

  used_before := private.ship_used_cargo_volume(s.id);
  is_last_cargo_bay := c.family = 'cargo_bay' AND family_count = 1;

  IF is_last_cargo_bay THEN
    -- The final cargo bay can be retained as a single recovery package,
    -- but no other goods or packaged modules may remain in a zero-capacity hold.
    IF used_before > 0 THEN
      RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
    END IF;
    used_after := 0;
  ELSE
    used_after := used_before + c.packaged_volume_m3;
  END IF;

  SELECT COALESCE(SUM(catalog.cargo_capacity_m3), 0)
  INTO next_cargo
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  IF used_after > next_cargo THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;

  SELECT
    GREATEST(1, COALESCE(SUM(catalog.fuel_capacity), 0))::integer,
    GREATEST(1, COALESCE(SUM(catalog.food_capacity), 0))::integer,
    GREATEST(1, COALESCE(SUM(catalog.water_capacity), 0))::integer
  INTO next_fuel, next_food, next_water
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  IF s.fuel > next_fuel OR s.food > next_food OR s.water > next_water THEN
    RAISE EXCEPTION 'MODULE_RESOURCE_CAPACITY_IN_USE' USING ERRCODE = '23514';
  END IF;

  SELECT COALESCE(SUM(catalog.physical_volume_m3), 0)
  INTO occupied_after
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  INSERT INTO public.ship_module_inventory (id, ship_id, module_code)
  VALUES (installed.id, s.id, installed.module_code);

  DELETE FROM public.ship_modules
  WHERE id = installed.id
    AND ship_id = s.id;

  SELECT * INTO s
  FROM public.ships
  WHERE id = s.id;

  RETURN jsonb_build_object(
    'module_id', installed.id,
    'module_code', c.module_code,
    'module_name', c.name,
    'packaged_volume_m3', CASE WHEN is_last_cargo_bay THEN 0 ELSE c.packaged_volume_m3 END,
    'used_cargo_m3', used_after,
    'cargo_capacity_m3', next_cargo,
    'free_cargo_m3', next_cargo - used_after,
    'occupied_module_volume_m3', occupied_after,
    'hull_volume_m3', s.hull_volume_m3,
    'free_module_volume_m3', s.hull_volume_m3 - occupied_after,
    'recovery_cargo_bay', is_last_cargo_bay
  );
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
      'maximum', v_ship.max_fuel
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


REVOKE ALL ON FUNCTION private.enforce_single_installed_engine() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS ship_modules_enforce_single_engine ON public.ship_modules;
CREATE TRIGGER ship_modules_enforce_single_engine
BEFORE INSERT OR UPDATE OF ship_id, module_code
ON public.ship_modules
FOR EACH ROW
EXECUTE FUNCTION private.enforce_single_installed_engine();

COMMENT ON FUNCTION private.ship_used_cargo_volume(uuid) IS
  'Counts goods and packaged modules in cargo. If no cargo bay is installed, one packaged cargo bay is reserved as a non-capacity recovery module.';
