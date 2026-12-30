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
          'probe_capacity', LEAST(5, GREATEST(0, COALESCE(NULLIF(c.properties->>'probe_capacity', '')::integer, 0))),
          'supported_probe_types', COALESCE(c.properties->'supported_probe_types', '[]'::jsonb),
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


NOTIFY pgrst, 'reload schema';
