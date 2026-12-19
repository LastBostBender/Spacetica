
ALTER TABLE public.goods ADD CONSTRAINT goods_litre_unit_requires_liquid_state
CHECK ((quantity_unit = 'L') = (physical_state = 'liquid'));

COMMENT ON COLUMN public.goods.fuel_units_per_unit IS
  'Internal fuel units (UF) supplied by one native unit of this exact fuel good. Higher UF/L means fewer litres for the same route energy demand. A 3% reduction in litres is represented by 1/0.97 = 1.03092784 UF/L relative to a 1 UF/L baseline.';

CREATE INDEX IF NOT EXISTS ship_liquid_tank_contents_good_code_idx
  ON private.ship_liquid_tank_contents(good_code);

CREATE OR REPLACE FUNCTION private.ship_good_purchase_capacity(p_ship_id uuid, p_good_code text)
RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE; v_good public.goods%ROWTYPE;
  v_capacity numeric := 0; v_tank_capacity numeric := 0;
  v_engine_compatible boolean := false; v_has_water_tank boolean := false;
BEGIN
  SELECT * INTO v_ship FROM public.ships WHERE id = p_ship_id;
  IF NOT FOUND THEN RETURN 0; END IF;
  SELECT * INTO v_good FROM public.goods WHERE code = p_good_code;
  IF NOT FOUND THEN RETURN 0; END IF;

  IF v_good.physical_state <> 'liquid' OR v_good.quantity_unit <> 'L' THEN
    IF v_good.cargo_volume_m3 IS NULL OR v_good.cargo_volume_m3 <= 0 THEN RETURN 0; END IF;
    RETURN GREATEST(0, FLOOR(
      (v_ship.cargo_capacity_m3 - private.ship_used_cargo_volume(v_ship.id)) / v_good.cargo_volume_m3
    ));
  END IF;

  IF v_good.functional_type = 'fuel'
     AND v_good.fuel_type IS NOT NULL
     AND v_good.fuel_units_per_unit IS NOT NULL
     AND v_good.fuel_units_per_unit > 0
     AND (v_ship.fuel <= 0 OR v_ship.fuel_type = v_good.fuel_type) THEN
    SELECT EXISTS (
      SELECT 1 FROM public.ship_modules m
      JOIN public.ship_module_catalog c ON c.module_code = m.module_code
      WHERE m.ship_id = v_ship.id AND c.family = 'engine'
        AND v_good.fuel_type = ANY(COALESCE(c.accepted_fuel_types, ARRAY[]::text[]))
    ) INTO v_engine_compatible;
    IF v_engine_compatible THEN
      v_capacity := v_capacity + GREATEST(0, v_ship.max_fuel - v_ship.fuel) / v_good.fuel_units_per_unit;
    END IF;
  ELSIF v_good.functional_type = 'water'
        AND v_good.water_units_per_item IS NOT NULL
        AND v_good.water_units_per_item > 0 THEN
    SELECT EXISTS (
      SELECT 1 FROM public.ship_modules m
      JOIN public.ship_module_catalog c ON c.module_code = m.module_code
      WHERE m.ship_id = v_ship.id AND c.family = 'water_tank'
    ) INTO v_has_water_tank;
    IF v_has_water_tank THEN
      v_capacity := v_capacity + GREATEST(0, v_ship.max_water - v_ship.water) / v_good.water_units_per_item;
    END IF;
  END IF;

  SELECT COALESCE(SUM(c.liquid_capacity_l - COALESCE(contents.quantity_l, 0)), 0)
  INTO v_tank_capacity
  FROM public.ship_modules m
  JOIN public.ship_module_catalog c ON c.module_code = m.module_code
  LEFT JOIN private.ship_liquid_tank_contents contents ON contents.ship_module_id = m.id
  WHERE m.ship_id = v_ship.id AND c.family = 'liquid_tank'
    AND (contents.good_code IS NULL OR contents.good_code = v_good.code);
  RETURN GREATEST(0, v_capacity + v_tank_capacity);
END;
$function$;
REVOKE ALL ON FUNCTION private.ship_good_purchase_capacity(uuid, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.route_purchased_liquid(p_ship_id uuid, p_good_code text, p_quantity numeric)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE; v_good public.goods%ROWTYPE; v_tank record;
  v_engine_compatible boolean := false; v_has_water_tank boolean := false;
  v_remaining numeric(18,6); v_engine_litres numeric(18,6) := 0;
  v_water_litres numeric(18,6) := 0; v_tank_litres numeric(18,6) := 0;
  v_added_uf numeric(18,8) := 0; v_added_water numeric(18,8) := 0;
  v_free_tank numeric(18,6); v_to_store numeric(18,6);
BEGIN
  IF p_quantity IS NULL OR p_quantity <= 0 THEN RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023'; END IF;
  SELECT * INTO v_ship FROM public.ships WHERE id = p_ship_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO v_good FROM public.goods WHERE code = p_good_code;
  IF NOT FOUND OR v_good.physical_state <> 'liquid' OR v_good.quantity_unit <> 'L' THEN
    RAISE EXCEPTION 'GOOD_IS_NOT_A_LIQUID' USING ERRCODE = '22023';
  END IF;
  IF p_quantity > private.ship_good_purchase_capacity(v_ship.id, v_good.code) + 0.000001 THEN
    RAISE EXCEPTION 'INSUFFICIENT_LIQUID_STORAGE_CAPACITY' USING ERRCODE = '23514';
  END IF;
  v_remaining := p_quantity;

  IF v_good.functional_type = 'fuel' THEN
    IF v_good.fuel_type IS NULL OR v_good.fuel_units_per_unit IS NULL OR v_good.fuel_units_per_unit <= 0 THEN
      RAISE EXCEPTION 'GOOD_IS_NOT_A_CONFIGURED_FUEL' USING ERRCODE = '22023';
    END IF;
    SELECT EXISTS (
      SELECT 1 FROM public.ship_modules m
      JOIN public.ship_module_catalog c ON c.module_code = m.module_code
      WHERE m.ship_id = v_ship.id AND c.family = 'engine'
        AND v_good.fuel_type = ANY(COALESCE(c.accepted_fuel_types, ARRAY[]::text[]))
    ) INTO v_engine_compatible;
    IF v_engine_compatible AND (v_ship.fuel <= 0 OR v_ship.fuel_type = v_good.fuel_type) THEN
      v_engine_litres := TRUNC(LEAST(v_remaining,
        GREATEST(0, v_ship.max_fuel - v_ship.fuel) / v_good.fuel_units_per_unit), 6);
      IF v_engine_litres > 0 THEN
        v_added_uf := v_engine_litres * v_good.fuel_units_per_unit;
        UPDATE public.ships
        SET fuel = LEAST(max_fuel, fuel + v_added_uf),
            fuel_type = v_good.fuel_type,
            fuel_quantity_unit = v_good.quantity_unit,
            fuel_units_per_unit = v_good.fuel_units_per_unit
        WHERE id = v_ship.id;
        v_remaining := GREATEST(0, v_remaining - v_engine_litres);
      END IF;
    END IF;
  ELSIF v_good.functional_type = 'water'
        AND v_good.water_units_per_item IS NOT NULL
        AND v_good.water_units_per_item > 0 THEN
    SELECT EXISTS (
      SELECT 1 FROM public.ship_modules m
      JOIN public.ship_module_catalog c ON c.module_code = m.module_code
      WHERE m.ship_id = v_ship.id AND c.family = 'water_tank'
    ) INTO v_has_water_tank;
    IF v_has_water_tank THEN
      v_water_litres := TRUNC(LEAST(v_remaining,
        GREATEST(0, v_ship.max_water - v_ship.water) / v_good.water_units_per_item), 6);
      IF v_water_litres > 0 THEN
        v_added_water := v_water_litres * v_good.water_units_per_item;
        UPDATE public.ships SET water = LEAST(max_water, water + v_added_water) WHERE id = v_ship.id;
        v_remaining := GREATEST(0, v_remaining - v_water_litres);
      END IF;
    END IF;
  END IF;

  IF v_remaining > 0.0000005 THEN
    FOR v_tank IN
      SELECT m.id AS module_id, c.liquid_capacity_l AS capacity_l,
             contents.good_code AS existing_good_code, COALESCE(contents.quantity_l, 0) AS quantity_l
      FROM public.ship_modules m
      JOIN public.ship_module_catalog c ON c.module_code = m.module_code
      LEFT JOIN private.ship_liquid_tank_contents contents ON contents.ship_module_id = m.id
      WHERE m.ship_id = v_ship.id AND c.family = 'liquid_tank'
        AND (contents.good_code IS NULL OR contents.good_code = v_good.code)
      ORDER BY m.installed_at, m.id FOR UPDATE OF m
    LOOP
      EXIT WHEN v_remaining <= 0.0000005;
      v_free_tank := GREATEST(0, v_tank.capacity_l - v_tank.quantity_l);
      v_to_store := TRUNC(LEAST(v_remaining, v_free_tank), 6);
      IF v_to_store > 0 THEN
        IF v_tank.existing_good_code IS NULL THEN
          INSERT INTO private.ship_liquid_tank_contents(ship_module_id, good_code, quantity_l)
          VALUES (v_tank.module_id, v_good.code, v_to_store);
        ELSE
          UPDATE private.ship_liquid_tank_contents
          SET quantity_l = quantity_l + v_to_store, updated_at = clock_timestamp()
          WHERE ship_module_id = v_tank.module_id;
        END IF;
        v_tank_litres := v_tank_litres + v_to_store;
        v_remaining := GREATEST(0, v_remaining - v_to_store);
      END IF;
    END LOOP;
  END IF;
  IF v_remaining > 0.0000005 THEN
    RAISE EXCEPTION 'INSUFFICIENT_LIQUID_STORAGE_CAPACITY' USING ERRCODE = '23514';
  END IF;
  RETURN jsonb_build_object(
    'good_code', v_good.code, 'quantity_routed_l', p_quantity,
    'engine_l', v_engine_litres, 'engine_added_uf', v_added_uf,
    'water_reservoir_l', v_water_litres, 'water_added', v_added_water,
    'reserve_tanks_l', v_tank_litres
  );
END;
$function$;
REVOKE ALL ON FUNCTION private.route_purchased_liquid(uuid, text, numeric) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.ship_sellable_good_quantity(p_ship_id uuid, p_good_code text)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT COALESCE((
    SELECT i.quantity FROM public.ship_inventory i
    WHERE i.ship_id = p_ship_id AND i.good_code = p_good_code
  ), 0)
  + CASE WHEN EXISTS (
    SELECT 1 FROM public.goods g
    WHERE g.code = p_good_code AND g.physical_state = 'liquid' AND g.quantity_unit = 'L'
  ) THEN COALESCE((
    SELECT SUM(contents.quantity_l)
    FROM private.ship_liquid_tank_contents contents
    JOIN public.ship_modules m ON m.id = contents.ship_module_id
    JOIN public.ship_module_catalog c ON c.module_code = m.module_code
    WHERE m.ship_id = p_ship_id AND c.family = 'liquid_tank' AND contents.good_code = p_good_code
  ), 0) ELSE 0 END;
$function$;
REVOKE ALL ON FUNCTION private.ship_sellable_good_quantity(uuid, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.remove_ship_liquid_stock(p_ship_id uuid, p_good_code text, p_quantity numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_tank record; v_remaining numeric(18,6) := p_quantity;
  v_take numeric(18,6); v_inventory numeric(14,6);
BEGIN
  IF p_quantity IS NULL OR p_quantity <= 0 THEN RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023'; END IF;
  FOR v_tank IN
    SELECT contents.ship_module_id, contents.quantity_l
    FROM private.ship_liquid_tank_contents contents
    JOIN public.ship_modules m ON m.id = contents.ship_module_id
    JOIN public.ship_module_catalog c ON c.module_code = m.module_code
    WHERE m.ship_id = p_ship_id AND c.family = 'liquid_tank' AND contents.good_code = p_good_code
    ORDER BY m.installed_at, m.id FOR UPDATE OF contents
  LOOP
    EXIT WHEN v_remaining <= 0.0000005;
    v_take := LEAST(v_remaining, v_tank.quantity_l);
    IF v_tank.quantity_l - v_take <= 0.0000005 THEN
      DELETE FROM private.ship_liquid_tank_contents WHERE ship_module_id = v_tank.ship_module_id;
    ELSE
      UPDATE private.ship_liquid_tank_contents
      SET quantity_l = quantity_l - v_take, updated_at = clock_timestamp()
      WHERE ship_module_id = v_tank.ship_module_id;
    END IF;
    v_remaining := GREATEST(0, v_remaining - v_take);
  END LOOP;
  IF v_remaining > 0.0000005 THEN
    SELECT i.quantity INTO v_inventory FROM public.ship_inventory i
    WHERE i.ship_id = p_ship_id AND i.good_code = p_good_code FOR UPDATE;
    IF NOT FOUND OR v_inventory < v_remaining THEN
      RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
    END IF;
    IF v_inventory - v_remaining <= 0.0000005 THEN
      DELETE FROM public.ship_inventory WHERE ship_id = p_ship_id AND good_code = p_good_code;
    ELSE
      UPDATE public.ship_inventory
      SET quantity = quantity - v_remaining, updated_at = clock_timestamp()
      WHERE ship_id = p_ship_id AND good_code = p_good_code;
    END IF;
  END IF;
END;
$function$;
REVOKE ALL ON FUNCTION private.remove_ship_liquid_stock(uuid, text, numeric) FROM PUBLIC, anon, authenticated;

DO $cargo_accounting$
DECLARE v_definition text; v_updated text;
BEGIN
  v_definition := pg_get_functiondef('private.ship_used_cargo_volume(uuid)'::regprocedure);
  v_updated := replace(v_definition,
    $old$WHERE i.ship_id = p_ship_id
    ), 0)$old$,
    $new$WHERE i.ship_id = p_ship_id
        AND NOT (g.physical_state = 'liquid' AND g.quantity_unit = 'L')
    ), 0)$new$);
  IF v_updated = v_definition THEN RAISE EXCEPTION 'SHIP_CARGO_LIQUID_FILTER_PATCH_NOT_FOUND'; END IF;
  EXECUTE v_updated;
END;
$cargo_accounting$;

DO $purchase_rpcs$
DECLARE v_signature text; v_definition text; v_updated text;
  v_signatures text[] := ARRAY['private.buy_market_good(text,integer)','private.buy_workshop_good(text,integer)'];
BEGIN
  FOREACH v_signature IN ARRAY v_signatures LOOP
    v_definition := pg_get_functiondef(v_signature::regprocedure);
    v_updated := replace(v_definition, 'new_used_cargo numeric(16,9);',
      'new_used_cargo numeric(16,9);' || E'\n  v_is_liquid boolean;');
    v_updated := replace(v_updated,
      $old$added_cargo := g.cargo_volume_m3 * p_quantity;$old$,
      $new$v_is_liquid := g.physical_state = 'liquid' AND g.quantity_unit = 'L';
  added_cargo := CASE WHEN v_is_liquid THEN 0 ELSE g.cargo_volume_m3 * p_quantity END;$new$);
    v_updated := replace(v_updated,
      $old$SELECT private.ship_used_cargo_volume(s.id) INTO used_cargo;
  IF used_cargo + added_cargo > s.cargo_capacity_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;$old$,
      $new$SELECT private.ship_used_cargo_volume(s.id) INTO used_cargo;
  IF v_is_liquid THEN
    PERFORM private.route_purchased_liquid(s.id, g.code, p_quantity);
  ELSIF used_cargo + added_cargo > s.cargo_capacity_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;$new$);
    v_updated := replace(v_updated,
      $old$SELECT private.ship_used_cargo_volume(s.id) INTO used_cargo;

  IF used_cargo + added_cargo > s.cargo_capacity_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;$old$,
      $new$SELECT private.ship_used_cargo_volume(s.id) INTO used_cargo;
  IF v_is_liquid THEN
    PERFORM private.route_purchased_liquid(s.id, g.code, p_quantity);
  ELSIF used_cargo + added_cargo > s.cargo_capacity_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;$new$);
    IF position('v_is_liquid boolean' IN v_updated) = 0
       OR position('route_purchased_liquid(s.id, g.code, p_quantity)' IN v_updated) = 0 THEN
      RAISE EXCEPTION 'LIQUID_PURCHASE_PATCH_FAILED: %', v_signature;
    END IF;
    EXECUTE v_updated;
  END LOOP;
END;
$purchase_rpcs$;

DO $sale_rpcs$
DECLARE v_signature text; v_definition text; v_updated text;
  v_signatures text[] := ARRAY['private.sell_market_good(text,integer)','private.sell_workshop_good(text,integer)'];
BEGIN
  FOREACH v_signature IN ARRAY v_signatures LOOP
    v_definition := pg_get_functiondef(v_signature::regprocedure);
    v_updated := replace(v_definition, 'new_used_cargo numeric(16,9);',
      'new_used_cargo numeric(16,9);' || E'\n  v_is_liquid boolean;');
    IF v_signature = 'private.sell_market_good(text,integer)' THEN
      v_updated := replace(v_updated,
        $old$SELECT quantity INTO inventory_quantity FROM public.ship_inventory
  WHERE ship_id = s.id AND good_code = g.code
  FOR UPDATE;
  IF NOT FOUND OR inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;$old$,
        $new$v_is_liquid := g.physical_state = 'liquid' AND g.quantity_unit = 'L';
  IF v_is_liquid THEN
    inventory_quantity := private.ship_sellable_good_quantity(s.id, g.code);
  ELSE
    SELECT quantity INTO inventory_quantity FROM public.ship_inventory
    WHERE ship_id = s.id AND good_code = g.code FOR UPDATE;
  END IF;
  IF inventory_quantity IS NULL OR inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;$new$);
      v_updated := replace(v_updated,
        $old$IF inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory WHERE ship_id = s.id AND good_code = g.code;
  ELSE
    UPDATE public.ship_inventory
    SET quantity = quantity - p_quantity, updated_at = clock_timestamp()
    WHERE ship_id = s.id AND good_code = g.code;
  END IF;$old$,
        $new$IF v_is_liquid THEN
    PERFORM private.remove_ship_liquid_stock(s.id, g.code, p_quantity);
  ELSIF inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory WHERE ship_id = s.id AND good_code = g.code;
  ELSE
    UPDATE public.ship_inventory SET quantity = quantity - p_quantity, updated_at = clock_timestamp()
    WHERE ship_id = s.id AND good_code = g.code;
  END IF;$new$);
    ELSE
      v_updated := replace(v_updated,
        $old$SELECT quantity
  INTO inventory_quantity
  FROM public.ship_inventory
  WHERE ship_id = s.id
    AND good_code = g.code
  FOR UPDATE;

  IF NOT FOUND OR inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;$old$,
        $new$v_is_liquid := g.physical_state = 'liquid' AND g.quantity_unit = 'L';
  IF v_is_liquid THEN
    inventory_quantity := private.ship_sellable_good_quantity(s.id, g.code);
  ELSE
    SELECT quantity INTO inventory_quantity FROM public.ship_inventory
    WHERE ship_id = s.id AND good_code = g.code FOR UPDATE;
  END IF;
  IF inventory_quantity IS NULL OR inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;$new$);
      v_updated := replace(v_updated,
        $old$IF inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory
    WHERE ship_id = s.id
      AND good_code = g.code;
  ELSE
    UPDATE public.ship_inventory
    SET quantity = quantity - p_quantity,
        updated_at = clock_timestamp()
    WHERE ship_id = s.id
      AND good_code = g.code;
  END IF;$old$,
        $new$IF v_is_liquid THEN
    PERFORM private.remove_ship_liquid_stock(s.id, g.code, p_quantity);
  ELSIF inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory WHERE ship_id = s.id AND good_code = g.code;
  ELSE
    UPDATE public.ship_inventory SET quantity = quantity - p_quantity, updated_at = clock_timestamp()
    WHERE ship_id = s.id AND good_code = g.code;
  END IF;$new$);
    END IF;
    IF position('v_is_liquid boolean' IN v_updated) = 0
       OR position('remove_ship_liquid_stock(s.id, g.code, p_quantity)' IN v_updated) = 0 THEN
      RAISE EXCEPTION 'LIQUID_SALE_PATCH_FAILED: %', v_signature;
    END IF;
    EXECUTE v_updated;
  END LOOP;
END;
$sale_rpcs$;

DO $catalog_rpcs$
DECLARE v_definition text; v_updated text;
BEGIN
  v_definition := pg_get_functiondef('private.get_planet_market()'::regprocedure);
  v_updated := replace(v_definition,
    $old$'cargo_volume_m3', g.cargo_volume_m3,$old$,
    $new$'cargo_volume_m3', g.cargo_volume_m3,
        'purchase_capacity_quantity', private.ship_good_purchase_capacity(v_ship.id, g.code),$new$);
  v_updated := replace(v_updated,
    $old$'inventory_quantity', COALESCE(i.quantity, 0),$old$,
    $new$'inventory_quantity', private.ship_sellable_good_quantity(v_ship.id, g.code),$new$);
  IF v_updated = v_definition OR position('purchase_capacity_quantity' IN v_updated) = 0 THEN
    RAISE EXCEPTION 'MARKET_CATALOG_PATCH_FAILED';
  END IF;
  EXECUTE v_updated;

  v_definition := pg_get_functiondef('private.get_planet_workshop()'::regprocedure);
  v_updated := replace(v_definition,
    $old$'cargo_volume_m3', g.cargo_volume_m3,$old$,
    $new$'cargo_volume_m3', g.cargo_volume_m3,
        'purchase_capacity_quantity', private.ship_good_purchase_capacity(v_ship.id, g.code),$new$);
  v_updated := replace(v_updated,
    $old$'inventory_quantity', COALESCE(i.quantity, 0)$old$,
    $new$'inventory_quantity', private.ship_sellable_good_quantity(v_ship.id, g.code)$new$);
  v_updated := replace(v_updated,
    $old$'inventory_quantity', i.quantity$old$,
    $new$'inventory_quantity', private.ship_sellable_good_quantity(v_ship.id, g.code)$new$);
  v_updated := replace(v_updated,
    $old$FROM public.goods AS g
  JOIN public.ship_inventory AS i
    ON i.ship_id = v_ship.id
   AND i.good_code = g.code$old$,
    $new$FROM public.goods AS g
  LEFT JOIN public.ship_inventory AS i
    ON i.ship_id = v_ship.id
   AND i.good_code = g.code$new$);
  v_updated := replace(v_updated,
    $old$AND i.quantity > 0;$old$,
    $new$AND private.ship_sellable_good_quantity(v_ship.id, g.code) > 0;$new$);
  IF position('purchase_capacity_quantity' IN v_updated) = 0
     OR position('LEFT LEFT JOIN' IN v_updated) > 0
     OR position('AND private.ship_sellable_good_quantity(v_ship.id, g.code) > 0' IN v_updated) = 0 THEN
    RAISE EXCEPTION 'WORKSHOP_CATALOG_PATCH_FAILED';
  END IF;
  EXECUTE v_updated;
END;
$catalog_rpcs$;

DO $automatic_refueling$
DECLARE v_definition text; v_updated text;
BEGIN
  v_definition := pg_get_functiondef('private.begin_ship_refueling(text,uuid,timestamptz)'::regprocedure);
  v_updated := replace(v_definition,
    $old$SELECT * INTO v_good
  FROM public.goods
  WHERE functional_type='fuel' AND fuel_type=v_ship.fuel_type;$old$,
    $new$SELECT g.* INTO v_good
  FROM private.ship_liquid_tank_contents contents
  JOIN public.ship_modules m ON m.id = contents.ship_module_id
  JOIN public.ship_module_catalog c ON c.module_code = m.module_code
  JOIN public.goods g ON g.code = contents.good_code
  WHERE m.ship_id = v_ship.id
    AND c.family = 'liquid_tank'
    AND g.functional_type = 'fuel'
    AND g.physical_state = 'liquid'
    AND g.quantity_unit = 'L'
    AND g.fuel_type = v_ship.fuel_type
  ORDER BY g.fuel_units_per_unit DESC, m.installed_at, m.id
  LIMIT 1;$new$);
  v_updated := replace(v_updated,
    $old$IF NOT FOUND
     OR v_good.quantity_unit<>'L'
     OR v_good.physical_state<>'liquid'
     OR v_good.fuel_units_per_unit IS NULL
     OR v_good.fuel_units_per_unit<=0
     OR v_ship.fuel_quantity_unit<>v_good.quantity_unit
     OR v_ship.fuel_units_per_unit<>v_good.fuel_units_per_unit THEN
    RETURN false;
  END IF;$old$,
    $new$IF NOT FOUND
     OR v_good.fuel_units_per_unit IS NULL
     OR v_good.fuel_units_per_unit<=0 THEN
    RETURN false;
  END IF;$new$);
  IF v_updated = v_definition
     OR position('contents.good_code' IN v_updated) = 0
     OR position('v_ship.fuel_units_per_unit<>v_good.fuel_units_per_unit' IN v_updated) > 0 THEN
    RAISE EXCEPTION 'AUTOMATIC_REFUELING_GOOD_SELECTION_PATCH_FAILED';
  END IF;
  EXECUTE v_updated;
END;
$automatic_refueling$;

DO $migrate_existing_liquids$
DECLARE v_stock record; v_available numeric; v_to_route numeric; v_remaining numeric;
BEGIN
  FOR v_stock IN
    SELECT i.ship_id, i.good_code, i.quantity
    FROM public.ship_inventory i JOIN public.goods g ON g.code = i.good_code
    WHERE g.physical_state = 'liquid' AND g.quantity_unit = 'L' AND i.quantity > 0
    ORDER BY i.ship_id, g.code
  LOOP
    v_available := private.ship_good_purchase_capacity(v_stock.ship_id, v_stock.good_code);
    v_to_route := TRUNC(LEAST(v_stock.quantity, GREATEST(0, v_available)), 6);
    IF v_to_route > 0 THEN
      PERFORM private.route_purchased_liquid(v_stock.ship_id, v_stock.good_code, v_to_route);
      v_remaining := v_stock.quantity - v_to_route;
      IF v_remaining <= 0.0000005 THEN
        DELETE FROM public.ship_inventory WHERE ship_id = v_stock.ship_id AND good_code = v_stock.good_code;
      ELSE
        UPDATE public.ship_inventory SET quantity = v_remaining, updated_at = clock_timestamp()
        WHERE ship_id = v_stock.ship_id AND good_code = v_stock.good_code;
      END IF;
    END IF;
  END LOOP;
END;
$migrate_existing_liquids$;

NOTIFY pgrst, 'reload schema';
