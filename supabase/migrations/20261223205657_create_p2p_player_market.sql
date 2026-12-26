-- Persistent player-to-player limit orders at each system's neutral jump port.
-- Goods and credits are held in escrow; matching and settlement run atomically.

CREATE TABLE public.p2p_market_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  system_x smallint NOT NULL,
  system_y smallint NOT NULL,
  system_z smallint NOT NULL,
  port_planet_number smallint NOT NULL CHECK (port_planet_number > 0),
  player_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE RESTRICT,
  side text NOT NULL CHECK (side IN ('buy', 'sell')),
  good_code text NOT NULL REFERENCES public.goods(code) ON DELETE RESTRICT,
  limit_price_credits bigint NOT NULL CHECK (limit_price_credits > 0),
  quantity_total bigint NOT NULL CHECK (quantity_total > 0),
  quantity_remaining bigint NOT NULL CHECK (quantity_remaining >= 0),
  quantity_cancelled bigint NOT NULL DEFAULT 0 CHECK (quantity_cancelled >= 0),
  escrow_credits bigint NOT NULL DEFAULT 0 CHECK (escrow_credits >= 0),
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'filled', 'cancelled')),
  request_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT p2p_market_orders_system_fkey
    FOREIGN KEY (system_x, system_y, system_z)
    REFERENCES public.systems(x, y, z) ON DELETE RESTRICT,
  CONSTRAINT p2p_market_orders_request_unique UNIQUE (player_id, request_id),
  CONSTRAINT p2p_market_orders_quantity_bounds CHECK (
    quantity_remaining + quantity_cancelled <= quantity_total
  ),
  CONSTRAINT p2p_market_orders_status_consistency CHECK (
    (status = 'open' AND quantity_remaining > 0)
    OR (status = 'filled' AND quantity_remaining = 0 AND quantity_cancelled = 0)
    OR (status = 'cancelled' AND quantity_remaining = 0)
  ),
  CONSTRAINT p2p_market_orders_side_escrow_consistency CHECK (
    (side = 'buy' AND escrow_credits >= 0)
    OR (side = 'sell' AND escrow_credits = 0)
  )
);

CREATE INDEX p2p_market_orders_book_idx
  ON public.p2p_market_orders (
    system_x, system_y, system_z, good_code, side,
    limit_price_credits, created_at, id
  )
  WHERE status = 'open' AND quantity_remaining > 0;

CREATE INDEX p2p_market_orders_player_idx
  ON public.p2p_market_orders (player_id, created_at DESC);

CREATE TABLE private.p2p_market_order_escrow (
  order_id uuid PRIMARY KEY
    REFERENCES public.p2p_market_orders(id) ON DELETE CASCADE,
  quantity_remaining bigint NOT NULL CHECK (quantity_remaining > 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.p2p_market_fills (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  system_x smallint NOT NULL,
  system_y smallint NOT NULL,
  system_z smallint NOT NULL,
  port_planet_number smallint NOT NULL CHECK (port_planet_number > 0),
  good_code text NOT NULL REFERENCES public.goods(code) ON DELETE RESTRICT,
  buy_order_id uuid NOT NULL REFERENCES public.p2p_market_orders(id) ON DELETE RESTRICT,
  sell_order_id uuid NOT NULL REFERENCES public.p2p_market_orders(id) ON DELETE RESTRICT,
  buyer_player_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  seller_player_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  buyer_ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE RESTRICT,
  seller_ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE RESTRICT,
  quantity bigint NOT NULL CHECK (quantity > 0),
  unit_price_credits bigint NOT NULL CHECK (unit_price_credits > 0),
  gross_credits bigint NOT NULL CHECK (gross_credits > 0),
  commission_rate_percent numeric(8,4) NOT NULL CHECK (commission_rate_percent >= 0),
  commission_credits bigint NOT NULL CHECK (commission_credits >= 0),
  seller_net_credits bigint NOT NULL CHECK (seller_net_credits >= 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT p2p_market_fills_system_fkey
    FOREIGN KEY (system_x, system_y, system_z)
    REFERENCES public.systems(x, y, z) ON DELETE RESTRICT,
  CONSTRAINT p2p_market_fills_accounting CHECK (
    gross_credits = commission_credits + seller_net_credits
  ),
  CONSTRAINT p2p_market_fills_distinct_players CHECK (buyer_player_id <> seller_player_id)
);

CREATE INDEX p2p_market_fills_system_history_idx
  ON public.p2p_market_fills (system_x, system_y, system_z, created_at DESC);

CREATE INDEX p2p_market_fills_player_history_idx
  ON public.p2p_market_fills (buyer_player_id, seller_player_id, created_at DESC);

ALTER TABLE public.p2p_market_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.p2p_market_fills ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Players can read their own P2P orders"
  ON public.p2p_market_orders FOR SELECT TO authenticated
  USING (player_id = (SELECT auth.uid()));

CREATE POLICY "Players can read their own P2P fills"
  ON public.p2p_market_fills FOR SELECT TO authenticated
  USING (
    buyer_player_id = (SELECT auth.uid())
    OR seller_player_id = (SELECT auth.uid())
  );

REVOKE ALL ON public.p2p_market_orders FROM PUBLIC, anon;
REVOKE INSERT, UPDATE, DELETE ON public.p2p_market_orders FROM authenticated;
GRANT SELECT ON public.p2p_market_orders TO authenticated;

REVOKE ALL ON public.p2p_market_fills FROM PUBLIC, anon;
REVOKE INSERT, UPDATE, DELETE ON public.p2p_market_fills FROM authenticated;
GRANT SELECT ON public.p2p_market_fills TO authenticated;

REVOKE ALL ON private.p2p_market_order_escrow FROM PUBLIC, anon, authenticated;

ALTER TABLE public.bank_transactions
  DROP CONSTRAINT bank_transactions_event_type_check;

ALTER TABLE public.bank_transactions
  ADD CONSTRAINT bank_transactions_event_type_check CHECK (
    event_type = ANY (ARRAY[
      'deposit', 'withdrawal', 'loan_disbursement', 'loan_repayment',
      'deposit_interest_accrued', 'loan_interest_paid', 'loan_interest_accrued',
      'market_spread_income', 'workshop_spread_income', 'market_purchase_from_player',
      'fine_income', 'mission_reward', 'carrier_ticket_purchase', 'carrier_ticket_refund',
      'admin_credit_grant', 'crew_hiring', 'crew_payroll', 'starting_allowance',
      'ship_module_purchase', 'p2p_market_commission'
    ]::text[])
  );

CREATE OR REPLACE FUNCTION private.p2p_market_sellable_quantity(
  p_ship_id uuid,
  p_good_code text
)
RETURNS numeric
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_probe_type text;
BEGIN
  SELECT g.probe_type INTO v_probe_type
  FROM public.goods AS g
  WHERE g.code = p_good_code;

  IF NOT FOUND THEN
    RETURN 0;
  END IF;

  -- Probe instances carry lifecycle state; only uninstanced probe stock is tradable.
  IF v_probe_type IS NOT NULL THEN
    RETURN COALESCE((
      SELECT i.quantity::numeric
      FROM public.ship_probe_inventory AS i
      WHERE i.ship_id = p_ship_id AND i.probe_code = p_good_code
    ), 0);
  END IF;

  RETURN COALESCE(
    private.ship_sellable_good_quantity(p_ship_id, p_good_code),
    0
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.p2p_take_good_stock(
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
  v_probe_type text;
  v_quantity integer;
  v_available integer;
BEGIN
  SELECT g.probe_type INTO v_probe_type
  FROM public.goods AS g
  WHERE g.code = p_good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'P2P_GOOD_NOT_FOUND' USING ERRCODE = '22023';
  END IF;

  IF v_probe_type IS NOT NULL THEN
    IF p_quantity > 2147483647 THEN
      RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
    END IF;
    v_quantity := p_quantity::integer;

    SELECT i.quantity INTO v_available
    FROM public.ship_probe_inventory AS i
    WHERE i.ship_id = p_ship_id AND i.probe_code = p_good_code
    FOR UPDATE;

    IF NOT FOUND OR v_available < v_quantity THEN
      RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
    END IF;

    IF v_available = v_quantity THEN
      DELETE FROM public.ship_probe_inventory
      WHERE ship_id = p_ship_id AND probe_code = p_good_code;
    ELSE
      UPDATE public.ship_probe_inventory
      SET quantity = quantity - v_quantity,
          updated_at = clock_timestamp()
      WHERE ship_id = p_ship_id AND probe_code = p_good_code;
    END IF;
    RETURN;
  END IF;

  PERFORM private.remove_ship_liquid_stock(
    p_ship_id,
    p_good_code,
    p_quantity::numeric
  );
END;
$function$;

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
  v_probe_type text;
BEGIN
  SELECT g.probe_type INTO v_probe_type
  FROM public.goods AS g
  WHERE g.code = p_good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'P2P_GOOD_NOT_FOUND' USING ERRCODE = '22023';
  END IF;

  IF v_probe_type IS NOT NULL THEN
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

  -- Restoration is unconditional: a cancelled order must never lose goods
  -- merely because the ship filled its cargo or changed liquid-tank loadout.
  INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
  VALUES (p_ship_id, p_good_code, p_quantity, clock_timestamp())
  ON CONFLICT (ship_id, good_code)
  DO UPDATE SET
    quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
    updated_at = EXCLUDED.updated_at;
END;
$function$;

CREATE OR REPLACE FUNCTION private.p2p_deliver_good(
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
  ELSIF v_good.physical_state = 'liquid' AND v_good.quantity_unit = 'L' THEN
    PERFORM private.route_purchased_liquid(
      p_ship_id, p_good_code, p_quantity::numeric
    );
  ELSE
    INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
    VALUES (p_ship_id, p_good_code, p_quantity, clock_timestamp())
    ON CONFLICT (ship_id, good_code)
    DO UPDATE SET
      quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
      updated_at = EXCLUDED.updated_at;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION private.match_p2p_market_orders(
  p_system_x smallint,
  p_system_y smallint,
  p_system_z smallint,
  p_port_planet_number smallint,
  p_good_code text
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_treasury public.bank_treasuries%ROWTYPE;
  v_pair record;
  v_buyer_ship public.ships%ROWTYPE;
  v_seller_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_capacity numeric;
  v_quantity bigint;
  v_unit_price bigint;
  v_gross bigint;
  v_reserved bigint;
  v_refund bigint;
  v_commission bigint;
  v_seller_net bigint;
  v_rate numeric(8,4);
  v_fills integer := 0;
  v_now timestamptz;
BEGIN
  SELECT * INTO v_treasury
  FROM public.bank_treasuries
  WHERE system_x = p_system_x
    AND system_y = p_system_y
    AND system_z = p_system_z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_good
  FROM public.goods
  WHERE code = p_good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'P2P_GOOD_NOT_FOUND' USING ERRCODE = '22023';
  END IF;

  LOOP
    SELECT
      b.id AS buy_id,
      b.player_id AS buyer_player_id,
      b.ship_id AS buyer_ship_id,
      b.limit_price_credits AS buy_limit,
      b.quantity_remaining AS buy_remaining,
      b.escrow_credits AS buy_escrow,
      b.created_at AS buy_created_at,
      s.id AS sell_id,
      s.player_id AS seller_player_id,
      s.ship_id AS seller_ship_id,
      s.limit_price_credits AS sell_limit,
      s.quantity_remaining AS sell_remaining,
      s.created_at AS sell_created_at
    INTO v_pair
    FROM public.p2p_market_orders AS b
    JOIN public.p2p_market_orders AS s
      ON s.system_x = b.system_x
     AND s.system_y = b.system_y
     AND s.system_z = b.system_z
     AND s.port_planet_number = b.port_planet_number
     AND s.good_code = b.good_code
     AND s.side = 'sell'
     AND s.status = 'open'
     AND s.quantity_remaining > 0
    JOIN private.p2p_market_order_escrow AS e
      ON e.order_id = s.id
     AND e.quantity_remaining > 0
    WHERE b.system_x = p_system_x
      AND b.system_y = p_system_y
      AND b.system_z = p_system_z
      AND b.port_planet_number = p_port_planet_number
      AND b.good_code = p_good_code
      AND b.side = 'buy'
      AND b.status = 'open'
      AND b.quantity_remaining > 0
      AND b.limit_price_credits >= s.limit_price_credits
      AND b.player_id <> s.player_id
    ORDER BY
      b.limit_price_credits DESC, b.created_at, b.id,
      s.limit_price_credits, s.created_at, s.id
    LIMIT 1
    FOR UPDATE OF b, s;

    EXIT WHEN NOT FOUND;

    PERFORM sh.id
    FROM public.ships AS sh
    WHERE sh.id IN (v_pair.buyer_ship_id, v_pair.seller_ship_id)
    ORDER BY sh.id
    FOR UPDATE;

    SELECT * INTO v_buyer_ship
    FROM public.ships
    WHERE id = v_pair.buyer_ship_id;

    SELECT * INTO v_seller_ship
    FROM public.ships
    WHERE id = v_pair.seller_ship_id;

    IF NOT FOUND OR v_buyer_ship.id IS NULL OR v_seller_ship.id IS NULL THEN
      RAISE EXCEPTION 'P2P_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
    END IF;

    v_capacity := GREATEST(
      0,
      FLOOR(private.ship_good_purchase_capacity(v_buyer_ship.id, p_good_code))
    );

    v_quantity := LEAST(
      v_pair.buy_remaining,
      v_pair.sell_remaining,
      v_capacity::bigint
    );

    -- Keep price-time priority: a fully blocked best bid waits for capacity.
    EXIT WHEN v_quantity <= 0;

    IF v_pair.buy_created_at < v_pair.sell_created_at
       OR (
         v_pair.buy_created_at = v_pair.sell_created_at
         AND v_pair.buy_id < v_pair.sell_id
       ) THEN
      v_unit_price := v_pair.buy_limit;
    ELSE
      v_unit_price := v_pair.sell_limit;
    END IF;

    v_gross := v_quantity * v_unit_price;
    v_reserved := v_quantity * v_pair.buy_limit;

    IF v_reserved > v_pair.buy_escrow THEN
      RAISE EXCEPTION 'P2P_BUY_ESCROW_INCONSISTENT' USING ERRCODE = '23514';
    END IF;

    v_rate := v_treasury.deposit_interest_rate_percent;
    v_commission := LEAST(
      v_gross,
      GREATEST(0, ROUND(v_gross * v_rate / 100)::bigint)
    );
    v_seller_net := v_gross - v_commission;
    v_refund := v_reserved - v_gross;
    v_now := clock_timestamp();

    PERFORM private.p2p_deliver_good(
      v_buyer_ship.id,
      p_good_code,
      v_quantity
    );

    UPDATE public.ships
    SET credits = credits + v_refund
    WHERE id = v_buyer_ship.id;

    UPDATE public.ships
    SET credits = credits + v_seller_net
    WHERE id = v_seller_ship.id;

    IF v_commission > 0 THEN
      UPDATE public.bank_treasuries
      SET treasury_credits = treasury_credits + v_commission,
          updated_at = v_now
      WHERE system_x = p_system_x
        AND system_y = p_system_y
        AND system_z = p_system_z;

      INSERT INTO public.bank_transactions (
        system_x, system_y, system_z, player_id, ship_id, event_type,
        amount_credits, treasury_delta_credits, ship_delta_credits, metadata
      )
      VALUES (
        p_system_x, p_system_y, p_system_z,
        v_pair.seller_player_id, v_pair.seller_ship_id,
        'p2p_market_commission',
        v_commission, v_commission, -v_commission,
        jsonb_build_object(
          'good_code', p_good_code,
          'quantity', v_quantity,
          'gross_credits', v_gross,
          'rate_percent', v_rate
        )
      );
    END IF;

    UPDATE public.p2p_market_orders
    SET quantity_remaining = quantity_remaining - v_quantity,
        escrow_credits = escrow_credits - v_reserved,
        status = CASE
          WHEN quantity_remaining - v_quantity = 0 THEN 'filled'
          ELSE 'open'
        END,
        updated_at = v_now
    WHERE id = v_pair.buy_id;

    UPDATE public.p2p_market_orders
    SET quantity_remaining = quantity_remaining - v_quantity,
        status = CASE
          WHEN quantity_remaining - v_quantity = 0 THEN 'filled'
          ELSE 'open'
        END,
        updated_at = v_now
    WHERE id = v_pair.sell_id;

    DELETE FROM private.p2p_market_order_escrow
    WHERE order_id = v_pair.sell_id
      AND quantity_remaining <= v_quantity;

    UPDATE private.p2p_market_order_escrow
    SET quantity_remaining = quantity_remaining - v_quantity
    WHERE order_id = v_pair.sell_id
      AND quantity_remaining > v_quantity;

    INSERT INTO public.p2p_market_fills (
      system_x, system_y, system_z, port_planet_number, good_code,
      buy_order_id, sell_order_id,
      buyer_player_id, seller_player_id, buyer_ship_id, seller_ship_id,
      quantity, unit_price_credits, gross_credits,
      commission_rate_percent, commission_credits, seller_net_credits,
      created_at
    )
    VALUES (
      p_system_x, p_system_y, p_system_z, p_port_planet_number, p_good_code,
      v_pair.buy_id, v_pair.sell_id,
      v_pair.buyer_player_id, v_pair.seller_player_id,
      v_pair.buyer_ship_id, v_pair.seller_ship_id,
      v_quantity, v_unit_price, v_gross,
      v_rate, v_commission, v_seller_net, v_now
    );

    v_fills := v_fills + 1;
  END LOOP;

  RETURN v_fills;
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
  v_ship_id uuid;
  v_ship public.ships%ROWTYPE;
  v_context record;
  v_locked_context record;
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

  SELECT s.id INTO v_ship_id
  FROM public.ships AS s
  WHERE s.player_id = v_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_context
  FROM private.bank_context_system(v_ship_id);

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_CONTEXT_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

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
  WHERE id = v_ship_id AND player_id = v_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_locked_context
  FROM private.bank_context_system(v_ship.id);

  IF v_locked_context.system_x <> v_context.system_x
     OR v_locked_context.system_y <> v_context.system_y
     OR v_locked_context.system_z <> v_context.system_z THEN
    RAISE EXCEPTION 'P2P_CONTEXT_CHANGED_RETRY' USING ERRCODE = '40001';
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

CREATE OR REPLACE FUNCTION public.get_p2p_market()
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT private.get_p2p_market();
$function$;

CREATE OR REPLACE FUNCTION public.create_p2p_market_order(
  p_side text,
  p_good_code text,
  p_quantity bigint,
  p_limit_price_credits bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT private.create_p2p_market_order(
    p_side, p_good_code, p_quantity, p_limit_price_credits, p_request_id
  );
$function$;

CREATE OR REPLACE FUNCTION public.cancel_p2p_market_order(
  p_order_id uuid
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT private.cancel_p2p_market_order(p_order_id);
$function$;

REVOKE ALL ON FUNCTION private.p2p_market_sellable_quantity(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.p2p_take_good_stock(uuid, text, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.p2p_restore_good_stock(uuid, text, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.p2p_deliver_good(uuid, text, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.match_p2p_market_orders(smallint, smallint, smallint, smallint, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.create_p2p_market_order(text, text, bigint, bigint, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.cancel_p2p_market_order(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.get_p2p_market() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.get_p2p_market() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_p2p_market_order(text, text, bigint, bigint, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.cancel_p2p_market_order(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.get_p2p_market() TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_p2p_market_order(text, text, bigint, bigint, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_p2p_market_order(uuid) TO authenticated;
