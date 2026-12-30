
ALTER TABLE public.goods
  RENAME COLUMN fuel_units_per_item TO fuel_units_per_unit;

ALTER TABLE public.ships
  ADD COLUMN fuel_quantity_unit text NOT NULL DEFAULT 'L',
  ADD COLUMN fuel_units_per_unit numeric(18,8) NOT NULL DEFAULT 1;

UPDATE public.ships AS s
SET fuel_quantity_unit = g.quantity_unit,
    fuel_units_per_unit = g.fuel_units_per_unit
FROM public.goods AS g
WHERE g.functional_type = 'fuel'
  AND g.fuel_type = s.fuel_type;

ALTER TABLE public.ships
  ADD CONSTRAINT ships_fuel_profile_valid
  CHECK (
    fuel_quantity_unit = ANY (ARRAY['kg','L','unit','package']::text[])
    AND fuel_units_per_unit > 0
  );

COMMENT ON COLUMN public.ships.fuel IS
  'Current engine energy reserve, measured in internal fuel units (UF).';
COMMENT ON COLUMN public.ships.max_fuel IS
  'Maximum engine energy capacity in internal fuel units (UF), provided by installed engine modules.';
COMMENT ON COLUMN public.ships.fuel_quantity_unit IS
  'Native physical quantity unit of the active or last-loaded fuel type (L, kg, unit, package).';
COMMENT ON COLUMN public.ships.fuel_units_per_unit IS
  'Internal fuel units (UF) supplied by one native quantity unit of fuel_quantity_unit.';
COMMENT ON COLUMN public.goods.fuel_units_per_unit IS
  'Internal fuel units (UF) contributed by one native quantity unit in goods.quantity_unit.';
COMMENT ON COLUMN public.ship_module_catalog.fuel_capacity IS
  'Maximum engine energy reserve in internal fuel units (UF).';
COMMENT ON COLUMN public.ship_planetary_travels.fuel_cost IS
  'Projected fuel energy cost for the trip in internal fuel units (UF).';
COMMENT ON COLUMN public.ship_planetary_travels.fuel_consumed IS
  'Fuel energy consumed during the trip in internal fuel units (UF).';
COMMENT ON COLUMN public.ship_interplanetary_travels.fuel_cost IS
  'Projected fuel energy cost for the trip in internal fuel units (UF).';
COMMENT ON COLUMN public.ship_interplanetary_travels.fuel_consumed IS
  'Fuel energy consumed during the trip in internal fuel units (UF).';

CREATE OR REPLACE FUNCTION private.get_ship_liquid_tanks(p_ship_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_payload jsonb;
BEGIN
  IF v_user_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.ships
    WHERE id = p_ship_id AND player_id = v_user_id
  ) THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id',m.id,
        'module_code',c.module_code,
        'name',c.name,
        'capacity_l',c.liquid_capacity_l,
        'good_code',contents.good_code,
        'good_name',g.name,
        'functional_type',g.functional_type,
        'fuel_type',g.fuel_type,
        'quantity_unit',g.quantity_unit,
        'fuel_units_per_unit',g.fuel_units_per_unit,
        'quantity_l',COALESCE(contents.quantity_l,0),
        'free_l',c.liquid_capacity_l-COALESCE(contents.quantity_l,0)
      )
      ORDER BY m.installed_at,m.id
    ),
    '[]'::jsonb
  )
  INTO v_payload
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code=m.module_code
  LEFT JOIN private.ship_liquid_tank_contents AS contents
    ON contents.ship_module_id=m.id
  LEFT JOIN public.goods AS g ON g.code=contents.good_code
  WHERE m.ship_id=p_ship_id AND c.family='liquid_tank';

  RETURN v_payload;
END;
$function$;

CREATE OR REPLACE FUNCTION private.transfer_liquid_tank_to_engine(p_module_id uuid, p_quantity numeric)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_module public.ship_module_catalog%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_tank private.ship_liquid_tank_contents%ROWTYPE;
  v_new_fuel numeric(14,8);
  v_fuel_added numeric(14,8);
  v_compatible boolean;
  v_remaining numeric(14,6);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 1000000
     OR p_quantity <> round(p_quantity, 3) THEN
    RAISE EXCEPTION 'INVALID_LIQUID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);
  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error', v_preparation.error_code);
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE id = v_preparation.ship_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT c.* INTO v_module
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.id = p_module_id
    AND m.ship_id = v_ship.id
    AND c.family = 'liquid_tank'
  FOR UPDATE OF m;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'LIQUID_TANK_NOT_INSTALLED' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_tank
  FROM private.ship_liquid_tank_contents
  WHERE ship_module_id = p_module_id
  FOR UPDATE;
  IF NOT FOUND OR v_tank.quantity_l < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_TANK_LIQUID' USING ERRCODE = '23514';
  END IF;

  SELECT * INTO v_good
  FROM public.goods
  WHERE code = v_tank.good_code
    AND physical_state = 'liquid'
    AND quantity_unit = 'L'
    AND functional_type = 'fuel';
  IF NOT FOUND OR v_good.fuel_type IS NULL OR v_good.fuel_units_per_unit IS NULL THEN
    RAISE EXCEPTION 'TANK_CONTENT_IS_NOT_FUEL' USING ERRCODE = '22023';
  END IF;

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

  v_fuel_added := p_quantity * v_good.fuel_units_per_unit;
  v_new_fuel := v_ship.fuel + v_fuel_added;
  IF v_new_fuel > v_ship.max_fuel THEN
    RAISE EXCEPTION 'INSUFFICIENT_ENGINE_FUEL_CAPACITY' USING ERRCODE = '23514';
  END IF;

  v_remaining := v_tank.quantity_l - p_quantity;
  IF v_remaining = 0 THEN
    DELETE FROM private.ship_liquid_tank_contents WHERE ship_module_id = p_module_id;
  ELSE
    UPDATE private.ship_liquid_tank_contents
    SET quantity_l = v_remaining, updated_at = clock_timestamp()
    WHERE ship_module_id = p_module_id;
  END IF;

  UPDATE public.ships
  SET fuel = v_new_fuel,
      fuel_type = v_good.fuel_type,
      fuel_quantity_unit = v_good.quantity_unit,
      fuel_units_per_unit = v_good.fuel_units_per_unit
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
      v_preparation.trip_id,v_preparation.travel_type
    );
  END IF;

  RETURN jsonb_build_object(
    'tank_module_id',p_module_id,
    'good_code',v_good.code,
    'quantity_transferred',p_quantity,
    'quantity_unit',v_good.quantity_unit,
    'fuel_added_uf',v_fuel_added,
    'tank_quantity_l',v_remaining,
    'fuel',v_new_fuel,
    'max_fuel',v_ship.max_fuel
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.unpack_ship_fuel(p_good_code text, p_quantity numeric)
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
  v_inventory_quantity numeric(14,6);
  v_fuel_added numeric(14,8);
  v_new_fuel numeric(14,8);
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

  IF NOT FOUND OR v_good.fuel_type IS NULL OR v_good.fuel_units_per_unit IS NULL THEN
    RAISE EXCEPTION 'GOOD_IS_NOT_A_FUEL' USING ERRCODE = '22023';
  END IF;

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

  v_fuel_added := p_quantity * v_good.fuel_units_per_unit;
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
      fuel_type = v_good.fuel_type,
      fuel_quantity_unit = v_good.quantity_unit,
      fuel_units_per_unit = v_good.fuel_units_per_unit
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
    'quantity_unit', v_good.quantity_unit,
    'fuel_added_uf', v_fuel_added,
    'fuel', v_new_fuel,
    'max_fuel', v_ship.max_fuel,
    'inventory_quantity', v_inventory_quantity - p_quantity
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
  v_used_cargo numeric(16,9);
  v_modules jsonb;
  v_packaged_modules jsonb;
  v_cargo_items jsonb;
  v_liquid_tanks jsonb;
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
        'fuel_capacity_unit', 'UF',
        'food_capacity', c.food_capacity,
        'water_capacity', c.water_capacity,
        'liquid_capacity_l', c.liquid_capacity_l,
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
      'fuel_capacity_unit', 'UF',
      'food_capacity', c.food_capacity,
      'water_capacity', c.water_capacity,
      'liquid_capacity_l', c.liquid_capacity_l,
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
        'quantity_unit', g.quantity_unit,
        'physical_state', g.physical_state,
        'bulk_density_kg_m3', g.bulk_density_kg_m3,
        'fuel_type', g.fuel_type,
        'fuel_units_per_unit', g.fuel_units_per_unit,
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

  SELECT private.get_ship_liquid_tanks(v_ship.id) INTO v_liquid_tanks;

  RETURN jsonb_build_object(
    'physical', jsonb_build_object(
      'hull_volume_m3', v_ship.hull_volume_m3,
      'occupied_volume_m3', v_occupied_volume,
      'free_volume_m3', v_ship.hull_volume_m3 - v_occupied_volume
    ),
    'modules', v_modules,
    'liquid_tanks', v_liquid_tanks,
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
      'fuel_type', v_ship.fuel_type,
      'quantity_unit', v_ship.fuel_quantity_unit,
      'fuel_units_per_unit', v_ship.fuel_units_per_unit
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

CREATE OR REPLACE FUNCTION private.get_planet_workshop()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_planet public.planets%ROWTYPE;
  v_used_cargo numeric(16,9);
  v_occupied_volume numeric(16,9);
  v_market_treasury_credits bigint := 0;
  v_goods jsonb;
  v_sell_goods jsonb;
  v_modules jsonb;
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

  IF NOT private.market_ship_is_docked(v_ship.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT p.*
  INTO v_planet
  FROM public.planets AS p
  WHERE p.system_x = v_ship.x
    AND p.system_y = v_ship.y
    AND p.system_z = v_ship.z
    AND p.planet_number = v_ship.planet_number;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_PLANET_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(MAX(t.treasury_credits), 0)::bigint
  INTO v_market_treasury_credits
  FROM public.bank_treasuries AS t
  WHERE t.system_x = v_ship.x
    AND t.system_y = v_ship.y
    AND t.system_z = v_ship.z;

  SELECT private.ship_used_cargo_volume(v_ship.id) INTO v_used_cargo;

  SELECT COALESCE(SUM(c.physical_volume_m3), 0)
  INTO v_occupied_volume
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = v_ship.id;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'code', g.code,
        'name', g.name,
        'branch', g.branch,
        'functional_type', g.functional_type,
        'quantity_unit', g.quantity_unit,
        'physical_state', g.physical_state,
        'bulk_density_kg_m3', g.bulk_density_kg_m3,
        'fuel_type', g.fuel_type,
        'fuel_units_per_unit', g.fuel_units_per_unit,
        'cargo_volume_m3', g.cargo_volume_m3,
        'reference_price_credits', g.reference_price_credits,
        'vocation_modifier', price_data.modifier,
        'buy_price_credits',
          round(g.reference_price_credits * price_data.modifier * 1.10)::bigint,
        'inventory_quantity', COALESCE(i.quantity, 0)
      )
      ORDER BY g.name
    ),
    '[]'::jsonb
  )
  INTO v_goods
  FROM public.goods AS g
  LEFT JOIN public.ship_inventory AS i
    ON i.ship_id = v_ship.id
   AND i.good_code = g.code
  CROSS JOIN LATERAL (
    SELECT CASE
      WHEN v_planet.vocation = g.branch THEN 0.70::numeric
      WHEN v_planet.secondary_vocations[1] = g.branch THEN 0.85::numeric
      WHEN v_planet.secondary_vocations[2] = g.branch THEN 0.90::numeric
      ELSE 1.00::numeric
    END AS modifier
  ) AS price_data
  WHERE g.sales_channel = 'workshop'
    AND (g.functional_type = 'fuel' OR g.branch = 'warfare');

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'code', g.code,
        'name', g.name,
        'branch', g.branch,
        'functional_type', g.functional_type,
        'quantity_unit', g.quantity_unit,
        'physical_state', g.physical_state,
        'bulk_density_kg_m3', g.bulk_density_kg_m3,
        'cargo_volume_m3', g.cargo_volume_m3,
        'buy_price_credits',
          round(g.reference_price_credits * price_data.modifier * 1.10)::bigint,
        'sell_price_credits',
          round(g.reference_price_credits * price_data.modifier * 0.90)::bigint,
        'inventory_quantity', i.quantity
      )
      ORDER BY g.name
    ),
    '[]'::jsonb
  )
  INTO v_sell_goods
  FROM public.goods AS g
  JOIN public.ship_inventory AS i
    ON i.ship_id = v_ship.id
   AND i.good_code = g.code
  CROSS JOIN LATERAL (
    SELECT CASE
      WHEN v_planet.vocation = g.branch THEN 0.70::numeric
      WHEN v_planet.secondary_vocations[1] = g.branch THEN 0.85::numeric
      WHEN v_planet.secondary_vocations[2] = g.branch THEN 0.90::numeric
      ELSE 1.00::numeric
    END AS modifier
  ) AS price_data
  WHERE g.sales_channel = 'workshop'
    AND (g.functional_type = 'fuel' OR g.branch = 'warfare')
    AND i.quantity > 0;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'module_code', c.module_code,
        'family', c.family,
        'name', c.name,
        'description', c.description,
        'tier', c.tier,
        'physical_volume_m3', c.physical_volume_m3,
        'packaged_volume_m3', c.packaged_volume_m3,
        'cargo_capacity_m3', c.cargo_capacity_m3,
        'fuel_capacity', c.fuel_capacity,
        'fuel_capacity_unit', 'UF',
        'food_capacity', c.food_capacity,
        'water_capacity', c.water_capacity,
        'liquid_capacity_l', c.liquid_capacity_l,
        'crew_capacity', c.crew_capacity,
        'accepted_fuel_types', c.accepted_fuel_types,
        'reference_price_credits', c.reference_price_credits,
        'buy_price_credits', round(c.reference_price_credits * 1.10)::bigint,
        'installed_quantity', COALESCE(installed.quantity, 0),
        'packaged_quantity', COALESCE(packaged.quantity, 0)
      )
      ORDER BY c.generation, c.family, c.tier, c.name
    ),
    '[]'::jsonb
  )
  INTO v_modules
  FROM public.ship_module_catalog AS c
  LEFT JOIN LATERAL (
    SELECT count(*)::integer AS quantity
    FROM public.ship_modules AS m
    WHERE m.ship_id = v_ship.id
      AND m.module_code = c.module_code
  ) AS installed ON true
  LEFT JOIN LATERAL (
    SELECT count(*)::integer AS quantity FROM public.ship_module_inventory AS packaged
    WHERE packaged.ship_id = v_ship.id AND packaged.module_code = c.module_code
  ) AS packaged ON true;

  RETURN jsonb_build_object(
    'credits', v_ship.credits,
    'cargo_capacity_m3', v_ship.cargo_capacity_m3,
    'used_cargo_m3', v_used_cargo,
    'free_cargo_m3', v_ship.cargo_capacity_m3 - v_used_cargo,
    'market_treasury_credits', v_market_treasury_credits,
    'hull_volume_m3', v_ship.hull_volume_m3,
    'occupied_module_volume_m3', v_occupied_volume,
    'free_module_volume_m3', v_ship.hull_volume_m3 - v_occupied_volume,
    'planet', jsonb_build_object(
      'name', v_planet.name,
      'system_x', v_planet.system_x,
      'system_y', v_planet.system_y,
      'system_z', v_planet.system_z,
      'planet_number', v_planet.planet_number,
      'vocation', v_planet.vocation,
      'secondary_vocations', v_planet.secondary_vocations
    ),
    'goods', v_goods,
    'sell_goods', v_sell_goods,
    'modules', v_modules
  );
END;
$function$;
