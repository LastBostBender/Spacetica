-- Packaged ship modules: storage and reversible installation/removal.
ALTER TABLE public.ship_module_catalog
  ADD COLUMN packaged_volume_m3 numeric(8,2);

UPDATE public.ship_module_catalog
SET packaged_volume_m3 = GREATEST(0.10, ROUND(physical_volume_m3 * 0.20, 2));

ALTER TABLE public.ship_module_catalog
  ALTER COLUMN packaged_volume_m3 SET NOT NULL,
  ADD CONSTRAINT ship_module_catalog_packaged_volume_positive CHECK (packaged_volume_m3 > 0);

COMMENT ON COLUMN public.ship_module_catalog.packaged_volume_m3 IS
  'Cargo volume occupied by the module while packaged; separate from installed physical hull volume.';

CREATE TABLE public.ship_module_inventory (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  module_code text NOT NULL REFERENCES public.ship_module_catalog(module_code),
  packaged_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX ship_module_inventory_ship_id_idx
  ON public.ship_module_inventory(ship_id);
CREATE INDEX ship_module_inventory_module_code_idx
  ON public.ship_module_inventory(module_code);

ALTER TABLE public.ship_module_inventory ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Players can read their own packaged modules"
ON public.ship_module_inventory
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.ships AS s
    WHERE s.id = ship_module_inventory.ship_id
      AND s.player_id = (SELECT auth.uid())
  )
);

REVOKE ALL ON TABLE public.ship_module_inventory FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.ship_module_inventory TO authenticated;

CREATE OR REPLACE FUNCTION private.ship_used_cargo_volume(p_ship_id uuid)
 RETURNS numeric
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT COALESCE((SELECT SUM(i.quantity*g.cargo_volume_m3) FROM public.ship_inventory i JOIN public.goods g ON g.code=i.good_code WHERE i.ship_id=p_ship_id),0)
       + COALESCE((SELECT SUM(c.packaged_volume_m3) FROM public.ship_module_inventory i JOIN public.ship_module_catalog c ON c.module_code=i.module_code WHERE i.ship_id=p_ship_id),0);
$function$
;

CREATE OR REPLACE FUNCTION private.buy_market_good(p_good_code text, p_quantity integer)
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

  SELECT private.ship_used_cargo_volume(s.id) INTO used_cargo;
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
$function$
;

CREATE OR REPLACE FUNCTION private.buy_workshop_good(p_good_code text, p_quantity integer)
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

  SELECT private.ship_used_cargo_volume(s.id) INTO used_cargo;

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
$function$
;

CREATE OR REPLACE FUNCTION private.sell_market_good(p_good_code text, p_quantity integer)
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

  SELECT private.ship_used_cargo_volume(s.id) INTO used_cargo;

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
$function$
;

CREATE OR REPLACE FUNCTION private.sell_workshop_good(p_good_code text, p_quantity integer)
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
    AND sales_channel = 'workshop'
    AND (functional_type = 'fuel' OR branch = 'warfare');

  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_NOT_AVAILABLE_AT_ASTILLERO' USING ERRCODE = '22023';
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

  SELECT quantity
  INTO inventory_quantity
  FROM public.ship_inventory
  WHERE ship_id = s.id
    AND good_code = g.code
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

  SELECT private.ship_used_cargo_volume(s.id) INTO used_cargo;

  IF t.treasury_credits < total THEN
    RAISE EXCEPTION 'INSUFFICIENT_MARKET_TREASURY' USING ERRCODE = '23514';
  END IF;

  IF inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory
    WHERE ship_id = s.id
      AND good_code = g.code;
  ELSE
    UPDATE public.ship_inventory
    SET quantity = quantity - p_quantity,
        updated_at = clock_timestamp()
    WHERE ship_id = s.id
      AND good_code = g.code;
  END IF;

  UPDATE public.ships
  SET credits = credits + total
  WHERE id = s.id;

  UPDATE public.bank_treasuries
  SET treasury_credits = treasury_credits - total,
      updated_at = clock_timestamp()
  WHERE system_x = s.x
    AND system_y = s.y
    AND system_z = s.z;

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
$function$
;

CREATE OR REPLACE FUNCTION private.get_planet_market()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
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

  SELECT private.ship_used_cargo_volume(v_ship.id) INTO v_used_cargo;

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
$function$
;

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
  v_used_cargo numeric(12,2);
  v_occupied_volume numeric(12,2);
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
  WHERE g.sales_channel = 'workshop'
    AND (g.functional_type = 'fuel' OR g.branch = 'warfare');

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'code', g.code,
        'name', g.name,
        'branch', g.branch,
        'functional_type', g.functional_type,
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
        'food_capacity', c.food_capacity,
        'water_capacity', c.water_capacity,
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
$function$
;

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

  SELECT COALESCE(sum(c.physical_volume_m3), 0)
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
      'id', inventory.id, 'module_code', c.module_code, 'family', c.family,
      'name', c.name, 'tier', c.tier, 'generation', c.generation,
      'physical_volume_m3', c.physical_volume_m3, 'packaged_volume_m3', c.packaged_volume_m3,
      'cargo_capacity_m3', c.cargo_capacity_m3, 'fuel_capacity', c.fuel_capacity,
      'food_capacity', c.food_capacity, 'water_capacity', c.water_capacity,
      'crew_capacity', c.crew_capacity, 'accepted_fuel_types', c.accepted_fuel_types,
      'properties', c.properties
    ) ORDER BY c.family, inventory.packaged_at, inventory.id), '[]'::jsonb)
  INTO v_packaged_modules
  FROM public.ship_module_inventory AS inventory
  JOIN public.ship_module_catalog AS c ON c.module_code = inventory.module_code
  WHERE inventory.ship_id = v_ship.id;

  SELECT private.ship_used_cargo_volume(v_ship.id),
    COALESCE(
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
  INTO v_used_cargo, v_cargo_items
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
$function$
;

CREATE OR REPLACE FUNCTION private.buy_ship_module(p_module_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE uid uuid:=auth.uid(); ship_id_value uuid; initial_ship public.ships%ROWTYPE; s public.ships%ROWTYPE;
 c public.ship_module_catalog%ROWTYPE; t public.bank_treasuries%ROWTYPE; used_cargo numeric(12,2);
 total bigint; spread bigint; packaged_id uuid;
BEGIN
 IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
 IF p_module_code IS NULL OR btrim(p_module_code)='' THEN RAISE EXCEPTION 'INVALID_MODULE' USING ERRCODE='22023'; END IF;
 SELECT id INTO ship_id_value FROM public.ships WHERE player_id=uid;
 IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 SELECT * INTO initial_ship FROM public.ships WHERE id=ship_id_value;
 IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 SELECT * INTO t FROM public.bank_treasuries WHERE system_x=initial_ship.x AND system_y=initial_ship.y AND system_z=initial_ship.z FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 SELECT * INTO s FROM public.ships WHERE id=ship_id_value FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 IF s.x<>initial_ship.x OR s.y<>initial_ship.y OR s.z<>initial_ship.z THEN RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE='40001'; END IF;
 IF NOT private.market_ship_is_docked(s.id) THEN RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE='55000'; END IF;
 SELECT * INTO c FROM public.ship_module_catalog WHERE module_code=p_module_code FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'MODULE_NOT_AVAILABLE_AT_ASTILLERO' USING ERRCODE='22023'; END IF;
 used_cargo:=private.ship_used_cargo_volume(s.id);
 IF used_cargo+c.packaged_volume_m3>s.cargo_capacity_m3 THEN RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE='23514'; END IF;
 total:=round(c.reference_price_credits*1.10)::bigint; spread:=greatest(0,total-c.reference_price_credits);
 IF s.credits<total THEN RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE='23514'; END IF;
 UPDATE public.ships SET credits=credits-total WHERE id=s.id;
 INSERT INTO public.ship_module_inventory(ship_id,module_code) VALUES(s.id,c.module_code) RETURNING id INTO packaged_id;
 IF spread>0 THEN UPDATE public.bank_treasuries SET treasury_credits=treasury_credits+spread,updated_at=clock_timestamp() WHERE system_x=s.x AND system_y=s.y AND system_z=s.z; END IF;
 INSERT INTO public.bank_transactions(system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,treasury_delta_credits,ship_delta_credits,metadata)
 VALUES(s.x,s.y,s.z,uid,s.id,'ship_module_purchase',total,spread,-total,
 jsonb_build_object('module_code',c.module_code,'module_name',c.name,'unit_price_credits',total,'channel','astillero','packaged',true));
 RETURN jsonb_build_object('module_id',packaged_id,'module_code',c.module_code,'module_name',c.name,'packaged_volume_m3',c.packaged_volume_m3,
 'unit_price_credits',total,'total_credits',total,'credits',s.credits-total,'used_cargo_m3',used_cargo+c.packaged_volume_m3,
 'cargo_capacity_m3',s.cargo_capacity_m3,'free_cargo_m3',s.cargo_capacity_m3-used_cargo-c.packaged_volume_m3);
END;
$function$
;

CREATE OR REPLACE FUNCTION private.install_ship_module(p_module_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE uid uuid:=auth.uid(); s public.ships%ROWTYPE; packaged public.ship_module_inventory%ROWTYPE; c public.ship_module_catalog%ROWTYPE; occupied numeric(12,2);
BEGIN
 IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
 SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 IF NOT private.market_ship_is_docked(s.id) THEN RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE='55000'; END IF;
 SELECT * INTO packaged FROM public.ship_module_inventory WHERE id=p_module_id AND ship_id=s.id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'PACKAGED_MODULE_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 SELECT * INTO c FROM public.ship_module_catalog WHERE module_code=packaged.module_code FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'MODULE_NOT_AVAILABLE' USING ERRCODE='P0002'; END IF;
 SELECT COALESCE(SUM(cat.physical_volume_m3),0) INTO occupied FROM public.ship_modules m JOIN public.ship_module_catalog cat ON cat.module_code=m.module_code WHERE m.ship_id=s.id;
 IF occupied+c.physical_volume_m3>s.hull_volume_m3 THEN RAISE EXCEPTION 'INSUFFICIENT_HULL_VOLUME' USING ERRCODE='23514'; END IF;
 INSERT INTO public.ship_modules(id,ship_id,module_code) VALUES(packaged.id,s.id,packaged.module_code);
 DELETE FROM public.ship_module_inventory WHERE id=packaged.id AND ship_id=s.id;
 RETURN jsonb_build_object('module_id',packaged.id,'module_code',c.module_code,'module_name',c.name,'occupied_module_volume_m3',occupied+c.physical_volume_m3,'hull_volume_m3',s.hull_volume_m3,'free_module_volume_m3',s.hull_volume_m3-occupied-c.physical_volume_m3);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.install_ship_module(p_module_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ SELECT private.install_ship_module(p_module_id); $function$
;

CREATE OR REPLACE FUNCTION private.remove_ship_module(p_module_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE uid uuid:=auth.uid(); s public.ships%ROWTYPE; installed public.ship_modules%ROWTYPE; c public.ship_module_catalog%ROWTYPE;
 used_after numeric(12,2); next_cargo numeric(12,2);
 next_fuel integer; next_food integer; next_water integer; occupied_after numeric(12,2);
BEGIN
 IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
 SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 IF NOT private.market_ship_is_docked(s.id) THEN RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE='55000'; END IF;
 SELECT * INTO installed FROM public.ship_modules WHERE id=p_module_id AND ship_id=s.id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'INSTALLED_MODULE_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 SELECT * INTO c FROM public.ship_module_catalog WHERE module_code=installed.module_code FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'MODULE_NOT_AVAILABLE' USING ERRCODE='P0002'; END IF;
 used_after:=private.ship_used_cargo_volume(s.id)+c.packaged_volume_m3;
 SELECT COALESCE(SUM(cat.cargo_capacity_m3),0) INTO next_cargo FROM public.ship_modules m JOIN public.ship_module_catalog cat ON cat.module_code=m.module_code WHERE m.ship_id=s.id AND m.id<>installed.id;
 IF used_after>next_cargo THEN RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE='23514'; END IF;
 SELECT GREATEST(1,COALESCE(SUM(cat.fuel_capacity),0))::integer,
        GREATEST(1,COALESCE(SUM(cat.food_capacity),0))::integer,
        GREATEST(1,COALESCE(SUM(cat.water_capacity),0))::integer
 INTO next_fuel,next_food,next_water
 FROM public.ship_modules m
 JOIN public.ship_module_catalog cat ON cat.module_code=m.module_code
 WHERE m.ship_id=s.id AND m.id<>installed.id;
 IF s.fuel>next_fuel OR s.food>next_food OR s.water>next_water THEN
   RAISE EXCEPTION 'MODULE_RESOURCE_CAPACITY_IN_USE' USING ERRCODE='23514';
 END IF;
 SELECT COALESCE(SUM(cat.physical_volume_m3),0) INTO occupied_after
 FROM public.ship_modules m
 JOIN public.ship_module_catalog cat ON cat.module_code=m.module_code
 WHERE m.ship_id=s.id AND m.id<>installed.id;
 INSERT INTO public.ship_module_inventory(id,ship_id,module_code) VALUES(installed.id,s.id,installed.module_code);
 DELETE FROM public.ship_modules WHERE id=installed.id AND ship_id=s.id;
 RETURN jsonb_build_object('module_id',installed.id,'module_code',c.module_code,'module_name',c.name,'packaged_volume_m3',c.packaged_volume_m3,'used_cargo_m3',used_after,'cargo_capacity_m3',next_cargo,'free_cargo_m3',next_cargo-used_after,'occupied_module_volume_m3',occupied_after,'hull_volume_m3',s.hull_volume_m3,'free_module_volume_m3',s.hull_volume_m3-occupied_after);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.remove_ship_module(p_module_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ SELECT private.remove_ship_module(p_module_id); $function$
;


REVOKE ALL ON FUNCTION private.ship_used_cargo_volume(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.ship_used_cargo_volume(uuid) TO authenticated;

REVOKE ALL ON FUNCTION private.buy_ship_module(text) FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.buy_ship_module(text) TO authenticated;

REVOKE ALL ON FUNCTION private.install_ship_module(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.remove_ship_module(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.install_ship_module(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.remove_ship_module(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.install_ship_module(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.remove_ship_module(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.install_ship_module(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_ship_module(uuid) TO authenticated;
