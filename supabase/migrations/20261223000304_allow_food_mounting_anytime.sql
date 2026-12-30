CREATE OR REPLACE FUNCTION private.prepare_ship_food_operation(p_player_id uuid)
 RETURNS TABLE(ship_id uuid, trip_id uuid, travel_type text, refill_at timestamp with time zone, error_code text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_ship_id uuid;
  v_trip_id uuid;
  v_travel_type text;
  v_completed_at timestamptz;
  v_refill_at timestamptz;
  v_previous_game_event_as_of text;
BEGIN
  IF auth.uid() IS NULL OR auth.uid() <> p_player_id THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('ship-supply-refill:' || p_player_id::text, 0)
  );

  SELECT t.id, s.id, 'planetary'::text
  INTO v_trip_id, v_ship_id, v_travel_type
  FROM public.ship_planetary_travels AS t
  JOIN public.ships AS s ON s.id = t.ship_id
  WHERE s.player_id = p_player_id
    AND t.completed_at IS NULL
  ORDER BY t.departed_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    SELECT t.id, s.id, 'interplanetary'::text
    INTO v_trip_id, v_ship_id, v_travel_type
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE s.player_id = p_player_id
      AND t.completed_at IS NULL
    ORDER BY t.departed_at DESC
    LIMIT 1;
  END IF;

  IF NOT FOUND THEN
    SELECT s.id
    INTO v_ship_id
    FROM public.ships AS s
    WHERE s.player_id = p_player_id
    LIMIT 1;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
    END IF;

    RETURN QUERY SELECT
      v_ship_id, NULL::uuid, NULL::text, clock_timestamp(), NULL::text;
    RETURN;
  END IF;

  -- Food selection is a ship operation, not a refuelling stop:
  -- it remains available while docked, in local/interplanetary flight,
  -- in open space, or aboard an interstellar carrier.
  PERFORM private.process_planetary_travel_ticks(p_player_id);
  PERFORM private.process_interplanetary_travel_ticks(p_player_id);

  v_refill_at := clock_timestamp();
  v_previous_game_event_as_of := current_setting('spacetica.game_event_as_of', true);
  PERFORM set_config('spacetica.game_event_as_of', v_refill_at::text, true);
  PERFORM private.process_food_consumption_ticks(p_player_id);
  PERFORM private.process_water_consumption_ticks(p_player_id);
  PERFORM set_config(
    'spacetica.game_event_as_of',
    COALESCE(v_previous_game_event_as_of, ''),
    true
  );

  -- Lock after settlement so the travel processors do not skip this trip.
  IF v_travel_type = 'planetary' THEN
    SELECT t.completed_at
    INTO v_completed_at
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.id = v_trip_id
      AND s.id = v_ship_id
    FOR UPDATE OF t, s;
  ELSE
    SELECT t.completed_at
    INTO v_completed_at
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.id = v_trip_id
      AND s.id = v_ship_id
    FOR UPDATE OF t, s;
  END IF;

  IF NOT FOUND OR v_completed_at IS NOT NULL THEN
    RETURN QUERY SELECT
      v_ship_id, NULL::uuid, v_travel_type, v_refill_at, NULL::text;
    RETURN;
  END IF;

  RETURN QUERY SELECT
    v_ship_id, v_trip_id, v_travel_type, v_refill_at, NULL::text;
END;
$function$


CREATE OR REPLACE FUNCTION private.mount_ship_food(p_good_code text, p_max_items numeric DEFAULT NULL::numeric)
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
  FROM private.prepare_ship_food_operation(v_user_id);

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
$function$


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
  FROM private.prepare_ship_food_operation(v_user_id);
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
$function$


CREATE OR REPLACE FUNCTION private.unmount_ship_food()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_good_code text;
  v_returned numeric(14,8);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_food_operation(v_user_id);
  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error',v_preparation.error_code);
  END IF;
  PERFORM private.process_crew_payroll_ticks(v_user_id);

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id=v_preparation.ship_id
  FOR UPDATE;

  v_good_code := v_ship.mounted_food_good_code;
  v_returned := private.return_mounted_ship_food(v_ship.id);

  IF v_preparation.trip_id IS NOT NULL THEN
    IF v_ship.food_legacy<=0 THEN
      INSERT INTO private.ship_food_starvation_periods(
        ship_id,travel_type,travel_id,started_at
      )
      SELECT v_ship.id,v_preparation.travel_type,v_preparation.trip_id,clock_timestamp()
      WHERE NOT EXISTS (
        SELECT 1 FROM private.ship_food_starvation_periods AS p
        WHERE p.ship_id=v_ship.id
          AND p.travel_type=v_preparation.travel_type
          AND p.travel_id=v_preparation.trip_id
          AND p.ended_at IS NULL
      );
    END IF;

    PERFORM private.schedule_local_consumables_event(
      v_preparation.trip_id,v_preparation.travel_type
    );
  END IF;

  RETURN jsonb_build_object(
    'good_code',v_good_code,
    'quantity_returned',v_returned,
    'food',v_ship.food_legacy,
    'max_food',v_ship.max_food
  );
END;
$function$


REVOKE ALL ON FUNCTION private.prepare_ship_food_operation(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.prepare_ship_food_operation(uuid) TO authenticated;
