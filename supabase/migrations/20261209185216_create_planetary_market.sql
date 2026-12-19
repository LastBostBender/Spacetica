ALTER TABLE public.ships
  ADD COLUMN cargo_capacity_m3 numeric(8,2) NOT NULL DEFAULT 15
  CHECK (cargo_capacity_m3 >= 0);

CREATE TABLE public.goods (
  code text PRIMARY KEY,
  name text NOT NULL,
  branch text NOT NULL CHECK (branch IN ('agriculture', 'mining', 'warfare', 'science', 'engineering')),
  cargo_volume_m3 numeric(8,2) NOT NULL CHECK (cargo_volume_m3 > 0),
  reference_price_credits bigint NOT NULL CHECK (reference_price_credits > 0)
);

INSERT INTO public.goods (code, name, branch, cargo_volume_m3, reference_price_credits)
VALUES
  ('freeze_dried_protein', 'Proteína liofilizada', 'agriculture', 1.00, 1000),
  ('copper_ore', 'Mineral de cobre', 'mining', 2.00, 1800),
  ('cobrelite_ammunition', 'Munición de cobrelita', 'warfare', 0.50, 600),
  ('analysis_probe', 'Sonda de análisis', 'science', 5.00, 6000),
  ('petreoro', 'Petreoro', 'engineering', 1.00, 1200);

CREATE TABLE public.ship_inventory (
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  good_code text NOT NULL REFERENCES public.goods(code) ON DELETE RESTRICT,
  quantity integer NOT NULL CHECK (quantity > 0),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (ship_id, good_code)
);

CREATE TABLE public.market_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  system_x smallint NOT NULL,
  system_y smallint NOT NULL,
  system_z smallint NOT NULL,
  planet_number smallint NOT NULL,
  good_code text NOT NULL REFERENCES public.goods(code) ON DELETE RESTRICT,
  side text NOT NULL CHECK (side IN ('buy', 'sell')),
  quantity integer NOT NULL CHECK (quantity > 0),
  unit_price_credits bigint NOT NULL CHECK (unit_price_credits > 0),
  total_credits bigint NOT NULL CHECK (total_credits > 0),
  cargo_volume_m3 numeric(12,2) NOT NULL CHECK (cargo_volume_m3 > 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT market_transactions_planet_fkey
    FOREIGN KEY (system_x, system_y, system_z, planet_number)
    REFERENCES public.planets (system_x, system_y, system_z, planet_number)
);

CREATE INDEX ship_inventory_ship_id_idx ON public.ship_inventory (ship_id);
CREATE INDEX market_transactions_ship_created_idx
  ON public.market_transactions (ship_id, created_at DESC);

ALTER TABLE public.goods ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ship_inventory ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.market_transactions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Authenticated players can read the goods catalog"
  ON public.goods
  FOR SELECT
  TO authenticated
  USING (true);

CREATE POLICY "Players can read their own ship inventory"
  ON public.ship_inventory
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

CREATE POLICY "Players can read their own market transactions"
  ON public.market_transactions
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

GRANT SELECT ON public.goods TO authenticated, service_role;
GRANT SELECT ON public.ship_inventory, public.market_transactions TO authenticated, service_role;
GRANT ALL ON public.goods, public.ship_inventory, public.market_transactions TO service_role;

CREATE SCHEMA IF NOT EXISTS private;

CREATE OR REPLACE FUNCTION private.market_ship_is_docked(p_ship_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.ships AS s
    WHERE s.id = p_ship_id
      AND s.space_x IS NULL
      AND s.space_y IS NULL
      AND s.local_zone_trip_id IS NULL
      AND s.local_zone_side IS NULL
      AND s.local_zone_coordinate IS NULL
      AND NOT EXISTS (
        SELECT 1
        FROM public.ship_planetary_travels AS t
        WHERE t.ship_id = s.id
          AND t.completed_at IS NULL
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.ship_interplanetary_travels AS t
        WHERE t.ship_id = s.id
          AND t.completed_at IS NULL
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.interstellar_carrier_reservations AS r
        WHERE r.ship_id = s.id
          AND (
            r.status IN ('boarded', 'in_transit')
            OR (r.status = 'reserved' AND r.reservation_expires_at > clock_timestamp())
          )
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.interstellar_carrier_walkup_queue AS q
        WHERE q.ship_id = s.id
          AND q.status = 'waiting'
      )
  );
$function$;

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
  ) AS price_data;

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
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_planet public.planets%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_inventory_quantity integer := 0;
  v_used_cargo numeric(12,2);
  v_added_cargo numeric(12,2);
  v_modifier numeric(4,2);
  v_unit_price bigint;
  v_total bigint;
  v_new_credits bigint;
  v_new_used_cargo numeric(12,2);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;
  IF NOT private.market_ship_is_docked(v_ship.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT g.*
  INTO v_good
  FROM public.goods AS g
  WHERE g.code = p_good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INVALID_GOOD' USING ERRCODE = '22023';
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

  v_modifier := CASE
    WHEN v_planet.vocation = v_good.branch THEN 0.70
    WHEN v_planet.secondary_vocations[1] = v_good.branch THEN 0.85
    WHEN v_planet.secondary_vocations[2] = v_good.branch THEN 0.90
    ELSE 1.00
  END;
  v_unit_price := round(v_good.reference_price_credits * v_modifier * 1.10)::bigint;
  v_total := v_unit_price * p_quantity;
  v_added_cargo := v_good.cargo_volume_m3 * p_quantity;

  IF v_ship.credits < v_total THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '23514';
  END IF;

  SELECT COALESCE(SUM(i.quantity * g.cargo_volume_m3), 0)
  INTO v_used_cargo
  FROM public.ship_inventory AS i
  JOIN public.goods AS g ON g.code = i.good_code
  WHERE i.ship_id = v_ship.id;

  IF v_used_cargo + v_added_cargo > v_ship.cargo_capacity_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;

  v_new_credits := v_ship.credits - v_total;
  v_new_used_cargo := v_used_cargo + v_added_cargo;

  UPDATE public.ships AS s
  SET credits = v_new_credits
  WHERE s.id = v_ship.id;

  INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
  VALUES (v_ship.id, v_good.code, p_quantity, clock_timestamp())
  ON CONFLICT (ship_id, good_code)
  DO UPDATE
    SET quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
        updated_at = EXCLUDED.updated_at;

  INSERT INTO public.market_transactions (
    ship_id, system_x, system_y, system_z, planet_number,
    good_code, side, quantity, unit_price_credits, total_credits, cargo_volume_m3
  )
  VALUES (
    v_ship.id, v_ship.x, v_ship.y, v_ship.z, v_ship.planet_number,
    v_good.code, 'buy', p_quantity, v_unit_price, v_total, v_added_cargo
  );

  RETURN jsonb_build_object(
    'side', 'buy',
    'good_code', v_good.code,
    'good_name', v_good.name,
    'quantity', p_quantity,
    'unit_price_credits', v_unit_price,
    'total_credits', v_total,
    'credits', v_new_credits,
    'used_cargo_m3', v_new_used_cargo,
    'cargo_capacity_m3', v_ship.cargo_capacity_m3,
    'free_cargo_m3', v_ship.cargo_capacity_m3 - v_new_used_cargo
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
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_planet public.planets%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_inventory_quantity integer := 0;
  v_used_cargo numeric(12,2);
  v_removed_cargo numeric(12,2);
  v_modifier numeric(4,2);
  v_unit_price bigint;
  v_total bigint;
  v_new_credits bigint;
  v_new_used_cargo numeric(12,2);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;
  IF NOT private.market_ship_is_docked(v_ship.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT g.*
  INTO v_good
  FROM public.goods AS g
  WHERE g.code = p_good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INVALID_GOOD' USING ERRCODE = '22023';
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

  SELECT i.quantity
  INTO v_inventory_quantity
  FROM public.ship_inventory AS i
  WHERE i.ship_id = v_ship.id
    AND i.good_code = v_good.code
  FOR UPDATE;

  IF NOT FOUND OR v_inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;

  v_modifier := CASE
    WHEN v_planet.vocation = v_good.branch THEN 0.70
    WHEN v_planet.secondary_vocations[1] = v_good.branch THEN 0.85
    WHEN v_planet.secondary_vocations[2] = v_good.branch THEN 0.90
    ELSE 1.00
  END;
  v_unit_price := round(v_good.reference_price_credits * v_modifier * 0.90)::bigint;
  v_total := v_unit_price * p_quantity;
  v_removed_cargo := v_good.cargo_volume_m3 * p_quantity;

  SELECT COALESCE(SUM(i.quantity * g.cargo_volume_m3), 0)
  INTO v_used_cargo
  FROM public.ship_inventory AS i
  JOIN public.goods AS g ON g.code = i.good_code
  WHERE i.ship_id = v_ship.id;

  v_new_credits := v_ship.credits + v_total;
  v_new_used_cargo := v_used_cargo - v_removed_cargo;

  IF v_inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory
    WHERE ship_id = v_ship.id
      AND good_code = v_good.code;
  ELSE
    UPDATE public.ship_inventory
    SET quantity = quantity - p_quantity,
        updated_at = clock_timestamp()
    WHERE ship_id = v_ship.id
      AND good_code = v_good.code;
  END IF;

  UPDATE public.ships AS s
  SET credits = v_new_credits
  WHERE s.id = v_ship.id;

  INSERT INTO public.market_transactions (
    ship_id, system_x, system_y, system_z, planet_number,
    good_code, side, quantity, unit_price_credits, total_credits, cargo_volume_m3
  )
  VALUES (
    v_ship.id, v_ship.x, v_ship.y, v_ship.z, v_ship.planet_number,
    v_good.code, 'sell', p_quantity, v_unit_price, v_total, v_removed_cargo
  );

  RETURN jsonb_build_object(
    'side', 'sell',
    'good_code', v_good.code,
    'good_name', v_good.name,
    'quantity', p_quantity,
    'unit_price_credits', v_unit_price,
    'total_credits', v_total,
    'credits', v_new_credits,
    'used_cargo_m3', v_new_used_cargo,
    'cargo_capacity_m3', v_ship.cargo_capacity_m3,
    'free_cargo_m3', v_ship.cargo_capacity_m3 - v_new_used_cargo
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_planet_market()
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.get_planet_market();
$function$;

CREATE OR REPLACE FUNCTION public.buy_market_good(p_good_code text, p_quantity integer)
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.buy_market_good(p_good_code, p_quantity);
$function$;

CREATE OR REPLACE FUNCTION public.sell_market_good(p_good_code text, p_quantity integer)
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.sell_market_good(p_good_code, p_quantity);
$function$;

REVOKE ALL ON FUNCTION private.market_ship_is_docked(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.get_planet_market() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.buy_market_good(text, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.sell_market_good(text, integer) FROM PUBLIC, anon, authenticated;

GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.get_planet_market() TO authenticated;
GRANT EXECUTE ON FUNCTION private.buy_market_good(text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION private.sell_market_good(text, integer) TO authenticated;

REVOKE ALL ON FUNCTION public.get_planet_market() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.buy_market_good(text, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.sell_market_good(text, integer) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.get_planet_market() TO authenticated;
GRANT EXECUTE ON FUNCTION public.buy_market_good(text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.sell_market_good(text, integer) TO authenticated;