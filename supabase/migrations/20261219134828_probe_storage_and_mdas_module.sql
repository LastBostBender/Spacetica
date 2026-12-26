ALTER TABLE public.goods
  ADD COLUMN probe_type text;

ALTER TABLE public.goods
  ADD CONSTRAINT goods_probe_type_format_check
  CHECK (
    probe_type IS NULL
    OR (
      probe_type = btrim(probe_type)
      AND probe_type ~ '^[a-z][a-z0-9_]*$'
      AND physical_state = 'discrete'
      AND quantity_unit = 'unit'
    )
  );

CREATE INDEX goods_probe_type_idx
  ON public.goods(probe_type)
  WHERE probe_type IS NOT NULL;

UPDATE public.goods
SET probe_type = 'analysis'
WHERE code = 'analysis_probe';

CREATE TABLE public.ship_probe_inventory (
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  probe_code text NOT NULL REFERENCES public.goods(code),
  quantity integer NOT NULL CHECK (quantity > 0),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (ship_id, probe_code)
);

CREATE INDEX ship_probe_inventory_probe_code_idx
  ON public.ship_probe_inventory(probe_code);

ALTER TABLE public.ship_probe_inventory ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Players can read their own stored probes"
ON public.ship_probe_inventory
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.ships AS s
    WHERE s.id = ship_probe_inventory.ship_id
      AND s.player_id = (SELECT auth.uid())
  )
);

REVOKE ALL ON TABLE public.ship_probe_inventory FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.ship_probe_inventory TO authenticated;

CREATE TABLE public.ship_mdas_probe_slots (
  module_id uuid NOT NULL REFERENCES public.ship_modules(id) ON DELETE CASCADE,
  slot_number smallint NOT NULL CHECK (slot_number BETWEEN 1 AND 5),
  probe_code text NOT NULL REFERENCES public.goods(code),
  integrated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (module_id, slot_number)
);

CREATE INDEX ship_mdas_probe_slots_probe_code_idx
  ON public.ship_mdas_probe_slots(probe_code);

ALTER TABLE public.ship_mdas_probe_slots ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Players can read probes integrated in their own MDAS"
ON public.ship_mdas_probe_slots
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.ship_modules AS m
    JOIN public.ships AS s ON s.id = m.ship_id
    WHERE m.id = ship_mdas_probe_slots.module_id
      AND s.player_id = (SELECT auth.uid())
  )
);

REVOKE ALL ON TABLE public.ship_mdas_probe_slots FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.ship_mdas_probe_slots TO authenticated;

INSERT INTO public.ship_probe_inventory (ship_id, probe_code, quantity)
SELECT i.ship_id, i.good_code, i.quantity::integer
FROM public.ship_inventory AS i
JOIN public.goods AS g ON g.code = i.good_code
WHERE g.probe_type IS NOT NULL
  AND i.quantity = trunc(i.quantity)
ON CONFLICT (ship_id, probe_code)
DO UPDATE SET
  quantity = public.ship_probe_inventory.quantity + EXCLUDED.quantity,
  updated_at = clock_timestamp();

DO $migration$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.ship_inventory AS i
    JOIN public.goods AS g ON g.code = i.good_code
    WHERE g.probe_type IS NOT NULL
      AND i.quantity <> trunc(i.quantity)
  ) THEN
    RAISE EXCEPTION 'PROBE_INVENTORY_CONTAINS_FRACTIONAL_UNITS';
  END IF;
END;
$migration$;

DELETE FROM public.ship_inventory AS i
USING public.goods AS g
WHERE g.code = i.good_code
  AND g.probe_type IS NOT NULL;

INSERT INTO public.ship_module_catalog (
  module_code,
  family,
  name,
  description,
  tier,
  physical_volume_m3,
  packaged_volume_m3,
  cargo_capacity_m3,
  fuel_capacity,
  food_capacity,
  water_capacity,
  crew_capacity,
  accepted_fuel_types,
  properties,
  reference_price_credits,
  generation,
  liquid_capacity_l
)
VALUES (
  'mdas_basic',
  'mdas',
  'MDAS',
  'Módulo de despliegue y acoplamiento de sondas. Almacena hasta cinco sondas de análisis.',
  'basic',
  2.00,
  0.40,
  0,
  0,
  0,
  0,
  0,
  ARRAY[]::text[],
  jsonb_build_object(
    'probe_capacity', 5,
    'supported_probe_types', jsonb_build_array('analysis')
  ),
  50000,
  1,
  0
)
ON CONFLICT (module_code)
DO UPDATE SET
  family = EXCLUDED.family,
  name = EXCLUDED.name,
  description = EXCLUDED.description,
  tier = EXCLUDED.tier,
  physical_volume_m3 = EXCLUDED.physical_volume_m3,
  packaged_volume_m3 = EXCLUDED.packaged_volume_m3,
  cargo_capacity_m3 = EXCLUDED.cargo_capacity_m3,
  fuel_capacity = EXCLUDED.fuel_capacity,
  food_capacity = EXCLUDED.food_capacity,
  water_capacity = EXCLUDED.water_capacity,
  crew_capacity = EXCLUDED.crew_capacity,
  accepted_fuel_types = EXCLUDED.accepted_fuel_types,
  properties = EXCLUDED.properties,
  reference_price_credits = EXCLUDED.reference_price_credits,
  generation = EXCLUDED.generation,
  liquid_capacity_l = EXCLUDED.liquid_capacity_l;

CREATE OR REPLACE FUNCTION private.ship_used_cargo_volume(p_ship_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path TO ''
AS $function$
  SELECT
    COALESCE((
      SELECT SUM(i.quantity * g.cargo_volume_m3)
      FROM public.ship_inventory AS i
      JOIN public.goods AS g ON g.code = i.good_code
      WHERE i.ship_id = p_ship_id
        AND g.probe_type IS NULL
        AND NOT (g.physical_state = 'liquid' AND g.quantity_unit = 'L')
    ), 0)
    +
    COALESCE((
      SELECT SUM(i.quantity * g.cargo_volume_m3)
      FROM public.ship_probe_inventory AS i
      JOIN public.goods AS g ON g.code = i.probe_code
      WHERE i.ship_id = p_ship_id
    ), 0)
    +
    COALESCE((
      SELECT SUM(c.packaged_volume_m3)
      FROM public.ship_module_inventory AS i
      JOIN public.ship_module_catalog AS c ON c.module_code = i.module_code
      WHERE i.ship_id = p_ship_id
        AND NOT (
          c.family = 'cargo_bay'
          AND NOT EXISTS (
            SELECT 1
            FROM public.ship_modules AS installed
            JOIN public.ship_module_catalog AS installed_catalog
              ON installed_catalog.module_code = installed.module_code
            WHERE installed.ship_id = p_ship_id
              AND installed_catalog.family = 'cargo_bay'
          )
          AND i.id = (
            SELECT recovery.id
            FROM public.ship_module_inventory AS recovery
            JOIN public.ship_module_catalog AS recovery_catalog
              ON recovery_catalog.module_code = recovery.module_code
            WHERE recovery.ship_id = p_ship_id
              AND recovery_catalog.family = 'cargo_bay'
            ORDER BY recovery.packaged_at, recovery.id
            LIMIT 1
          )
        )
    ), 0);
$function$;

CREATE OR REPLACE FUNCTION private.ship_sellable_good_quantity(
  p_ship_id uuid,
  p_good_code text
)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN g.probe_type IS NOT NULL THEN COALESCE((
      SELECT i.quantity::numeric
      FROM public.ship_probe_inventory AS i
      WHERE i.ship_id = p_ship_id
        AND i.probe_code = p_good_code
    ), 0)
    ELSE COALESCE((
      SELECT i.quantity
      FROM public.ship_inventory AS i
      WHERE i.ship_id = p_ship_id
        AND i.good_code = p_good_code
    ), 0)
    + CASE
        WHEN g.physical_state = 'liquid' AND g.quantity_unit = 'L' THEN COALESCE((
          SELECT SUM(contents.quantity_l)
          FROM private.ship_liquid_tank_contents AS contents
          JOIN public.ship_modules AS m ON m.id = contents.ship_module_id
          JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
          WHERE m.ship_id = p_ship_id
            AND c.family = 'liquid_tank'
            AND contents.good_code = p_good_code
        ), 0)
        ELSE 0
      END
  END
  FROM public.goods AS g
  WHERE g.code = p_good_code;
$function$;

CREATE OR REPLACE FUNCTION private.remove_ship_liquid_stock(
  p_ship_id uuid,
  p_good_code text,
  p_quantity numeric
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_tank record;
  v_remaining numeric(18,6) := p_quantity;
  v_take numeric(18,6);
  v_inventory numeric(14,6);
  v_probe_type text;
  v_probe_inventory integer;
BEGIN
  IF p_quantity IS NULL OR p_quantity <= 0 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT probe_type
  INTO v_probe_type
  FROM public.goods
  WHERE code = p_good_code;

  IF v_probe_type IS NOT NULL THEN
    IF p_quantity <> trunc(p_quantity) THEN
      RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
    END IF;

    SELECT quantity
    INTO v_probe_inventory
    FROM public.ship_probe_inventory
    WHERE ship_id = p_ship_id
      AND probe_code = p_good_code
    FOR UPDATE;

    IF NOT FOUND OR v_probe_inventory < p_quantity THEN
      RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
    END IF;

    IF v_probe_inventory = p_quantity THEN
      DELETE FROM public.ship_probe_inventory
      WHERE ship_id = p_ship_id
        AND probe_code = p_good_code;
    ELSE
      UPDATE public.ship_probe_inventory
      SET quantity = quantity - p_quantity::integer,
          updated_at = clock_timestamp()
      WHERE ship_id = p_ship_id
        AND probe_code = p_good_code;
    END IF;
    RETURN;
  END IF;

  FOR v_tank IN
    SELECT contents.ship_module_id, contents.quantity_l
    FROM private.ship_liquid_tank_contents AS contents
    JOIN public.ship_modules AS m ON m.id = contents.ship_module_id
    JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
    WHERE m.ship_id = p_ship_id
      AND c.family = 'liquid_tank'
      AND contents.good_code = p_good_code
    ORDER BY m.installed_at, m.id
    FOR UPDATE OF contents
  LOOP
    EXIT WHEN v_remaining <= 0.0000005;
    v_take := LEAST(v_remaining, v_tank.quantity_l);

    IF v_tank.quantity_l - v_take <= 0.0000005 THEN
      DELETE FROM private.ship_liquid_tank_contents
      WHERE ship_module_id = v_tank.ship_module_id;
    ELSE
      UPDATE private.ship_liquid_tank_contents
      SET quantity_l = quantity_l - v_take,
          updated_at = clock_timestamp()
      WHERE ship_module_id = v_tank.ship_module_id;
    END IF;

    v_remaining := GREATEST(0, v_remaining - v_take);
  END LOOP;

  IF v_remaining > 0.0000005 THEN
    SELECT i.quantity
    INTO v_inventory
    FROM public.ship_inventory AS i
    WHERE i.ship_id = p_ship_id
      AND i.good_code = p_good_code
    FOR UPDATE;

    IF NOT FOUND OR v_inventory < v_remaining THEN
      RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
    END IF;

    IF v_inventory - v_remaining <= 0.0000005 THEN
      DELETE FROM public.ship_inventory
      WHERE ship_id = p_ship_id
        AND good_code = p_good_code;
    ELSE
      UPDATE public.ship_inventory
      SET quantity = quantity - v_remaining,
          updated_at = clock_timestamp()
      WHERE ship_id = p_ship_id
        AND good_code = p_good_code;
    END IF;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION private.buy_market_good(
  p_good_code text,
  p_quantity integer
)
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
  used_cargo numeric(16,9);
  added_cargo numeric(16,9);
  modifier numeric(4,2);
  unit_price bigint;
  total bigint;
  base_total bigint;
  spread bigint;
  new_used_cargo numeric(16,9);
  v_is_liquid boolean;
  v_is_probe boolean;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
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

  SELECT * INTO g
  FROM public.goods
  WHERE code = p_good_code
    AND sales_channel = 'market';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_SOLD_AT_WORKSHOP' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO p
  FROM public.planets
  WHERE system_x = s.x
    AND system_y = s.y
    AND system_z = s.z
    AND planet_number = s.planet_number;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_PLANET_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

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
  v_is_liquid := g.physical_state = 'liquid' AND g.quantity_unit = 'L';
  v_is_probe := g.probe_type IS NOT NULL;
  added_cargo := CASE
    WHEN v_is_liquid THEN 0
    ELSE g.cargo_volume_m3 * p_quantity
  END;

  IF s.credits < total THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '23514';
  END IF;

  SELECT private.ship_used_cargo_volume(s.id)
  INTO used_cargo;

  IF v_is_liquid THEN
    PERFORM private.route_purchased_liquid(s.id, g.code, p_quantity);
  ELSIF used_cargo + added_cargo > s.cargo_capacity_m3 THEN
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

  IF NOT v_is_liquid THEN
    IF v_is_probe THEN
      INSERT INTO public.ship_probe_inventory (
        ship_id, probe_code, quantity, updated_at
      )
      VALUES (s.id, g.code, p_quantity, clock_timestamp())
      ON CONFLICT (ship_id, probe_code)
      DO UPDATE SET
        quantity = public.ship_probe_inventory.quantity + EXCLUDED.quantity,
        updated_at = EXCLUDED.updated_at;
    ELSE
      INSERT INTO public.ship_inventory (
        ship_id, good_code, quantity, updated_at
      )
      VALUES (s.id, g.code, p_quantity, clock_timestamp())
      ON CONFLICT (ship_id, good_code)
      DO UPDATE SET
        quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
        updated_at = EXCLUDED.updated_at;
    END IF;
  END IF;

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
    VALUES (
      s.x, s.y, s.z, uid, s.id, 'market_spread_income', spread, spread, 0
    );
  END IF;

  new_used_cargo := used_cargo + added_cargo;

  RETURN jsonb_build_object(
    'side', 'buy',
    'good_code', g.code,
    'good_name', g.name,
    'probe_type', g.probe_type,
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

CREATE OR REPLACE FUNCTION private.integrate_probe_to_mdas(
  p_probe_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  s public.ships%ROWTYPE;
  g public.goods%ROWTYPE;
  v_inventory_quantity integer;
  v_installed_mdas_count integer;
  v_compatible_mdas_count integer;
  v_free_slot_count integer;
  v_integrated integer := 0;
  v_slot record;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 5 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT *
  INTO s
  FROM public.ships
  WHERE player_id = uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO g
  FROM public.goods
  WHERE code = p_probe_code
    AND probe_type IS NOT NULL
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PROBE_NOT_AVAILABLE' USING ERRCODE = '22023';
  END IF;

  SELECT quantity
  INTO v_inventory_quantity
  FROM public.ship_probe_inventory
  WHERE ship_id = s.id
    AND probe_code = p_probe_code
  FOR UPDATE;

  IF NOT FOUND OR v_inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_PROBE_INVENTORY' USING ERRCODE = '23514';
  END IF;

  SELECT COUNT(*)::integer
  INTO v_installed_mdas_count
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = s.id
    AND c.family = 'mdas';

  IF v_installed_mdas_count = 0 THEN
    RAISE EXCEPTION 'MDAS_NOT_INSTALLED' USING ERRCODE = '23514';
  END IF;

  SELECT COUNT(*)::integer
  INTO v_compatible_mdas_count
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = s.id
    AND c.family = 'mdas'
    AND COALESCE(c.properties->'supported_probe_types', '[]'::jsonb) ? g.probe_type;

  IF v_compatible_mdas_count = 0 THEN
    RAISE EXCEPTION 'MDAS_PROBE_TYPE_UNSUPPORTED' USING ERRCODE = '23514';
  END IF;

  SELECT COUNT(*)::integer
  INTO v_free_slot_count
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  CROSS JOIN LATERAL generate_series(
    1,
    LEAST(5, GREATEST(0, COALESCE(NULLIF(c.properties->>'probe_capacity', '')::integer, 0)))
  ) AS available_slots(slot_number)
  WHERE m.ship_id = s.id
    AND c.family = 'mdas'
    AND COALESCE(c.properties->'supported_probe_types', '[]'::jsonb) ? g.probe_type
    AND NOT EXISTS (
      SELECT 1
      FROM public.ship_mdas_probe_slots AS occupied
      WHERE occupied.module_id = m.id
        AND occupied.slot_number = available_slots.slot_number
    );

  IF v_free_slot_count < p_quantity THEN
    RAISE EXCEPTION 'MDAS_CAPACITY_EXCEEDED' USING ERRCODE = '23514';
  END IF;

  FOR v_slot IN
    SELECT m.id AS module_id, available_slots.slot_number
    FROM public.ship_modules AS m
    JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
    CROSS JOIN LATERAL generate_series(
      1,
      LEAST(5, GREATEST(0, COALESCE(NULLIF(c.properties->>'probe_capacity', '')::integer, 0)))
    ) AS available_slots(slot_number)
    WHERE m.ship_id = s.id
      AND c.family = 'mdas'
      AND COALESCE(c.properties->'supported_probe_types', '[]'::jsonb) ? g.probe_type
      AND NOT EXISTS (
        SELECT 1
        FROM public.ship_mdas_probe_slots AS occupied
        WHERE occupied.module_id = m.id
          AND occupied.slot_number = available_slots.slot_number
      )
    ORDER BY m.installed_at, m.id, available_slots.slot_number
    LIMIT p_quantity
  LOOP
    INSERT INTO public.ship_mdas_probe_slots (
      module_id, slot_number, probe_code
    )
    VALUES (
      v_slot.module_id, v_slot.slot_number, g.code
    );
    v_integrated := v_integrated + 1;
  END LOOP;

  IF v_integrated <> p_quantity THEN
    RAISE EXCEPTION 'MDAS_CAPACITY_CHANGED_RETRY' USING ERRCODE = '40001';
  END IF;

  IF v_inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_probe_inventory
    WHERE ship_id = s.id
      AND probe_code = g.code;
  ELSE
    UPDATE public.ship_probe_inventory
    SET quantity = quantity - p_quantity,
        updated_at = clock_timestamp()
    WHERE ship_id = s.id
      AND probe_code = g.code;
  END IF;

  RETURN jsonb_build_object(
    'probe_code', g.code,
    'probe_type', g.probe_type,
    'quantity_integrated', v_integrated,
    'quantity_remaining', v_inventory_quantity - v_integrated
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.integrate_probe_to_mdas(text, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.integrate_probe_to_mdas(text, integer)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.integrate_probe_to_mdas(
  p_probe_code text,
  p_quantity integer DEFAULT 1
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  RETURN private.integrate_probe_to_mdas(p_probe_code, p_quantity);
END;
$function$;

REVOKE ALL ON FUNCTION public.integrate_probe_to_mdas(text, integer)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.integrate_probe_to_mdas(text, integer)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.get_ship_loadout()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_occupied_volume numeric(8,2);
  v_used_cargo numeric(16,9);
  v_modules jsonb;
  v_packaged_modules jsonb;
  v_cargo_items jsonb;
  v_liquid_tanks jsonb;
  v_probe_inventory jsonb;
  v_mdas_modules jsonb;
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

  SELECT COALESCE(SUM(c.physical_volume_m3), 0)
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
        'fuel_capacity_unit', 'L',
        'food_capacity', c.food_capacity,
        'water_capacity', c.water_capacity,
        'liquid_capacity_l', c.liquid_capacity_l,
        'crew_capacity', c.crew_capacity,
        'accepted_fuel_types', c.accepted_fuel_types,
        'probe_capacity', GREATEST(0, COALESCE(NULLIF(c.properties->>'probe_capacity', '')::integer, 0)),
        'supported_probe_types', COALESCE(c.properties->'supported_probe_types', '[]'::jsonb),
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
      'id', inventory.id,
      'module_code', c.module_code,
      'family', c.family,
      'name', c.name,
      'tier', c.tier,
      'generation', c.generation,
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
      'probe_capacity', GREATEST(0, COALESCE(NULLIF(c.properties->>'probe_capacity', '')::integer, 0)),
      'supported_probe_types', COALESCE(c.properties->'supported_probe_types', '[]'::jsonb),
      'properties', c.properties
    ) ORDER BY c.family, inventory.packaged_at, inventory.id),
    '[]'::jsonb
  )
  INTO v_packaged_modules
  FROM public.ship_module_inventory AS inventory
  JOIN public.ship_module_catalog AS c ON c.module_code = inventory.module_code
  WHERE inventory.ship_id = v_ship.id;

  SELECT private.ship_used_cargo_volume(v_ship.id)
  INTO v_used_cargo;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'good_code', g.code,
        'name', g.name,
        'branch', g.branch,
        'functional_type', g.functional_type,
        'quantity_unit', g.quantity_unit,
        'physical_state', g.physical_state,
        'bulk_density_kg_m3', g.bulk_density_kg_m3,
        'fuel_type', g.fuel_type,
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
  INTO v_cargo_items
  FROM public.ship_inventory AS i
  JOIN public.goods AS g ON g.code = i.good_code
  WHERE i.ship_id = v_ship.id
    AND g.probe_type IS NULL;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'probe_code', g.code,
        'name', g.name,
        'probe_type', g.probe_type,
        'quantity', i.quantity,
        'cargo_volume_m3', g.cargo_volume_m3,
        'total_volume_m3', i.quantity * g.cargo_volume_m3
      )
      ORDER BY g.probe_type, g.name
    ),
    '[]'::jsonb
  )
  INTO v_probe_inventory
  FROM public.ship_probe_inventory AS i
  JOIN public.goods AS g ON g.code = i.probe_code
  WHERE i.ship_id = v_ship.id;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', m.id,
        'module_code', c.module_code,
        'name', c.name,
        'probe_capacity', LEAST(5, GREATEST(0, COALESCE(NULLIF(c.properties->>'probe_capacity', '')::integer, 0))),
        'supported_probe_types', COALESCE(c.properties->'supported_probe_types', '[]'::jsonb),
        'slots', COALESCE((
          SELECT jsonb_agg(
            jsonb_build_object(
              'slot_number', slots.slot_number,
              'probe_code', g.code,
              'probe_name', g.name,
              'probe_type', g.probe_type,
              'cargo_volume_m3', g.cargo_volume_m3
            )
            ORDER BY slots.slot_number
          )
          FROM public.ship_mdas_probe_slots AS slots
          JOIN public.goods AS g ON g.code = slots.probe_code
          WHERE slots.module_id = m.id
        ), '[]'::jsonb)
      )
      ORDER BY m.installed_at, m.id
    ),
    '[]'::jsonb
  )
  INTO v_mdas_modules
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = v_ship.id
    AND c.family = 'mdas';

  SELECT private.get_ship_liquid_tanks(v_ship.id)
  INTO v_liquid_tanks;

  RETURN jsonb_build_object(
    'physical', jsonb_build_object(
      'hull_volume_m3', v_ship.hull_volume_m3,
      'occupied_volume_m3', v_occupied_volume,
      'free_volume_m3', v_ship.hull_volume_m3 - v_occupied_volume
    ),
    'modules', v_modules,
    'liquid_tanks', v_liquid_tanks,
    'packaged_modules', v_packaged_modules,
    'probe_inventory', v_probe_inventory,
    'mdas_modules', v_mdas_modules,
    'cargo', jsonb_build_object(
      'capacity_m3', v_ship.cargo_capacity_m3,
      'used_m3', v_used_cargo,
      'free_m3', v_ship.cargo_capacity_m3 - v_used_cargo,
      'items', v_cargo_items
    ),
    'fuel', jsonb_build_object(
      'current', v_ship.fuel,
      'maximum', v_ship.max_fuel,
      'fuel_type', v_ship.fuel_type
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
$function$;

CREATE OR REPLACE FUNCTION private.remove_ship_module(p_module_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  s public.ships%ROWTYPE;
  installed public.ship_modules%ROWTYPE;
  c public.ship_module_catalog%ROWTYPE;
  family_count integer := 0;
  used_before numeric(16,9) := 0;
  used_after numeric(16,9) := 0;
  next_cargo numeric(16,9) := 0;
  next_fuel integer;
  next_food integer;
  next_water integer;
  occupied_after numeric(12,2) := 0;
  is_last_cargo_bay boolean := false;
  v_mdas_probe_volume numeric(16,9) := 0;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT *
  INTO s
  FROM public.ships
  WHERE player_id = uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT *
  INTO installed
  FROM public.ship_modules
  WHERE id = p_module_id
    AND ship_id = s.id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INSTALLED_MODULE_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO c
  FROM public.ship_module_catalog
  WHERE module_code = installed.module_code
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MODULE_NOT_AVAILABLE' USING ERRCODE = 'P0002';
  END IF;

  SELECT COUNT(*)::integer
  INTO family_count
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND catalog.family = c.family;

  IF c.family NOT IN ('cargo_bay', 'liquid_tank', 'mdas')
    AND family_count <= 1
  THEN
    RAISE EXCEPTION 'MODULE_FAMILY_REQUIRED'
      USING ERRCODE = '23514';
  END IF;

  IF c.family = 'liquid_tank' AND EXISTS (
    SELECT 1
    FROM private.ship_liquid_tank_contents AS contents
    WHERE contents.ship_module_id = installed.id
  ) THEN
    RAISE EXCEPTION 'MODULE_RESOURCE_CAPACITY_IN_USE' USING ERRCODE = '23514';
  END IF;

  IF c.family = 'mdas' THEN
    SELECT COALESCE(SUM(g.cargo_volume_m3), 0)
    INTO v_mdas_probe_volume
    FROM public.ship_mdas_probe_slots AS slots
    JOIN public.goods AS g ON g.code = slots.probe_code
    WHERE slots.module_id = installed.id;
  END IF;

  used_before := private.ship_used_cargo_volume(s.id);
  is_last_cargo_bay := c.family = 'cargo_bay' AND family_count = 1;

  IF is_last_cargo_bay THEN
    IF used_before > 0 THEN
      RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
    END IF;
    used_after := 0;
  ELSE
    used_after := used_before + c.packaged_volume_m3 + v_mdas_probe_volume;
  END IF;

  SELECT COALESCE(SUM(catalog.cargo_capacity_m3), 0)
  INTO next_cargo
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  IF used_after > next_cargo THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;

  SELECT
    GREATEST(1, COALESCE(SUM(catalog.fuel_capacity), 0))::integer,
    GREATEST(1, COALESCE(SUM(catalog.food_capacity), 0))::integer,
    GREATEST(1, COALESCE(SUM(catalog.water_capacity), 0))::integer
  INTO next_fuel, next_food, next_water
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  IF s.fuel > next_fuel OR s.food > next_food OR s.water > next_water THEN
    RAISE EXCEPTION 'MODULE_RESOURCE_CAPACITY_IN_USE' USING ERRCODE = '23514';
  END IF;

  SELECT COALESCE(SUM(catalog.physical_volume_m3), 0)
  INTO occupied_after
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  IF c.family = 'mdas' THEN
    INSERT INTO public.ship_probe_inventory (
      ship_id, probe_code, quantity, updated_at
    )
    SELECT
      s.id,
      slots.probe_code,
      COUNT(*)::integer,
      clock_timestamp()
    FROM public.ship_mdas_probe_slots AS slots
    WHERE slots.module_id = installed.id
    GROUP BY slots.probe_code
    ON CONFLICT (ship_id, probe_code)
    DO UPDATE SET
      quantity = public.ship_probe_inventory.quantity + EXCLUDED.quantity,
      updated_at = clock_timestamp();
  END IF;

  INSERT INTO public.ship_module_inventory (id, ship_id, module_code)
  VALUES (installed.id, s.id, installed.module_code);

  DELETE FROM public.ship_modules
  WHERE id = installed.id
    AND ship_id = s.id;

  SELECT *
  INTO s
  FROM public.ships
  WHERE id = s.id;

  RETURN jsonb_build_object(
    'module_id', installed.id,
    'module_code', c.module_code,
    'module_name', c.name,
    'packaged_volume_m3', CASE WHEN is_last_cargo_bay THEN 0 ELSE c.packaged_volume_m3 END,
    'used_cargo_m3', used_after,
    'cargo_capacity_m3', next_cargo,
    'free_cargo_m3', next_cargo - used_after,
    'occupied_module_volume_m3', occupied_after,
    'hull_volume_m3', s.hull_volume_m3,
    'free_module_volume_m3', s.hull_volume_m3 - occupied_after,
    'recovery_cargo_bay', is_last_cargo_bay,
    'probes_returned_to_storage', CASE WHEN c.family = 'mdas' THEN v_mdas_probe_volume ELSE 0 END
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.remove_ship_module(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.remove_ship_module(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
