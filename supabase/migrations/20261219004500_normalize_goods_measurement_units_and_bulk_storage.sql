
-- Normalize commercial quantities and physical cargo volume per catalog unit.
-- Legacy water/Petreoro inventory was stored in 10 L commercial packages; migrate it to litres.

ALTER TABLE public.goods
  ADD COLUMN physical_state text,
  ADD COLUMN quantity_unit text,
  ADD COLUMN bulk_density_kg_m3 numeric(14,4);

ALTER TABLE public.goods
  ALTER COLUMN cargo_volume_m3 TYPE numeric(14,9)
  USING cargo_volume_m3::numeric(14,9);

ALTER TABLE public.ship_inventory
  ALTER COLUMN quantity TYPE numeric(14,6)
  USING quantity::numeric(14,6);

ALTER TABLE public.market_transactions
  ALTER COLUMN cargo_volume_m3 TYPE numeric(14,9)
  USING cargo_volume_m3::numeric(14,9);

ALTER TABLE public.workshop_transactions
  ALTER COLUMN cargo_volume_m3 TYPE numeric(14,9)
  USING cargo_volume_m3::numeric(14,9);

-- Convert previous 10 L packages into direct litre quantities.
UPDATE public.ship_inventory
SET quantity = quantity * 10,
    updated_at = clock_timestamp()
WHERE good_code IN ('petreoro', 'water');

UPDATE public.market_transactions
SET quantity = quantity * 10,
    unit_price_credits = round(unit_price_credits / 10.0)::bigint,
    cargo_volume_m3 = quantity * 0.01
WHERE good_code = 'water';

UPDATE public.workshop_transactions
SET quantity = quantity * 10,
    unit_price_credits = round(unit_price_credits / 10.0)::bigint,
    cargo_volume_m3 = quantity * 0.01
WHERE good_code = 'petreoro';

UPDATE public.planetary_demand_missions
SET quantity = quantity * 10,
    delivered_quantity = delivered_quantity * 10
WHERE good_code IN ('petreoro', 'water');

-- Physical properties and commercial units.
-- Copper ore: 2,000 kg/m3 representative bulk density for stockpiled copper ore.
-- Freeze-dried protein: 450 kg/m3 proxy for a free-flowing food protein powder.
-- Pizza: 16 x 16 x 2 in boxed footprint, representative packaging for a 14 in Domino's large pizza.
UPDATE public.goods
SET physical_state = 'liquid',
    quantity_unit = 'L',
    bulk_density_kg_m3 = NULL,
    cargo_volume_m3 = 0.001,
    reference_price_credits = 720,
    fuel_units_per_item = 1
WHERE code = 'petreoro';

UPDATE public.goods
SET physical_state = 'liquid',
    quantity_unit = 'L',
    bulk_density_kg_m3 = NULL,
    cargo_volume_m3 = 0.001,
    reference_price_credits = 50,
    water_units_per_item = 1
WHERE code = 'water';

UPDATE public.goods
SET physical_state = 'solid',
    quantity_unit = 'kg',
    bulk_density_kg_m3 = 2000,
    cargo_volume_m3 = 0.0005
WHERE code = 'copper_ore';

UPDATE public.goods
SET physical_state = 'solid',
    quantity_unit = 'kg',
    bulk_density_kg_m3 = 450,
    cargo_volume_m3 = round((1.0 / 450.0)::numeric, 9)
WHERE code = 'freeze_dried_protein';

UPDATE public.goods
SET physical_state = 'solid',
    quantity_unit = 'unit',
    bulk_density_kg_m3 = NULL,
    cargo_volume_m3 = 0.008390177,
    food_units_per_item = 10
WHERE code = 'synthetic_pizza';

UPDATE public.goods
SET physical_state = 'discrete',
    quantity_unit = 'unit',
    bulk_density_kg_m3 = NULL,
    cargo_volume_m3 = 5.0
WHERE code = 'analysis_probe';

-- Ammunition deliberately retains its previous package model pending the artillery design.
UPDATE public.goods
SET physical_state = 'packaged',
    quantity_unit = 'package',
    bulk_density_kg_m3 = NULL,
    cargo_volume_m3 = 0.5
WHERE code = 'cobrelite_ammunition';

ALTER TABLE public.goods
  ALTER COLUMN physical_state SET NOT NULL,
  ALTER COLUMN quantity_unit SET NOT NULL,
  ADD CONSTRAINT goods_physical_state_valid
    CHECK (physical_state IN ('solid', 'liquid', 'discrete', 'packaged')),
  ADD CONSTRAINT goods_quantity_unit_valid
    CHECK (quantity_unit IN ('kg', 'L', 'unit', 'package')),
  ADD CONSTRAINT goods_bulk_density_matches_unit
    CHECK (
      (quantity_unit = 'kg' AND physical_state = 'solid' AND bulk_density_kg_m3 > 0)
      OR
      (quantity_unit <> 'kg' AND bulk_density_kg_m3 IS NULL)
    );

COMMENT ON COLUMN public.goods.quantity_unit IS
  'Native commercial and inventory unit: kg, L, unit, or package. Store trades use whole units; liquid inventory may retain fractional litres.';
COMMENT ON COLUMN public.goods.physical_state IS
  'Physical classification used to select storage behavior: solid, liquid, discrete, or packaged.';
COMMENT ON COLUMN public.goods.bulk_density_kg_m3 IS
  'Representative bulk density for goods measured in kg. Includes inter-particle voids where appropriate.';
COMMENT ON COLUMN public.goods.cargo_volume_m3 IS
  'Physical cargo volume in m3 occupied by one quantity_unit. For kg goods this is 1 / bulk_density_kg_m3; for L goods it is 0.001 m3/L; for discrete goods it is the item/packaged footprint.';

COMMENT ON COLUMN public.ship_inventory.quantity IS
  'Current quantity in the good catalog native unit. Fractional quantities are allowed for liquids; kg, units, and packages remain whole.';
COMMENT ON COLUMN public.market_transactions.cargo_volume_m3 IS
  'Historical physical cargo volume in cubic metres at the time of the transaction.';
COMMENT ON COLUMN public.workshop_transactions.cargo_volume_m3 IS
  'Historical physical cargo volume in cubic metres at the time of the transaction.';

-- Only liquid stocks may have fractional inventory. Store purchases and sales remain integer units.
CREATE OR REPLACE FUNCTION private.enforce_ship_inventory_quantity_unit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_quantity_unit text;
BEGIN
  SELECT g.quantity_unit
  INTO v_quantity_unit
  FROM public.goods AS g
  WHERE g.code = NEW.good_code;

  IF v_quantity_unit IS NULL THEN
    RAISE EXCEPTION 'GOOD_MEASUREMENT_UNIT_NOT_CONFIGURED' USING ERRCODE = '23514';
  END IF;

  IF v_quantity_unit <> 'L' AND NEW.quantity <> trunc(NEW.quantity) THEN
    RAISE EXCEPTION 'WHOLE_QUANTITY_REQUIRED' USING ERRCODE = '22023';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.enforce_ship_inventory_quantity_unit() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS ship_inventory_quantity_unit_guard ON public.ship_inventory;
CREATE TRIGGER ship_inventory_quantity_unit_guard
BEFORE INSERT OR UPDATE OF quantity, good_code
ON public.ship_inventory
FOR EACH ROW
EXECUTE FUNCTION private.enforce_ship_inventory_quantity_unit();

-- Preserve sub-centimetre cargo precision through all market/workshop calculations.
DO $cargo_precision$
DECLARE
  v_signature text;
  v_definition text;
  v_signatures text[] := ARRAY[
    'private.buy_market_good(text,integer)',
    'private.sell_market_good(text,integer)',
    'private.buy_workshop_good(text,integer)',
    'private.sell_workshop_good(text,integer)',
    'private.get_planet_market()',
    'private.get_planet_workshop()',
    'public.get_ship_loadout()'
  ];
BEGIN
  FOREACH v_signature IN ARRAY v_signatures LOOP
    v_definition := pg_get_functiondef(v_signature::regprocedure);
    v_definition := replace(v_definition, 'numeric(12,2)', 'numeric(16,9)');
    EXECUTE v_definition;
  END LOOP;
END;
$cargo_precision$;

-- Expose measurement metadata through the existing JSON RPC payloads.
DO $goods_payloads$
DECLARE
  v_definition text;
BEGIN
  v_definition := pg_get_functiondef('private.get_planet_market()'::regprocedure);
  v_definition := replace(
    v_definition,
    $$'category', g.category,$$,
    $$'category', g.category,
        'quantity_unit', g.quantity_unit,
        'physical_state', g.physical_state,
        'bulk_density_kg_m3', g.bulk_density_kg_m3,$$
  );
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.get_planet_workshop()'::regprocedure);
  v_definition := replace(
    v_definition,
    $$'functional_type', g.functional_type,$$,
    $$'functional_type', g.functional_type,
        'quantity_unit', g.quantity_unit,
        'physical_state', g.physical_state,
        'bulk_density_kg_m3', g.bulk_density_kg_m3,$$
  );
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('public.get_ship_loadout()'::regprocedure);
  v_definition := replace(
    v_definition,
    $$'functional_type', g.functional_type,$$,
    $$'functional_type', g.functional_type,
           'quantity_unit', g.quantity_unit,
           'physical_state', g.physical_state,
           'bulk_density_kg_m3', g.bulk_density_kg_m3,$$
  );
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.get_planetary_demand_board()'::regprocedure);
  v_definition := replace(
    v_definition,
    $$'good_name', g.name,$$,
    $$'good_name', g.name,
        'quantity_unit', g.quantity_unit,$$
  );
  EXECUTE v_definition;
END;
$goods_payloads$;

-- Convert the sale/refill RPCs for liquids from integer packages to numeric litres.
DROP FUNCTION public.unpack_ship_fuel(text,integer);
DROP FUNCTION private.unpack_ship_fuel(text,integer);

CREATE FUNCTION private.unpack_ship_fuel(p_good_code text, p_quantity numeric)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_inventory_quantity numeric(14,6);
  v_fuel_added numeric(14,8);
  v_new_fuel numeric(14,8);
  v_compatible boolean;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 1000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);

  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error', v_preparation.error_code);
  END IF;

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id = v_preparation.ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_preparation.travel_type = 'docked'
     AND NOT private.market_ship_is_docked(v_ship.id) THEN
    RETURN jsonb_build_object('error', 'SHIP_NOT_DOCKED_AT_PLANET');
  END IF;

  SELECT g.* INTO v_good
  FROM public.goods AS g
  WHERE g.code = p_good_code
    AND g.functional_type = 'fuel';

  IF NOT FOUND OR v_good.fuel_type IS NULL OR v_good.fuel_units_per_item IS NULL THEN
    RAISE EXCEPTION 'GOOD_IS_NOT_A_FUEL' USING ERRCODE = '22023';
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.ship_modules AS m
    JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
    WHERE m.ship_id = v_ship.id
      AND c.family = 'engine'
      AND v_good.fuel_type = ANY(COALESCE(c.accepted_fuel_types, ARRAY[]::text[]))
  ) INTO v_compatible;

  IF NOT v_compatible THEN
    RAISE EXCEPTION 'FUEL_NOT_COMPATIBLE_WITH_ENGINE' USING ERRCODE = '55000';
  END IF;

  IF v_ship.fuel > 0 AND v_ship.fuel_type IS NULL THEN
    RAISE EXCEPTION 'SHIP_FUEL_TYPE_UNKNOWN' USING ERRCODE = '23514';
  END IF;

  IF v_ship.fuel > 0 AND v_ship.fuel_type <> v_good.fuel_type THEN
    RAISE EXCEPTION 'FUEL_TYPE_MISMATCH' USING ERRCODE = '23514';
  END IF;

  SELECT i.quantity INTO v_inventory_quantity
  FROM public.ship_inventory AS i
  WHERE i.ship_id = v_ship.id
    AND i.good_code = v_good.code
  FOR UPDATE;

  IF NOT FOUND OR v_inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;

  v_fuel_added := p_quantity * v_good.fuel_units_per_item;
  v_new_fuel := v_ship.fuel + v_fuel_added;

  IF v_new_fuel > v_ship.max_fuel THEN
    RAISE EXCEPTION 'INSUFFICIENT_ENGINE_FUEL_CAPACITY' USING ERRCODE = '23514';
  END IF;

  IF v_inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory
    WHERE ship_id = v_ship.id AND good_code = v_good.code;
  ELSE
    UPDATE public.ship_inventory
    SET quantity = quantity - p_quantity, updated_at = clock_timestamp()
    WHERE ship_id = v_ship.id AND good_code = v_good.code;
  END IF;

  UPDATE public.ships
  SET fuel = v_new_fuel,
      fuel_type = v_good.fuel_type
  WHERE id = v_ship.id;

  IF v_preparation.travel_type = 'planetary' THEN
    UPDATE public.ship_planetary_travels
    SET fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at)
    WHERE id = v_preparation.trip_id AND completed_at IS NULL;
  ELSIF v_preparation.travel_type = 'interplanetary' THEN
    UPDATE public.ship_interplanetary_travels
    SET fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at)
    WHERE id = v_preparation.trip_id AND completed_at IS NULL;
  END IF;

  IF v_preparation.trip_id IS NOT NULL THEN
    PERFORM private.reschedule_ship_travel_tick(
      v_preparation.trip_id,
      v_preparation.travel_type
    );
  END IF;

  RETURN jsonb_build_object(
    'good_code', v_good.code,
    'quantity_consumed', p_quantity,
    'fuel_added', v_fuel_added,
    'fuel', v_new_fuel,
    'max_fuel', v_ship.max_fuel,
    'inventory_quantity', v_inventory_quantity - p_quantity
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.unpack_ship_fuel(text,numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.unpack_ship_fuel(text,numeric) TO authenticated;

CREATE FUNCTION public.unpack_ship_fuel(p_good_code text, p_quantity numeric)
RETURNS jsonb
LANGUAGE sql
SET search_path = ''
AS $function$
  SELECT private.unpack_ship_fuel(p_good_code, p_quantity);
$function$;

REVOKE ALL ON FUNCTION public.unpack_ship_fuel(text,numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.unpack_ship_fuel(text,numeric) TO authenticated;

DROP FUNCTION public.unpack_ship_water(text,integer);
DROP FUNCTION private.unpack_ship_water(text,integer);

CREATE FUNCTION private.unpack_ship_water(p_good_code text, p_quantity numeric)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_inventory_quantity numeric(14,6);
  v_water_added numeric(14,8);
  v_new_water numeric(14,8);
  v_has_water_tank boolean;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 1000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);

  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error', v_preparation.error_code);
  END IF;

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id = v_preparation.ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_preparation.travel_type = 'docked'
     AND NOT private.market_ship_is_docked(v_ship.id) THEN
    RETURN jsonb_build_object('error', 'SHIP_NOT_DOCKED_AT_PLANET');
  END IF;

  SELECT g.* INTO v_good
  FROM public.goods AS g
  WHERE g.code = p_good_code
    AND g.functional_type = 'water'
    AND g.water_units_per_item IS NOT NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_IS_NOT_WATER' USING ERRCODE = '22023';
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.ship_modules AS m
    JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
    WHERE m.ship_id = v_ship.id AND c.family = 'water_tank'
  ) INTO v_has_water_tank;

  IF NOT v_has_water_tank THEN
    RAISE EXCEPTION 'WATER_TANK_NOT_INSTALLED' USING ERRCODE = '55000';
  END IF;

  SELECT i.quantity INTO v_inventory_quantity
  FROM public.ship_inventory AS i
  WHERE i.ship_id = v_ship.id
    AND i.good_code = v_good.code
  FOR UPDATE;

  IF NOT FOUND OR v_inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;

  v_water_added := p_quantity * v_good.water_units_per_item;
  v_new_water := v_ship.water + v_water_added;

  IF v_new_water > v_ship.max_water THEN
    RAISE EXCEPTION 'INSUFFICIENT_WATER_TANK_CAPACITY' USING ERRCODE = '23514';
  END IF;

  IF v_inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory
    WHERE ship_id = v_ship.id AND good_code = v_good.code;
  ELSE
    UPDATE public.ship_inventory
    SET quantity = quantity - p_quantity, updated_at = clock_timestamp()
    WHERE ship_id = v_ship.id AND good_code = v_good.code;
  END IF;

  UPDATE public.ships SET water = v_new_water WHERE id = v_ship.id;
  IF v_preparation.trip_id IS NOT NULL THEN
    PERFORM private.schedule_local_consumables_event(
      v_preparation.trip_id,
      v_preparation.travel_type
    );
  END IF;

  RETURN jsonb_build_object(
    'good_code', v_good.code,
    'quantity_consumed', p_quantity,
    'water_added', v_water_added,
    'water', v_new_water,
    'max_water', v_ship.max_water,
    'inventory_quantity', v_inventory_quantity - p_quantity
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.unpack_ship_water(text,numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.unpack_ship_water(text,numeric) TO authenticated;

CREATE FUNCTION public.unpack_ship_water(p_good_code text, p_quantity numeric)
RETURNS jsonb
LANGUAGE sql
SET search_path = ''
AS $function$
  SELECT private.unpack_ship_water(p_good_code, p_quantity);
$function$;

REVOKE ALL ON FUNCTION public.unpack_ship_water(text,numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.unpack_ship_water(text,numeric) TO authenticated;

-- Inventory can contain fractional litres, so integer-only consumers must floor the available liquid.
DO $inventory_consumers$
DECLARE
  v_definition text;
BEGIN
  v_definition := pg_get_functiondef('private.sell_market_good(text,integer)'::regprocedure);
  v_definition := replace(v_definition, 'inventory_quantity integer;', 'inventory_quantity numeric(14,6);');
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.sell_workshop_good(text,integer)'::regprocedure);
  v_definition := replace(v_definition, 'inventory_quantity integer;', 'inventory_quantity numeric(14,6);');
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.deliver_planetary_demand_missions_after_ship_dock()'::regprocedure);
  v_definition := replace(
    v_definition,
    'SELECT i.quantity INTO v_inventory_quantity',
    'SELECT floor(i.quantity)::integer INTO v_inventory_quantity'
  );
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.start_crew_research_node(uuid,smallint,smallint)'::regprocedure);
  v_definition := replace(
    v_definition,
    'SELECT i.quantity INTO v_available',
    'SELECT floor(i.quantity)::integer INTO v_available'
  );
  EXECUTE v_definition;
END;
$inventory_consumers$;

-- The mission description now names the good's native measurement unit.
DO $mission_units$
DECLARE
  v_definition text;
BEGIN
  v_definition := pg_get_functiondef('private.create_planetary_demand_mission(smallint,smallint,smallint)'::regprocedure);
  v_definition := replace(v_definition, 'v_description text;', 'v_description text;' || E'\n  v_quantity_label text;');
  v_definition := replace(
    v_definition,
    'v_name_template := floor(random() * 6)::integer;',
    $insert$ v_quantity_label := CASE v_good.quantity_unit
    WHEN 'kg' THEN 'kg'
    WHEN 'L' THEN 'L'
    WHEN 'unit' THEN CASE WHEN v_quantity = 1 THEN 'unidad' ELSE 'unidades' END
    WHEN 'package' THEN CASE WHEN v_quantity = 1 THEN 'paquete' ELSE 'paquetes' END
    ELSE 'unidades'
  END;

  v_name_template := floor(random() * 6)::integer;$insert$
  );
  v_definition := replace(
    v_definition,
    $$v_quantity || ' unidades de ' || v_good.name$$,
    $$v_quantity || ' ' || v_quantity_label || ' de ' || v_good.name$$
  );
  EXECUTE v_definition;
END;
$mission_units$;

COMMENT ON COLUMN public.ship_module_catalog.fuel_capacity IS
  'Maximum usable fuel reserve in litres (L).';
COMMENT ON COLUMN public.ship_module_catalog.water_capacity IS
  'Maximum usable water reserve in litres (L).';
COMMENT ON COLUMN public.ships.fuel IS
  'Current usable fuel reserve in litres (L).';
COMMENT ON COLUMN public.ships.max_fuel IS
  'Maximum usable fuel reserve in litres (L), provided by installed engine modules.';
COMMENT ON COLUMN public.ships.water IS
  'Current usable water reserve in litres (L).';
COMMENT ON COLUMN public.ships.max_water IS
  'Maximum usable water reserve in litres (L), provided by installed water-tank modules.';
