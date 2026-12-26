UPDATE public.goods
SET sales_channel = 'market'
WHERE code = 'petreoro'
  AND category = 'fuel'
  AND functional_type = 'fuel';

DO $$
DECLARE
  v_count integer;
BEGIN
  SELECT count(*) INTO v_count
  FROM public.goods
  WHERE code = 'petreoro'
    AND category = 'fuel'
    AND functional_type = 'fuel'
    AND fuel_type IS NOT NULL
    AND sales_channel = 'market'
    AND market_buyable;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'PETREORO_MARKET_CLASSIFICATION_INVALID';
  END IF;
END;
$$;

ALTER TABLE public.goods
  ADD CONSTRAINT goods_essential_market_channel_check
  CHECK (
    (category <> 'food' AND functional_type NOT IN ('water', 'fuel'))
    OR sales_channel = 'market'
  );

ALTER TABLE public.goods
  ADD CONSTRAINT goods_fuel_classification_check
  CHECK (
    (category <> 'fuel' OR (functional_type = 'fuel' AND fuel_type IS NOT NULL))
    AND (functional_type <> 'fuel' OR category = 'fuel')
  );

CREATE OR REPLACE FUNCTION private.get_planet_market()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_planet public.planets%ROWTYPE;
  v_used_cargo numeric(16,9);
  v_market_treasury_credits bigint := 0;
  v_goods jsonb;
  v_sell_goods jsonb;
  v_transactions jsonb;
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

  -- Goods the NPC sells to the player.
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'code', g.code,
        'name', g.name,
        'branch', g.branch,
        'category', g.category,
        'quantity_unit', g.quantity_unit,
        'physical_state', g.physical_state,
        'bulk_density_kg_m3', g.bulk_density_kg_m3,
        'food_units_per_item', g.food_units_per_item,
        'cargo_volume_m3', g.cargo_volume_m3,
        'purchase_capacity_quantity', private.ship_good_purchase_capacity(v_ship.id, g.code),
        'reference_price_credits', price_data.reference_price_credits,
        'catalog_reference_price_credits', g.reference_price_credits,
        'price_reference_source', price_data.price_reference_source,
        'vocation_modifier', price_data.vocation_modifier,
        'buy_price_credits', price_data.npc_sell_to_player_price_credits,
        'sell_price_credits', price_data.npc_buy_from_player_price_credits,
        'inventory_quantity', private.ship_sellable_good_quantity(v_ship.id, g.code),
        'inventory_volume_m3', COALESCE(i.quantity, 0) * g.cargo_volume_m3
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
  CROSS JOIN LATERAL private.calculate_market_prices(
    g.reference_price_credits,
    g.branch,
    v_planet.vocation,
    v_planet.secondary_vocations,
    NULL
  ) AS price_data
  WHERE g.sales_channel = 'market'
    AND g.market_buyable
    AND (
      (
        v_planet.vocation = 'neutral'
        AND (g.category = 'food' OR g.functional_type IN ('water', 'fuel'))
      )
      OR
      (
        v_planet.vocation <> 'neutral'
        AND (
          g.branch = v_planet.vocation
          OR g.branch = ANY(COALESCE(v_planet.secondary_vocations, ARRAY[]::text[]))
        )
      )
    );

  -- Goods the NPC buys from the player. Neutral planets never buy.
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'code', g.code,
        'name', g.name,
        'branch', g.branch,
        'category', g.category,
        'quantity_unit', g.quantity_unit,
        'physical_state', g.physical_state,
        'bulk_density_kg_m3', g.bulk_density_kg_m3,
        'food_units_per_item', g.food_units_per_item,
        'cargo_volume_m3', g.cargo_volume_m3,
        'purchase_capacity_quantity', private.ship_good_purchase_capacity(v_ship.id, g.code),
        'reference_price_credits', price_data.reference_price_credits,
        'catalog_reference_price_credits', g.reference_price_credits,
        'price_reference_source', price_data.price_reference_source,
        'vocation_modifier', price_data.vocation_modifier,
        'buy_price_credits', price_data.npc_sell_to_player_price_credits,
        'sell_price_credits', price_data.npc_buy_from_player_price_credits,
        'inventory_quantity', private.ship_sellable_good_quantity(v_ship.id, g.code),
        'inventory_volume_m3', COALESCE(i.quantity, 0) * g.cargo_volume_m3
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
  CROSS JOIN LATERAL private.calculate_market_prices(
    g.reference_price_credits,
    g.branch,
    v_planet.vocation,
    v_planet.secondary_vocations,
    NULL
  ) AS price_data
  WHERE g.sales_channel = 'market'
    AND v_planet.vocation <> 'neutral'
    AND g.branch <> v_planet.vocation
    AND NOT (
      g.branch = ANY(COALESCE(v_planet.secondary_vocations, ARRAY[]::text[]))
    );

  SELECT COALESCE(
    jsonb_agg(to_jsonb(history_row) ORDER BY history_row.created_at DESC),
    '[]'::jsonb
  )
  INTO v_transactions
  FROM (
    SELECT
      t.id,
      t.side,
      g.name AS good_name,
      t.quantity,
      t.unit_price_credits,
      t.total_credits,
      t.cargo_volume_m3,
      t.created_at
    FROM public.market_transactions AS t
    JOIN public.goods AS g ON g.code = t.good_code
    WHERE t.ship_id = v_ship.id
    ORDER BY t.created_at DESC
    LIMIT 8
  ) AS history_row;

  RETURN jsonb_build_object(
    'credits', v_ship.credits,
    'cargo_capacity_m3', v_ship.cargo_capacity_m3,
    'used_cargo_m3', v_used_cargo,
    'free_cargo_m3', v_ship.cargo_capacity_m3 - v_used_cargo,
    'market_treasury_credits', v_market_treasury_credits,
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
    'transactions', v_transactions
  );
END;
$function$;

DO $migration$
DECLARE
  v_definition text;
  v_original text;
  v_replacement text;
BEGIN
  v_definition := pg_get_functiondef('private.buy_market_good(text,integer)'::regprocedure);

  v_original := $old$
  IF p.vocation <> 'neutral'
    AND g.branch <> p.vocation
    AND NOT (g.branch = ANY(p.secondary_vocations))
  THEN
    RAISE EXCEPTION 'GOOD_NOT_SOLD_AT_THIS_PLANET' USING ERRCODE = '55000';
  END IF;$old$;

  v_replacement := $new$
  IF p.vocation = 'neutral' THEN
    IF NOT (g.category = 'food' OR g.functional_type IN ('water', 'fuel')) THEN
      RAISE EXCEPTION 'GOOD_NOT_SOLD_AT_THIS_PLANET' USING ERRCODE = '55000';
    END IF;
  ELSIF NOT (
    g.branch = p.vocation
    OR g.branch = ANY(COALESCE(p.secondary_vocations, ARRAY[]::text[]))
  ) THEN
    RAISE EXCEPTION 'GOOD_NOT_SOLD_AT_THIS_PLANET' USING ERRCODE = '55000';
  END IF;$new$;

  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'NPC market buy RPC vocation guard not found';
  END IF;
  v_definition := replace(v_definition, v_original, v_replacement);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.sell_market_good(text,integer)'::regprocedure);

  v_original := $old$
  inventory_quantity := private.ship_sellable_good_quantity(s.id, g.code);$old$;
  v_replacement := $new$
  IF p.vocation = 'neutral' THEN
    RAISE EXCEPTION 'NPC_DOES_NOT_BUY_AT_NEUTRAL_PLANET' USING ERRCODE = '55000';
  END IF;

  IF g.branch = p.vocation
    OR g.branch = ANY(COALESCE(p.secondary_vocations, ARRAY[]::text[]))
  THEN
    RAISE EXCEPTION 'GOOD_NOT_BOUGHT_AT_THIS_PLANET' USING ERRCODE = '55000';
  END IF;

  inventory_quantity := private.ship_sellable_good_quantity(s.id, g.code);$new$;

  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'NPC market sell RPC vocation guard insertion point not found';
  END IF;
  v_definition := replace(v_definition, v_original, v_replacement);
  EXECUTE v_definition;
END;
$migration$;
