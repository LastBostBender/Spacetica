ALTER TABLE public.goods
  ADD COLUMN sales_channel text NOT NULL DEFAULT 'market'
  CHECK (sales_channel IN ('market', 'workshop'));

UPDATE public.goods
SET sales_channel = 'workshop'
WHERE functional_type = 'fuel'
   OR branch = 'warfare';

CREATE INDEX goods_sales_channel_branch_idx
  ON public.goods (sales_channel, branch);

ALTER TABLE public.bank_transactions
  DROP CONSTRAINT bank_transactions_event_type_check;

ALTER TABLE public.bank_transactions
  ADD CONSTRAINT bank_transactions_event_type_check
  CHECK (event_type = ANY (ARRAY[
    'deposit'::text,
    'withdrawal'::text,
    'loan_disbursement'::text,
    'loan_repayment'::text,
    'deposit_interest_accrued'::text,
    'loan_interest_paid'::text,
    'loan_interest_accrued'::text,
    'market_spread_income'::text,
    'workshop_spread_income'::text,
    'market_purchase_from_player'::text,
    'fine_income'::text,
    'mission_reward'::text,
    'carrier_ticket_purchase'::text,
    'carrier_ticket_refund'::text
  ]));

CREATE TABLE public.workshop_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  system_x smallint NOT NULL,
  system_y smallint NOT NULL,
  system_z smallint NOT NULL,
  planet_number smallint NOT NULL,
  good_code text NOT NULL REFERENCES public.goods(code) ON DELETE RESTRICT,
  quantity integer NOT NULL CHECK (quantity > 0),
  unit_price_credits bigint NOT NULL CHECK (unit_price_credits > 0),
  total_credits bigint NOT NULL CHECK (total_credits > 0),
  cargo_volume_m3 numeric(12,2) NOT NULL CHECK (cargo_volume_m3 > 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT workshop_transactions_planet_fkey
    FOREIGN KEY (system_x, system_y, system_z, planet_number)
    REFERENCES public.planets (system_x, system_y, system_z, planet_number)
);

CREATE INDEX workshop_transactions_ship_created_idx
  ON public.workshop_transactions (ship_id, created_at DESC);

ALTER TABLE public.workshop_transactions ENABLE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON TABLE public.workshop_transactions
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.workshop_transactions TO authenticated;
GRANT ALL PRIVILEGES ON TABLE public.workshop_transactions TO service_role;

CREATE POLICY "Players can read their own workshop transactions"
  ON public.workshop_transactions
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.ships AS s
      WHERE s.id = ship_id
        AND s.player_id = (SELECT auth.uid())
    )
  );

CREATE OR REPLACE FUNCTION private.get_planet_workshop()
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
  v_goods jsonb;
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
        'functional_type', g.functional_type,
        'fuel_type', g.fuel_type,
        'fuel_units_per_item', g.fuel_units_per_item,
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
  WHERE g.sales_channel = 'workshop';

  RETURN jsonb_build_object(
    'credits', v_ship.credits,
    'cargo_capacity_m3', v_ship.cargo_capacity_m3,
    'used_cargo_m3', v_used_cargo,
    'free_cargo_m3', v_ship.cargo_capacity_m3 - v_used_cargo,
    'planet', jsonb_build_object(
      'name', v_planet.name,
      'system_x', v_planet.system_x,
      'system_y', v_planet.system_y,
      'system_z', v_planet.system_z,
      'planet_number', v_planet.planet_number,
      'vocation', v_planet.vocation,
      'secondary_vocations', v_planet.secondary_vocations
    ),
    'goods', v_goods
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.buy_workshop_good(
  p_good_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_id_value uuid;
  initial_ship public.ships%ROWTYPE;
  s public.ships%ROWTYPE;
  p public.planets%ROWTYPE;
  g public.goods%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  used_cargo numeric(12,2);
  added_cargo numeric(12,2);
  modifier numeric(4,2);
  unit_price bigint;
  total bigint;
  base_total bigint;
  spread bigint;
  new_used_cargo numeric(12,2);
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT id
  INTO ship_id_value
  FROM public.ships
  WHERE player_id = uid;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO initial_ship
  FROM public.ships
  WHERE id = ship_id_value;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO t
  FROM public.bank_treasuries
  WHERE system_x = initial_ship.x
    AND system_y = initial_ship.y
    AND system_z = initial_ship.z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO s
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

  SELECT *
  INTO g
  FROM public.goods
  WHERE code = p_good_code
    AND sales_channel = 'workshop';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_NOT_AVAILABLE_AT_WORKSHOP' USING ERRCODE = '22023';
  END IF;

  SELECT *
  INTO p
  FROM public.planets
  WHERE system_x = s.x
    AND system_y = s.y
    AND system_z = s.z
    AND planet_number = s.planet_number;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_PLANET_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  modifier := CASE
    WHEN p.vocation = g.branch THEN 0.70
    WHEN p.secondary_vocations[1] = g.branch THEN 0.85
    WHEN p.secondary_vocations[2] = g.branch THEN 0.90
    ELSE 1.00
  END;

  unit_price := round(g.reference_price_credits * modifier * 1.10)::bigint;
  total := unit_price * p_quantity;
  base_total := round(g.reference_price_credits * modifier)::bigint * p_quantity;
  spread := greatest(0, total - base_total);
  added_cargo := g.cargo_volume_m3 * p_quantity;

  IF s.credits < total THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '23514';
  END IF;

  SELECT COALESCE(sum(i.quantity * goods.cargo_volume_m3), 0)
  INTO used_cargo
  FROM public.ship_inventory AS i
  JOIN public.goods AS goods ON goods.code = i.good_code
  WHERE i.ship_id = s.id;

  IF used_cargo + added_cargo > s.cargo_capacity_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;

  UPDATE public.ships
  SET credits = credits - total
  WHERE id = s.id;

  UPDATE public.bank_treasuries
  SET treasury_credits = treasury_credits + spread,
      updated_at = clock_timestamp()
  WHERE system_x = s.x
    AND system_y = s.y
    AND system_z = s.z;

  INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
  VALUES (s.id, g.code, p_quantity, clock_timestamp())
  ON CONFLICT (ship_id, good_code)
  DO UPDATE
    SET quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
        updated_at = EXCLUDED.updated_at;

  INSERT INTO public.workshop_transactions (
    ship_id, system_x, system_y, system_z, planet_number, good_code,
    quantity, unit_price_credits, total_credits, cargo_volume_m3
  )
  VALUES (
    s.id, s.x, s.y, s.z, s.planet_number, g.code,
    p_quantity, unit_price, total, added_cargo
  );

  IF spread > 0 THEN
    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id, event_type,
      amount_credits, treasury_delta_credits, ship_delta_credits, metadata
    )
    VALUES (
      s.x, s.y, s.z, uid, s.id, 'workshop_spread_income',
      spread, spread, 0,
      jsonb_build_object('good_code', g.code, 'channel', 'workshop')
    );
  END IF;

  new_used_cargo := used_cargo + added_cargo;

  RETURN jsonb_build_object(
    'side', 'buy',
    'good_code', g.code,
    'good_name', g.name,
    'quantity', p_quantity,
    'unit_price_credits', unit_price,
    'total_credits', total,
    'credits', s.credits - total,
    'used_cargo_m3', new_used_cargo,
    'cargo_capacity_m3', s.cargo_capacity_m3,
    'free_cargo_m3', s.cargo_capacity_m3 - new_used_cargo
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.buy_market_good(
  p_good_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_id_value uuid;
  initial_ship public.ships%ROWTYPE;
  s public.ships%ROWTYPE;
  p public.planets%ROWTYPE;
  g public.goods%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  used_cargo numeric(12,2);
  added_cargo numeric(12,2);
  modifier numeric(4,2);
  unit_price bigint;
  total bigint;
  base_total bigint;
  spread bigint;
  new_used_cargo numeric(12,2);
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT id INTO ship_id_value FROM public.ships WHERE player_id = uid;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT * INTO initial_ship FROM public.ships WHERE id = ship_id_value;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT * INTO t FROM public.bank_treasuries
  WHERE system_x = initial_ship.x
    AND system_y = initial_ship.y
    AND system_z = initial_ship.z
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT * INTO s FROM public.ships WHERE id = ship_id_value FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;
  IF s.x <> initial_ship.x OR s.y <> initial_ship.y OR s.z <> initial_ship.z THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE = '40001';
  END IF;

  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT * INTO g
  FROM public.goods
  WHERE code = p_good_code
    AND sales_channel = 'market';
  IF NOT FOUND THEN RAISE EXCEPTION 'GOOD_SOLD_AT_WORKSHOP' USING ERRCODE = '22023'; END IF;

  SELECT * INTO p FROM public.planets
  WHERE system_x = s.x AND system_y = s.y AND system_z = s.z
    AND planet_number = s.planet_number;
  IF NOT FOUND THEN RAISE EXCEPTION 'CURRENT_PLANET_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  IF p.vocation <> 'neutral'
    AND g.branch <> p.vocation
    AND NOT (g.branch = ANY(p.secondary_vocations))
  THEN
    RAISE EXCEPTION 'GOOD_NOT_SOLD_AT_THIS_PLANET' USING ERRCODE = '55000';
  END IF;

  modifier := CASE
    WHEN p.vocation = g.branch THEN 0.70
    WHEN p.secondary_vocations[1] = g.branch THEN 0.85
    WHEN p.secondary_vocations[2] = g.branch THEN 0.90
    ELSE 1.00
  END;

  unit_price := round(g.reference_price_credits * modifier * 1.10)::bigint;
  total := unit_price * p_quantity;
  base_total := round(g.reference_price_credits * modifier)::bigint * p_quantity;
  spread := greatest(0, total - base_total);
  added_cargo := g.cargo_volume_m3 * p_quantity;

  IF s.credits < total THEN RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '23514'; END IF;

  SELECT COALESCE(sum(i.quantity * goods.cargo_volume_m3), 0) INTO used_cargo
  FROM public.ship_inventory i JOIN public.goods goods ON goods.code = i.good_code
  WHERE i.ship_id = s.id;
  IF used_cargo + added_cargo > s.cargo_capacity_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;

  UPDATE public.ships SET credits = credits - total WHERE id = s.id;
  UPDATE public.bank_treasuries
  SET treasury_credits = treasury_credits + spread,
      updated_at = clock_timestamp()
  WHERE system_x = s.x AND system_y = s.y AND system_z = s.z;

  INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
  VALUES (s.id, g.code, p_quantity, clock_timestamp())
  ON CONFLICT (ship_id, good_code)
  DO UPDATE SET quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
                updated_at = EXCLUDED.updated_at;

  INSERT INTO public.market_transactions (
    ship_id, system_x, system_y, system_z, planet_number, good_code, side,
    quantity, unit_price_credits, total_credits, cargo_volume_m3
  )
  VALUES (
    s.id, s.x, s.y, s.z, s.planet_number, g.code, 'buy',
    p_quantity, unit_price, total, added_cargo
  );

  IF spread > 0 THEN
    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id, event_type,
      amount_credits, treasury_delta_credits, ship_delta_credits
    )
    VALUES (s.x, s.y, s.z, uid, s.id, 'market_spread_income', spread, spread, 0);
  END IF;

  new_used_cargo := used_cargo + added_cargo;

  RETURN jsonb_build_object(
    'side', 'buy',
    'good_code', g.code,
    'good_name', g.name,
    'quantity', p_quantity,
    'unit_price_credits', unit_price,
    'total_credits', total,
    'credits', s.credits - total,
    'used_cargo_m3', new_used_cargo,
    'cargo_capacity_m3', s.cargo_capacity_m3,
    'free_cargo_m3', s.cargo_capacity_m3 - new_used_cargo
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.sell_market_good(
  p_good_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_id_value uuid;
  initial_ship public.ships%ROWTYPE;
  s public.ships%ROWTYPE;
  p public.planets%ROWTYPE;
  g public.goods%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  inventory_quantity integer;
  used_cargo numeric(12,2);
  removed_cargo numeric(12,2);
  modifier numeric(4,2);
  unit_price bigint;
  total bigint;
  new_used_cargo numeric(12,2);
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000'; END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT id INTO ship_id_value FROM public.ships WHERE player_id = uid;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT * INTO initial_ship FROM public.ships WHERE id = ship_id_value;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT * INTO t FROM public.bank_treasuries
  WHERE system_x = initial_ship.x
    AND system_y = initial_ship.y
    AND system_z = initial_ship.z
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT * INTO s FROM public.ships WHERE id = ship_id_value FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;
  IF s.x <> initial_ship.x OR s.y <> initial_ship.y OR s.z <> initial_ship.z THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE = '40001';
  END IF;

  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT * INTO g
  FROM public.goods
  WHERE code = p_good_code
    AND sales_channel = 'market';
  IF NOT FOUND THEN RAISE EXCEPTION 'GOOD_SOLD_AT_WORKSHOP' USING ERRCODE = '22023'; END IF;

  SELECT * INTO p FROM public.planets
  WHERE system_x = s.x AND system_y = s.y AND system_z = s.z
    AND planet_number = s.planet_number;
  IF NOT FOUND THEN RAISE EXCEPTION 'CURRENT_PLANET_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT quantity INTO inventory_quantity FROM public.ship_inventory
  WHERE ship_id = s.id AND good_code = g.code
  FOR UPDATE;
  IF NOT FOUND OR inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;

  modifier := CASE
    WHEN p.vocation = g.branch THEN 0.70
    WHEN p.secondary_vocations[1] = g.branch THEN 0.85
    WHEN p.secondary_vocations[2] = g.branch THEN 0.90
    ELSE 1.00
  END;
  unit_price := round(g.reference_price_credits * modifier * 0.90)::bigint;
  total := unit_price * p_quantity;
  removed_cargo := g.cargo_volume_m3 * p_quantity;

  SELECT COALESCE(sum(i.quantity * goods.cargo_volume_m3), 0) INTO used_cargo
  FROM public.ship_inventory i
  JOIN public.goods goods ON goods.code = i.good_code
  WHERE i.ship_id = s.id;

  IF t.treasury_credits < total THEN
    RAISE EXCEPTION 'INSUFFICIENT_MARKET_TREASURY' USING ERRCODE = '23514';
  END IF;

  IF inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory WHERE ship_id = s.id AND good_code = g.code;
  ELSE
    UPDATE public.ship_inventory
    SET quantity = quantity - p_quantity, updated_at = clock_timestamp()
    WHERE ship_id = s.id AND good_code = g.code;
  END IF;

  UPDATE public.ships SET credits = credits + total WHERE id = s.id;
  UPDATE public.bank_treasuries
  SET treasury_credits = treasury_credits - total,
      updated_at = clock_timestamp()
  WHERE system_x = s.x AND system_y = s.y AND system_z = s.z;

  INSERT INTO public.market_transactions (
    ship_id, system_x, system_y, system_z, planet_number, good_code, side,
    quantity, unit_price_credits, total_credits, cargo_volume_m3
  )
  VALUES (
    s.id, s.x, s.y, s.z, s.planet_number, g.code, 'sell',
    p_quantity, unit_price, total, removed_cargo
  );

  INSERT INTO public.bank_transactions (
    system_x, system_y, system_z, player_id, ship_id, event_type,
    amount_credits, treasury_delta_credits, ship_delta_credits
  )
  VALUES (
    s.x, s.y, s.z, uid, s.id, 'market_purchase_from_player',
    total, -total, total
  );

  new_used_cargo := used_cargo - removed_cargo;

  RETURN jsonb_build_object(
    'side', 'sell',
    'good_code', g.code,
    'good_name', g.name,
    'quantity', p_quantity,
    'unit_price_credits', unit_price,
    'total_credits', total,
    'credits', s.credits + total,
    'used_cargo_m3', new_used_cargo,
    'cargo_capacity_m3', s.cargo_capacity_m3,
    'free_cargo_m3', s.cargo_capacity_m3 - new_used_cargo
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.create_planetary_demand_mission(
  p_system_x smallint,
  p_system_y smallint,
  p_system_z smallint
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_destination public.planets%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_scarcity_factor numeric(3,2) := 1.50;
  v_tier_roll double precision;
  v_min_quantity integer;
  v_max_quantity integer;
  v_quantity integer;
  v_reward_credits bigint;
  v_name_template integer;
  v_description_template integer;
  v_mission_name text;
  v_description text;
  v_mission_id uuid;
BEGIN
  SELECT p.*
  INTO v_destination
  FROM public.planets AS p
  WHERE p.system_x = p_system_x
    AND p.system_y = p_system_y
    AND p.system_z = p_system_z
    AND p.vocation <> 'neutral'
  ORDER BY random()
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_DESTINATION_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT g.*
  INTO v_good
  FROM public.goods AS g
  WHERE g.sales_channel = 'workshop'
     OR (
       g.sales_channel = 'market'
       AND g.branch <> v_destination.vocation
       AND NOT (g.branch = ANY(v_destination.secondary_vocations))
     )
  ORDER BY -ln(GREATEST(random(), 0.0000000001))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_GOODS_CATALOG_EMPTY' USING ERRCODE = 'P0002';
  END IF;

  v_tier_roll := random();

  IF v_tier_roll < 0.50 THEN
    v_min_quantity := 1;
    v_max_quantity := GREATEST(1, floor(15 / v_good.cargo_volume_m3)::integer);
  ELSIF v_tier_roll < 0.80 THEN
    v_min_quantity := GREATEST(
      1,
      floor(15 / v_good.cargo_volume_m3)::integer + 1
    );
    v_max_quantity := GREATEST(1, floor(60 / v_good.cargo_volume_m3)::integer);
  ELSE
    v_min_quantity := GREATEST(
      1,
      floor(60 / v_good.cargo_volume_m3)::integer + 1
    );
    v_max_quantity := GREATEST(1, floor(150 / v_good.cargo_volume_m3)::integer);
  END IF;

  IF v_max_quantity < v_min_quantity THEN
    v_min_quantity := 1;
    v_max_quantity := 1;
  END IF;

  v_quantity := v_min_quantity
    + floor(random() * (v_max_quantity - v_min_quantity + 1))::integer;

  v_reward_credits := LEAST(
    9223372036854775807::numeric,
    round(
      v_good.reference_price_credits::numeric
      * v_quantity::numeric
      * v_scarcity_factor
    )
  )::bigint;

  v_name_template := floor(random() * 6)::integer;
  v_mission_name := CASE v_name_template
    WHEN 0 THEN 'Solicitud de ' || v_destination.name
    WHEN 1 THEN 'Suministros para ' || v_destination.name
    WHEN 2 THEN 'El pedido de ' || v_destination.name
    WHEN 3 THEN 'Carga para ' || v_destination.name
    WHEN 4 THEN 'Abastecimiento de ' || v_destination.name
    ELSE 'Encargo de ' || v_destination.name
  END;

  v_description_template := floor(random() * 5)::integer;
  v_description := CASE v_description_template
    WHEN 0 THEN
      'Los almacenes de ' || v_destination.name
      || ' necesitan reponer sus reservas. Entrega '
      || v_quantity || ' unidades de ' || v_good.name
      || ' para completar el pedido.'
    WHEN 1 THEN
      'Un operador local de ' || v_destination.name
      || ' ha solicitado ' || v_quantity || ' unidades de '
      || v_good.name || '. El pago se liberará al recibir la carga completa.'
    WHEN 2 THEN
      'La administración planetaria de ' || v_destination.name
      || ' busca ' || v_quantity || ' unidades de ' || v_good.name
      || ' para sus instalaciones. Transporta la mercancía hasta el destino.'
    WHEN 3 THEN
      'Una expedición asentada en ' || v_destination.name
      || ' requiere ' || v_quantity || ' unidades de ' || v_good.name
      || '. La última entrega saldará el contrato.'
    ELSE
      'Un distribuidor de ' || v_destination.name
      || ' necesita recuperar ' || v_quantity || ' unidades de '
      || v_good.name || '. La recompensa se abonará cuando la demanda esté cubierta.'
  END;

  INSERT INTO public.planetary_demand_missions (
    system_x,
    system_y,
    system_z,
    destination_planet,
    good_code,
    mission_name,
    description,
    quantity,
    reward_credits
  )
  VALUES (
    p_system_x,
    p_system_y,
    p_system_z,
    v_destination.planet_number,
    v_good.code,
    v_mission_name,
    v_description,
    v_quantity,
    v_reward_credits
  )
  RETURNING id INTO v_mission_id;

  RETURN v_mission_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_planet_market()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  market_data jsonb;
  tradable_goods jsonb;
  planet_vocation text;
  planet_vocations text[];
BEGIN
  market_data := private.get_planet_market();
  planet_vocation := market_data #>> '{planet,vocation}';

  SELECT ARRAY[planet_vocation] || COALESCE(
    ARRAY(
      SELECT jsonb_array_elements_text(
        COALESCE(market_data #> '{planet,secondary_vocations}', '[]'::jsonb)
      )
    ),
    ARRAY[]::text[]
  )
  INTO planet_vocations;

  SELECT COALESCE(
    jsonb_agg(entries.good ORDER BY entries.good->>'name'),
    '[]'::jsonb
  )
  INTO tradable_goods
  FROM jsonb_array_elements(COALESCE(market_data->'goods', '[]'::jsonb))
    AS entries(good)
  WHERE EXISTS (
    SELECT 1
    FROM public.goods AS g
    WHERE g.code = entries.good->>'code'
      AND g.sales_channel = 'market'
      AND (
        planet_vocation = 'neutral'
        OR g.branch = ANY(planet_vocations)
      )
  );

  RETURN jsonb_set(market_data, '{goods}', tradable_goods, false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_planet_workshop()
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.get_planet_workshop();
$function$;

CREATE OR REPLACE FUNCTION public.buy_market_good(
  p_good_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  good_channel text;
BEGIN
  SELECT g.sales_channel
  INTO good_channel
  FROM public.goods AS g
  WHERE g.code = p_good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INVALID_GOOD' USING ERRCODE = '22023';
  END IF;

  IF good_channel <> 'market' THEN
    RAISE EXCEPTION 'GOOD_SOLD_AT_WORKSHOP' USING ERRCODE = '55000';
  END IF;

  RETURN private.buy_market_good(p_good_code, p_quantity);
END;
$function$;

CREATE OR REPLACE FUNCTION public.sell_market_good(
  p_good_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  good_channel text;
BEGIN
  SELECT g.sales_channel
  INTO good_channel
  FROM public.goods AS g
  WHERE g.code = p_good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INVALID_GOOD' USING ERRCODE = '22023';
  END IF;

  IF good_channel <> 'market' THEN
    RAISE EXCEPTION 'GOOD_SOLD_AT_WORKSHOP' USING ERRCODE = '55000';
  END IF;

  RETURN private.sell_market_good(p_good_code, p_quantity);
END;
$function$;

CREATE OR REPLACE FUNCTION public.buy_workshop_good(
  p_good_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.buy_workshop_good(p_good_code, p_quantity);
$function$;

REVOKE ALL ON FUNCTION private.get_planet_workshop() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.buy_workshop_good(text, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.buy_market_good(text, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.sell_market_good(text, integer) FROM PUBLIC, anon, authenticated;

GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.get_planet_workshop() TO authenticated;
GRANT EXECUTE ON FUNCTION private.buy_workshop_good(text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION private.buy_market_good(text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION private.sell_market_good(text, integer) TO authenticated;

REVOKE ALL ON FUNCTION public.get_planet_market() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_planet_workshop() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.buy_market_good(text, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.sell_market_good(text, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.buy_workshop_good(text, integer) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.get_planet_market() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_planet_workshop() TO authenticated;
GRANT EXECUTE ON FUNCTION public.buy_market_good(text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.sell_market_good(text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.buy_workshop_good(text, integer) TO authenticated;

DO $migration$
DECLARE
  affected_system record;
  replacement_number integer;
BEGIN
  FOR affected_system IN
    SELECT
      m.system_x,
      m.system_y,
      m.system_z,
      count(*)::integer AS invalid_count
    FROM public.planetary_demand_missions AS m
    JOIN public.planets AS p
      ON p.system_x = m.system_x
     AND p.system_y = m.system_y
     AND p.system_z = m.system_z
     AND p.planet_number = m.destination_planet
    JOIN public.goods AS g ON g.code = m.good_code
    WHERE m.status = 'available'
      AND g.sales_channel = 'market'
      AND (
        g.branch = p.vocation
        OR g.branch = ANY(p.secondary_vocations)
      )
    GROUP BY m.system_x, m.system_y, m.system_z
  LOOP
    DELETE FROM public.planetary_demand_missions AS m
    USING public.planets AS p, public.goods AS g
    WHERE m.system_x = affected_system.system_x
      AND m.system_y = affected_system.system_y
      AND m.system_z = affected_system.system_z
      AND m.status = 'available'
      AND p.system_x = m.system_x
      AND p.system_y = m.system_y
      AND p.system_z = m.system_z
      AND p.planet_number = m.destination_planet
      AND g.code = m.good_code
      AND g.sales_channel = 'market'
      AND (
        g.branch = p.vocation
        OR g.branch = ANY(p.secondary_vocations)
      );

    FOR replacement_number IN 1..affected_system.invalid_count LOOP
      PERFORM private.create_planetary_demand_mission(
        affected_system.system_x,
        affected_system.system_y,
        affected_system.system_z
      );
    END LOOP;
  END LOOP;
END;
$migration$;
