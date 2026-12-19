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
  v_used_cargo numeric(12,2);
  v_market_treasury_credits bigint := 0;
  v_goods jsonb;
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

  SELECT COALESCE(SUM(i.quantity * g.cargo_volume_m3), 0)
  INTO v_used_cargo
  FROM public.ship_inventory AS i
  JOIN public.goods AS g ON g.code = i.good_code
  WHERE i.ship_id = v_ship.id;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'code', g.code,
        'name', g.name,
        'branch', g.branch,
        'category', g.category,
        'food_units_per_item', g.food_units_per_item,
        'cargo_volume_m3', g.cargo_volume_m3,
        'reference_price_credits', g.reference_price_credits,
        'vocation_modifier', price_data.modifier,
        'buy_price_credits', round(g.reference_price_credits * price_data.modifier * 1.10)::bigint,
        'sell_price_credits', round(g.reference_price_credits * price_data.modifier * 0.90)::bigint,
        'inventory_quantity', COALESCE(i.quantity, 0),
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
  CROSS JOIN LATERAL (
    SELECT CASE
      WHEN v_planet.vocation = g.branch THEN 0.70::numeric
      WHEN v_planet.secondary_vocations[1] = g.branch THEN 0.85::numeric
      WHEN v_planet.secondary_vocations[2] = g.branch THEN 0.90::numeric
      ELSE 1.00::numeric
    END AS modifier
  ) AS price_data
  WHERE g.sales_channel = 'market';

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
    'transactions', v_transactions
  );
END;
$function$;
