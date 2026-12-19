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
  v_is_galactic_port boolean := false;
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

  SELECT EXISTS (
    SELECT 1
    FROM public.systems AS system_row
    WHERE system_row.x = v_ship.x
      AND system_row.y = v_ship.y
      AND system_row.z = v_ship.z
      AND system_row.jump_port_planet = v_planet.planet_number
  )
  INTO v_is_galactic_port;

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
        'cargo_volume_m3', g.cargo_volume_m3,
        'purchase_capacity_quantity', private.ship_good_purchase_capacity(v_ship.id, g.code),
        'reference_price_credits', g.reference_price_credits,
        'vocation_modifier', price_data.modifier,
        'buy_price_credits',
          round(g.reference_price_credits * price_data.modifier * 1.10)::bigint,
        'inventory_quantity', private.ship_sellable_good_quantity(v_ship.id, g.code)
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
        'purchase_capacity_quantity', private.ship_good_purchase_capacity(v_ship.id, g.code),
        'buy_price_credits',
          round(g.reference_price_credits * price_data.modifier * 1.10)::bigint,
        'sell_price_credits',
          round(g.reference_price_credits * price_data.modifier * 0.90)::bigint,
        'inventory_quantity', private.ship_sellable_good_quantity(v_ship.id, g.code)
      )
      ORDER BY g.name
    ),
    '[]'::jsonb
  )
  INTO v_sell_goods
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
    AND (g.functional_type = 'fuel' OR g.branch = 'warfare')
    AND private.ship_sellable_good_quantity(v_ship.id, g.code) > 0;

  IF v_is_galactic_port THEN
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
          'fuel_capacity_unit', 'L',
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
      SELECT count(*)::integer AS quantity
      FROM public.ship_module_inventory AS packaged
      WHERE packaged.ship_id = v_ship.id
        AND packaged.module_code = c.module_code
    ) AS packaged ON true;
  ELSE
    v_modules := '[]'::jsonb;
  END IF;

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
      'secondary_vocations', v_planet.secondary_vocations,
      'is_galactic_port', v_is_galactic_port
    ),
    'goods', v_goods,
    'sell_goods', v_sell_goods,
    'modules', v_modules
  );
END;
$function$
;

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

  IF NOT EXISTS (
    SELECT 1
    FROM public.systems AS system_row
    WHERE system_row.x = s.x
      AND system_row.y = s.y
      AND system_row.z = s.z
      AND system_row.jump_port_planet = s.planet_number
  ) THEN
    RAISE EXCEPTION 'MODULE_PURCHASE_REQUIRES_GALACTIC_PORT'
      USING ERRCODE = '55000';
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
$function$
;

REVOKE ALL ON FUNCTION private.buy_ship_module(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.buy_ship_module(text) TO authenticated;

NOTIFY pgrst, 'reload schema';
