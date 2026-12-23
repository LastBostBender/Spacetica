CREATE OR REPLACE FUNCTION private.get_p2p_market()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship_id uuid;
  v_ship public.ships%ROWTYPE;
  v_context record;
  v_system public.systems%ROWTYPE;
  v_port public.planets%ROWTYPE;
  v_treasury public.bank_treasuries%ROWTYPE;
  v_goods jsonb;
  v_open_orders jsonb;
  v_my_orders jsonb;
  v_recent_fills jsonb;
  v_ship_at_market_port boolean := false;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.id INTO v_ship_id
  FROM public.ships AS s
  WHERE s.player_id = v_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE id = v_ship_id;

  SELECT * INTO v_context
  FROM private.bank_context_system(v_ship_id);

  SELECT * INTO v_system
  FROM public.systems
  WHERE x = v_context.system_x
    AND y = v_context.system_y
    AND z = v_context.system_z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'P2P_SYSTEM_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_port
  FROM public.planets
  WHERE system_x = v_system.x
    AND system_y = v_system.y
    AND system_z = v_system.z
    AND planet_number = v_system.jump_port_planet
    AND vocation = 'neutral';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'P2P_JUMP_PORT_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  v_ship_at_market_port :=
    private.market_ship_is_docked(v_ship.id)
    AND v_ship.x = v_system.x
    AND v_ship.y = v_system.y
    AND v_ship.z = v_system.z
    AND v_ship.planet_number = v_system.jump_port_planet;

  SELECT * INTO v_treasury
  FROM public.bank_treasuries
  WHERE system_x = v_system.x
    AND system_y = v_system.y
    AND system_z = v_system.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'code', g.code,
      'name', g.name,
      'branch', g.branch,
      'category', g.category,
      'generation', g.generation,
      'quantity_unit', g.quantity_unit,
      'physical_state', g.physical_state,
      'probe_type', g.probe_type,
      'available_quantity', private.p2p_market_sellable_quantity(v_ship.id, g.code)
    )
    ORDER BY g.name
  ), '[]'::jsonb)
  INTO v_goods
  FROM public.goods AS g;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'id', o.id,
      'side', o.side,
      'good_code', o.good_code,
      'good_name', g.name,
      'limit_price_credits', o.limit_price_credits,
      'quantity_remaining', o.quantity_remaining,
      'created_at', o.created_at,
      'is_own', o.player_id = v_user_id
    )
    ORDER BY
      o.good_code,
      CASE WHEN o.side = 'buy' THEN 0 ELSE 1 END,
      CASE WHEN o.side = 'buy' THEN -o.limit_price_credits END,
      CASE WHEN o.side = 'sell' THEN o.limit_price_credits END,
      o.created_at, o.id
  ), '[]'::jsonb)
  INTO v_open_orders
  FROM (
    SELECT *
    FROM public.p2p_market_orders
    WHERE system_x = v_system.x
      AND system_y = v_system.y
      AND system_z = v_system.z
      AND port_planet_number = v_system.jump_port_planet
      AND status = 'open'
      AND quantity_remaining > 0
    ORDER BY
      good_code,
      CASE WHEN side = 'buy' THEN 0 ELSE 1 END,
      CASE WHEN side = 'buy' THEN -limit_price_credits END,
      CASE WHEN side = 'sell' THEN limit_price_credits END,
      created_at, id
    LIMIT 250
  ) AS o
  JOIN public.goods AS g ON g.code = o.good_code;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'id', o.id,
      'system_x', o.system_x,
      'system_y', o.system_y,
      'system_z', o.system_z,
      'port_planet_number', o.port_planet_number,
      'can_cancel', v_ship_at_market_port
        AND o.system_x = v_system.x
        AND o.system_y = v_system.y
        AND o.system_z = v_system.z
        AND o.port_planet_number = v_system.jump_port_planet,
      'side', o.side,
      'good_code', o.good_code,
      'good_name', g.name,
      'limit_price_credits', o.limit_price_credits,
      'quantity_total', o.quantity_total,
      'quantity_remaining', o.quantity_remaining,
      'quantity_cancelled', o.quantity_cancelled,
      'escrow_credits', o.escrow_credits,
      'status', o.status,
      'created_at', o.created_at
    )
    ORDER BY o.created_at DESC
  ), '[]'::jsonb)
  INTO v_my_orders
  FROM (
    SELECT *
    FROM public.p2p_market_orders
    WHERE player_id = v_user_id
    ORDER BY created_at DESC
    LIMIT 60
  ) AS o
  JOIN public.goods AS g ON g.code = o.good_code;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'id', f.id,
      'good_code', f.good_code,
      'good_name', g.name,
      'quantity', f.quantity,
      'unit_price_credits', f.unit_price_credits,
      'gross_credits', f.gross_credits,
      'commission_credits', f.commission_credits,
      'seller_net_credits', f.seller_net_credits,
      'created_at', f.created_at,
      'side', CASE WHEN f.buyer_player_id = v_user_id THEN 'buy' ELSE 'sell' END
    )
    ORDER BY f.created_at DESC
  ), '[]'::jsonb)
  INTO v_recent_fills
  FROM (
    SELECT *
    FROM public.p2p_market_fills
    WHERE system_x = v_system.x
      AND system_y = v_system.y
      AND system_z = v_system.z
      AND (buyer_player_id = v_user_id OR seller_player_id = v_user_id)
    ORDER BY created_at DESC
    LIMIT 50
  ) AS f
  JOIN public.goods AS g ON g.code = f.good_code;

  RETURN jsonb_build_object(
    'ship_credits', v_ship.credits,
    'commission_rate_percent', v_treasury.deposit_interest_rate_percent,
    'ship_at_market_port', v_ship_at_market_port,
    'system', jsonb_build_object(
      'x', v_system.x,
      'y', v_system.y,
      'z', v_system.z,
      'name', v_system.name,
      'port_planet_number', v_port.planet_number,
      'port_planet_name', v_port.name
    ),
    'goods', v_goods,
    'open_orders', v_open_orders,
    'my_orders', v_my_orders,
    'recent_fills', v_recent_fills
  );
END;
$function$
