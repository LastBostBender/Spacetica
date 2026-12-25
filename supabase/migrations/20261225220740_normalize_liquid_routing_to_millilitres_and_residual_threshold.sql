-- Route liquid purchases at the established 0.001 L operational precision.
-- Keep unrestricted numeric intermediates; treat any remainder <= 0.0005 L as
-- the canonical empty-tank residual instead of increasing decimal scale.
CREATE OR REPLACE FUNCTION private.route_purchased_liquid(p_ship_id uuid, p_good_code text, p_quantity numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE; v_good public.goods%ROWTYPE; v_tank record;
  v_engine_compatible boolean := false; v_has_water_tank boolean := false;
  v_remaining numeric; v_engine_litres numeric := 0;
  v_water_litres numeric := 0; v_tank_litres numeric := 0;
  v_added_l numeric := 0; v_added_water numeric := 0;
  v_free_tank numeric; v_to_store numeric;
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
    IF v_good.fuel_type IS NULL THEN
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
        GREATEST(0, v_ship.max_fuel - v_ship.fuel)), 3);
      IF v_engine_litres > 0 THEN
        v_added_l := v_engine_litres;
        UPDATE public.ships
        SET fuel = LEAST(max_fuel, fuel + v_added_l),
            fuel_type = v_good.fuel_type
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
        GREATEST(0, v_ship.max_water - v_ship.water) / v_good.water_units_per_item), 3);
      IF v_water_litres > 0 THEN
        v_added_water := v_water_litres * v_good.water_units_per_item;
        UPDATE public.ships SET water = LEAST(max_water, water + v_added_water) WHERE id = v_ship.id;
        v_remaining := GREATEST(0, v_remaining - v_water_litres);
      END IF;
    END IF;
  END IF;

  IF v_remaining > 0.0005 THEN
    FOR v_tank IN
      SELECT m.id AS module_id, c.liquid_capacity_l AS capacity_l,
             contents.good_code AS existing_good_code, COALESCE(contents.quantity_l, 0) AS quantity_l
      FROM public.ship_modules m
      JOIN public.ship_module_catalog c ON c.module_code = m.module_code
      LEFT JOIN private.ship_liquid_tank_contents contents ON contents.ship_module_id = m.id
      WHERE m.ship_id = v_ship.id AND c.family = 'liquid_tank'
        AND (contents.good_code IS NULL OR private.liquid_quantity_is_residual(contents.quantity_l) OR contents.good_code = v_good.code)
        AND NOT EXISTS (
          SELECT 1 FROM private.ship_fabrication_liquid_reservations reservations
          WHERE reservations.ship_module_id=m.id AND reservations.good_code<>v_good.code
        )
      ORDER BY m.installed_at, m.id FOR UPDATE OF m
    LOOP
      EXIT WHEN v_remaining <= 0.0005;
      v_free_tank := GREATEST(0,v_tank.capacity_l
        - CASE WHEN private.liquid_quantity_is_residual(v_tank.quantity_l) THEN 0 ELSE v_tank.quantity_l END
        - COALESCE((SELECT SUM(reservations.reserved_quantity_l)
          FROM private.ship_fabrication_liquid_reservations reservations
          WHERE reservations.ship_module_id=v_tank.module_id),0));
      v_to_store := TRUNC(LEAST(v_remaining, v_free_tank), 3);
      IF v_to_store > 0 THEN
        IF v_tank.existing_good_code IS NULL OR private.liquid_quantity_is_residual(v_tank.quantity_l) THEN
          INSERT INTO private.ship_liquid_tank_contents(ship_module_id, good_code, quantity_l)
          VALUES (v_tank.module_id, v_good.code, v_to_store)
          ON CONFLICT (ship_module_id) DO UPDATE
          SET good_code = EXCLUDED.good_code,
              quantity_l = EXCLUDED.quantity_l,
              updated_at = clock_timestamp();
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
  IF v_remaining > 0.0005 THEN
    RAISE EXCEPTION 'INSUFFICIENT_LIQUID_STORAGE_CAPACITY' USING ERRCODE = '23514';
  END IF;
  RETURN jsonb_build_object(
    'good_code', v_good.code, 'quantity_routed_l', p_quantity,
    'engine_l', v_engine_litres, 'engine_added_l', v_added_l,
    'water_reservoir_l', v_water_litres, 'water_added', v_added_water,
    'reserve_tanks_l', v_tank_litres
  );
END;
$function$;

DO $verify_millilitre_routing$
DECLARE
  v_remaining numeric;
  v_transfer numeric;
BEGIN
  v_remaining := 14.6314179;
  v_transfer := trunc(v_remaining, 3);
  IF v_transfer <> 14.631 OR v_remaining - v_transfer > 0.0005 THEN
    RAISE EXCEPTION 'MILLILITRE_ROUTING_TOLERANCE_FAILED';
  END IF;
  v_remaining := 0.5;
  v_transfer := trunc(v_remaining, 3);
  IF v_transfer <> 0.5 THEN
    RAISE EXCEPTION 'HALF_LITRE_ROUTING_FAILED';
  END IF;
  IF private.liquid_quantity_is_residual(0.0005) IS NOT TRUE
     OR private.liquid_quantity_is_residual(0.0005001) IS NOT FALSE THEN
    RAISE EXCEPTION 'LIQUID_RESIDUAL_THRESHOLD_MISMATCH';
  END IF;
END
$verify_millilitre_routing$;

NOTIFY pgrst, 'reload schema';
