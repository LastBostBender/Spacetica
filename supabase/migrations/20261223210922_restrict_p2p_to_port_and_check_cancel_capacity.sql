-- Restrict P2P publication/cancellation to the order's physical jump port.
-- Sell-order cancellation is atomic and requires capacity for the full remaining escrow.

CREATE OR REPLACE FUNCTION private.p2p_restore_good_stock(
  p_ship_id uuid,
  p_good_code text,
  p_quantity bigint
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_good public.goods%ROWTYPE;
BEGIN
  SELECT * INTO v_good
  FROM public.goods
  WHERE code = p_good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'P2P_GOOD_NOT_FOUND' USING ERRCODE = '22023';
  END IF;

  IF v_good.physical_state = 'liquid' AND v_good.quantity_unit = 'L' THEN
    PERFORM private.route_purchased_liquid(
      p_ship_id, p_good_code, p_quantity::numeric
    );
    RETURN;
  END IF;

  IF v_good.probe_type IS NOT NULL THEN
    IF p_quantity > 2147483647 THEN
      RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.ship_probe_inventory (
      ship_id, probe_code, quantity, updated_at
    )
    VALUES (
      p_ship_id, p_good_code, p_quantity::integer, clock_timestamp()
    )
    ON CONFLICT (ship_id, probe_code)
    DO UPDATE SET
      quantity = public.ship_probe_inventory.quantity + EXCLUDED.quantity,
      updated_at = EXCLUDED.updated_at;
    RETURN;
  END IF;

  INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
  VALUES (p_ship_id, p_good_code, p_quantity, clock_timestamp())
  ON CONFLICT (ship_id, good_code)
  DO UPDATE SET
    quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
    updated_at = EXCLUDED.updated_at;
END;
$function$;

CREATE OR REPLACE FUNCTION private.create_p2p_market_order(
  p_side text,
  p_good_code text,
  p_quantity bigint,
  p_limit_price_credits bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_system public.systems%ROWTYPE;
  v_port public.planets%ROWTYPE;
  v_treasury public.bank_treasuries%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_order public.p2p_market_orders%ROWTYPE;
  v_existing public.p2p_market_orders%ROWTYPE;
  v_cost bigint;
  v_matches integer := 0;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_side NOT IN ('buy', 'sell')
     OR p_good_code IS NULL
     OR p_quantity IS NULL OR p_quantity < 1 OR p_quantity > 10000000
     OR p_limit_price_credits IS NULL
     OR p_limit_price_credits < 1 OR p_limit_price_credits > 1000000000
     OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'INVALID_P2P_ORDER' USING ERRCODE = '22023';
  END IF;

  v_cost := p_quantity * p_limit_price_credits;

  SELECT * INTO v_existing
  FROM public.p2p_market_orders
  WHERE player_id = v_user_id AND request_id = p_request_id;

  IF FOUND THEN
    IF v_existing.side <> p_side
       OR v_existing.good_code <> p_good_code
       OR v_existing.quantity_total <> p_quantity
       OR v_existing.limit_price_credits <> p_limit_price_credits THEN
      RAISE EXCEPTION 'P2P_IDEMPOTENCY_KEY_REUSED' USING ERRCODE = '22023';
    END IF;
    RETURN jsonb_build_object(
      'order_id', v_existing.id,
      'status', v_existing.status,
      'quantity_remaining', v_existing.quantity_remaining,
      'escrow_credits', v_existing.escrow_credits,
      'duplicate_request', true,
      'matches', 0
    );
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE player_id = v_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.market_ship_is_docked(v_ship.id) THEN
    RAISE EXCEPTION 'P2P_MUST_BE_DOCKED_AT_JUMP_PORT' USING ERRCODE = '23514';
  END IF;

  SELECT * INTO v_system
  FROM public.systems
  WHERE x = v_ship.x AND y = v_ship.y AND z = v_ship.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'P2P_SYSTEM_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_ship.planet_number IS DISTINCT FROM v_system.jump_port_planet THEN
    RAISE EXCEPTION 'P2P_MUST_BE_AT_JUMP_PORT' USING ERRCODE = '23514';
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

  SELECT * INTO v_treasury
  FROM public.bank_treasuries
  WHERE system_x = v_system.x
    AND system_y = v_system.y
    AND system_z = v_system.z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE id = v_ship.id AND player_id = v_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.market_ship_is_docked(v_ship.id)
     OR v_ship.x IS DISTINCT FROM v_system.x
     OR v_ship.y IS DISTINCT FROM v_system.y
     OR v_ship.z IS DISTINCT FROM v_system.z
     OR v_ship.planet_number IS DISTINCT FROM v_system.jump_port_planet THEN
    RAISE EXCEPTION 'P2P_MUST_BE_AT_JUMP_PORT' USING ERRCODE = '23514';
  END IF;

  SELECT * INTO v_good
  FROM public.goods
  WHERE code = p_good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'P2P_GOOD_NOT_FOUND' USING ERRCODE = '22023';
  END IF;

  IF v_good.physical_state = 'discrete'
     AND p_quantity <> trunc(p_quantity::numeric) THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.p2p_market_orders (
    system_x, system_y, system_z, port_planet_number,
    player_id, ship_id, side, good_code,
    limit_price_credits, quantity_total, quantity_remaining,
    request_id
  )
  VALUES (
    v_system.x, v_system.y, v_system.z, v_system.jump_port_planet,
    v_user_id, v_ship.id, p_side, p_good_code,
    p_limit_price_credits, p_quantity, p_quantity,
    p_request_id
  )
  ON CONFLICT (player_id, request_id) DO NOTHING
  RETURNING * INTO v_order;

  IF NOT FOUND THEN
    SELECT * INTO v_existing
    FROM public.p2p_market_orders
    WHERE player_id = v_user_id AND request_id = p_request_id;

    IF v_existing.side <> p_side
       OR v_existing.good_code <> p_good_code
       OR v_existing.quantity_total <> p_quantity
       OR v_existing.limit_price_credits <> p_limit_price_credits THEN
      RAISE EXCEPTION 'P2P_IDEMPOTENCY_KEY_REUSED' USING ERRCODE = '22023';
    END IF;

    RETURN jsonb_build_object(
      'order_id', v_existing.id,
      'status', v_existing.status,
      'quantity_remaining', v_existing.quantity_remaining,
      'escrow_credits', v_existing.escrow_credits,
      'duplicate_request', true,
      'matches', 0
    );
  END IF;

  IF p_side = 'buy' THEN
    IF v_ship.credits < v_cost THEN
      RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '23514';
    END IF;

    UPDATE public.ships
    SET credits = credits - v_cost
    WHERE id = v_ship.id;

    UPDATE public.p2p_market_orders
    SET escrow_credits = v_cost
    WHERE id = v_order.id;
  ELSE
    IF private.p2p_market_sellable_quantity(v_ship.id, p_good_code) < p_quantity THEN
      RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
    END IF;

    PERFORM private.p2p_take_good_stock(v_ship.id, p_good_code, p_quantity);

    INSERT INTO private.p2p_market_order_escrow (order_id, quantity_remaining)
    VALUES (v_order.id, p_quantity);
  END IF;

  v_matches := private.match_p2p_market_orders(
    v_system.x, v_system.y, v_system.z,
    v_system.jump_port_planet, p_good_code
  );

  SELECT * INTO v_order
  FROM public.p2p_market_orders
  WHERE id = v_order.id;

  RETURN jsonb_build_object(
    'order_id', v_order.id,
    'side', v_order.side,
    'good_code', v_order.good_code,
    'limit_price_credits', v_order.limit_price_credits,
    'quantity_total', v_order.quantity_total,
    'quantity_remaining', v_order.quantity_remaining,
    'escrow_credits', v_order.escrow_credits,
    'status', v_order.status,
    'duplicate_request', false,
    'matches', v_matches
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.cancel_p2p_market_order(
  p_order_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_order_ref public.p2p_market_orders%ROWTYPE;
  v_order public.p2p_market_orders%ROWTYPE;
  v_treasury public.bank_treasuries%ROWTYPE;
  v_ship public.ships%ROWTYPE;
  v_escrow private.p2p_market_order_escrow%ROWTYPE;
  v_released_credits bigint := 0;
  v_recovered_quantity bigint := 0;
  v_storage_capacity numeric := 0;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO v_order_ref
  FROM public.p2p_market_orders
  WHERE id = p_order_id AND player_id = v_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'P2P_ORDER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_treasury
  FROM public.bank_treasuries
  WHERE system_x = v_order_ref.system_x
    AND system_y = v_order_ref.system_y
    AND system_z = v_order_ref.system_z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_order
  FROM public.p2p_market_orders
  WHERE id = p_order_id AND player_id = v_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'P2P_ORDER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_order.status <> 'open' THEN
    RETURN jsonb_build_object(
      'order_id', v_order.id,
      'status', v_order.status,
      'already_closed', true,
      'released_credits', 0,
      'recovered_quantity', 0
    );
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE id = v_order.ship_id AND player_id = v_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'P2P_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.market_ship_is_docked(v_ship.id)
     OR v_ship.x IS DISTINCT FROM v_order.system_x
     OR v_ship.y IS DISTINCT FROM v_order.system_y
     OR v_ship.z IS DISTINCT FROM v_order.system_z
     OR v_ship.planet_number IS DISTINCT FROM v_order.port_planet_number THEN
    RAISE EXCEPTION 'P2P_MUST_BE_AT_ORDER_PORT' USING ERRCODE = '23514';
  END IF;

  IF v_order.side = 'buy' THEN
    v_released_credits := v_order.escrow_credits;

    UPDATE public.ships
    SET credits = credits + v_released_credits
    WHERE id = v_ship.id;
  ELSE
    SELECT * INTO v_escrow
    FROM private.p2p_market_order_escrow
    WHERE order_id = v_order.id
    FOR UPDATE;

    IF NOT FOUND OR v_escrow.quantity_remaining <> v_order.quantity_remaining THEN
      RAISE EXCEPTION 'P2P_SELL_ESCROW_INCONSISTENT' USING ERRCODE = '23514';
    END IF;

    v_recovered_quantity := v_escrow.quantity_remaining;
    v_storage_capacity := private.ship_good_purchase_capacity(
      v_ship.id, v_order.good_code
    );

    IF v_recovered_quantity::numeric > v_storage_capacity + 0.000001 THEN
      RAISE EXCEPTION 'P2P_INSUFFICIENT_STORAGE_CAPACITY' USING ERRCODE = '23514';
    END IF;

    PERFORM private.p2p_restore_good_stock(
      v_ship.id, v_order.good_code, v_recovered_quantity
    );

    DELETE FROM private.p2p_market_order_escrow
    WHERE order_id = v_order.id;
  END IF;

  UPDATE public.p2p_market_orders
  SET quantity_cancelled = quantity_cancelled + quantity_remaining,
      quantity_remaining = 0,
      escrow_credits = 0,
      status = 'cancelled',
      updated_at = clock_timestamp()
  WHERE id = v_order.id;

  RETURN jsonb_build_object(
    'order_id', v_order.id,
    'status', 'cancelled',
    'already_closed', false,
    'released_credits', v_released_credits,
    'recovered_quantity', v_recovered_quantity
  );
END;
$function$;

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
    LIMIT 30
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
$function$;
