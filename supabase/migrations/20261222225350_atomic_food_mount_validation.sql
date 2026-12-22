CREATE OR REPLACE FUNCTION private.mount_ship_food(
  p_good_code text,
  p_max_items numeric DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_inventory_quantity numeric(14,8);
  v_returned numeric(14,8) := 0;
  v_loaded numeric(14,8);
  v_food_added numeric(14,8);
  v_free_after_replace numeric(14,8);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;
  IF p_good_code IS NULL OR (p_max_items IS NOT NULL AND p_max_items<=0) THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE='22023';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);

  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error',v_preparation.error_code);
  END IF;

  PERFORM private.process_crew_payroll_ticks(v_user_id);

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id=v_preparation.ship_id
  FOR UPDATE;

  SELECT g.* INTO v_good
  FROM public.goods AS g
  WHERE g.code=p_good_code
    AND g.category='food'
    AND g.food_units_per_item IS NOT NULL
    AND g.food_units_per_item>0;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_IS_NOT_CONSUMABLE_FOOD' USING ERRCODE='22023';
  END IF;

  -- Validate the replacement before returning the currently mounted product.
  -- A failed mount must not silently leave the dispenser empty.
  v_free_after_replace := GREATEST(0,v_ship.max_food-v_ship.food_legacy);
  IF v_free_after_replace<=0 THEN
    RETURN jsonb_build_object('error','INSUFFICIENT_VENDING_FOOD_CAPACITY');
  END IF;

  IF v_ship.mounted_food_good_code=p_good_code
     AND v_ship.max_food-v_ship.food<=0 THEN
    RETURN jsonb_build_object('error','INSUFFICIENT_VENDING_FOOD_CAPACITY');
  END IF;

  SELECT i.quantity INTO v_inventory_quantity
  FROM public.ship_inventory AS i
  WHERE i.ship_id=v_ship.id
    AND i.good_code=p_good_code
  FOR UPDATE;

  IF NOT FOUND OR v_inventory_quantity<=0 THEN
    RETURN jsonb_build_object('error','INSUFFICIENT_GOOD_INVENTORY');
  END IF;

  IF v_ship.mounted_food_good_code IS DISTINCT FROM p_good_code
     AND v_ship.mounted_food_good_code IS NOT NULL THEN
    v_returned := private.return_mounted_ship_food(v_ship.id);
  END IF;

  v_loaded := private.load_ship_food_good(v_ship.id,p_good_code,p_max_items,clock_timestamp());
  IF v_loaded<=0 THEN
    RAISE EXCEPTION 'FOOD_MOUNT_TRANSACTION_FAILED' USING ERRCODE='23514';
  END IF;

  v_food_added := v_loaded*v_good.food_units_per_item;

  IF v_preparation.trip_id IS NOT NULL THEN
    PERFORM private.schedule_local_consumables_event(v_preparation.trip_id,v_preparation.travel_type);
  END IF;

  SELECT s.* INTO v_ship FROM public.ships AS s WHERE s.id=v_ship.id;
  RETURN jsonb_build_object(
    'good_code',p_good_code,
    'quantity_loaded',v_loaded,
    'food_added',v_food_added,
    'food',v_ship.food,
    'max_food',v_ship.max_food,
    'previous_quantity_returned',v_returned
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.reload_ship_food()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_loaded numeric(14,8);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);
  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error',v_preparation.error_code);
  END IF;
  PERFORM private.process_crew_payroll_ticks(v_user_id);

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id=v_preparation.ship_id
  FOR UPDATE;

  IF v_ship.mounted_food_good_code IS NULL THEN
    RETURN jsonb_build_object('error','NO_MOUNTED_FOOD_PRODUCT');
  END IF;

  IF v_ship.max_food-v_ship.food<=0 THEN
    RETURN jsonb_build_object('error','INSUFFICIENT_VENDING_FOOD_CAPACITY');
  END IF;

  SELECT g.* INTO v_good
  FROM public.goods AS g
  WHERE g.code=v_ship.mounted_food_good_code;

  v_loaded := private.load_ship_food_good(
    v_ship.id,v_ship.mounted_food_good_code,NULL,clock_timestamp()
  );

  IF v_loaded<=0 THEN
    RETURN jsonb_build_object('error','INSUFFICIENT_GOOD_INVENTORY');
  END IF;

  IF v_preparation.trip_id IS NOT NULL THEN
    PERFORM private.schedule_local_consumables_event(v_preparation.trip_id,v_preparation.travel_type);
  END IF;

  SELECT s.* INTO v_ship FROM public.ships AS s WHERE s.id=v_ship.id;
  RETURN jsonb_build_object(
    'good_code',v_good.code,
    'quantity_loaded',v_loaded,
    'food_added',v_loaded*v_good.food_units_per_item,
    'food',v_ship.food,
    'max_food',v_ship.max_food
  );
END;
$function$;

NOTIFY pgrst, 'reload schema';
