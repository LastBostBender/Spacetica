-- Enable authenticated in-flight replenishment for fuel, food and water.

-- Settle elapsed consumption before each transfer and reschedule depletion events.

CREATE OR REPLACE FUNCTION private.prepare_ship_supply_refill(p_player_id uuid)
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
  LIMIT 1
  FOR UPDATE OF t, s;

  IF NOT FOUND THEN
    SELECT t.id, s.id, 'interplanetary'::text
    INTO v_trip_id, v_ship_id, v_travel_type
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE s.player_id = p_player_id
      AND t.completed_at IS NULL
    ORDER BY t.departed_at DESC
    LIMIT 1
    FOR UPDATE OF t, s;
  END IF;

  IF NOT FOUND THEN
    RETURN QUERY SELECT
      NULL::uuid, NULL::uuid, NULL::text, clock_timestamp(),
      'SHIP_NOT_IN_ACTIVE_LOCAL_FLIGHT'::text;
    RETURN;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = v_ship_id
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RETURN QUERY SELECT
      v_ship_id, NULL::uuid, NULL::text, clock_timestamp(),
      'SHIP_ON_INTERSTELLAR_CARRIER'::text;
    RETURN;
  END IF;

  -- Settle fuel first. If this closes the trip for arrival or fuel depletion,
  -- the result is committed and the caller receives a non-transfer result.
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

  IF v_travel_type = 'planetary' THEN
    SELECT t.completed_at
    INTO v_completed_at
    FROM public.ship_planetary_travels AS t
    WHERE t.id = v_trip_id;
  ELSE
    SELECT t.completed_at
    INTO v_completed_at
    FROM public.ship_interplanetary_travels AS t
    WHERE t.id = v_trip_id;
  END IF;

  IF NOT FOUND OR v_completed_at IS NOT NULL THEN
    RETURN QUERY SELECT
      v_ship_id, NULL::uuid, v_travel_type, v_refill_at,
      'SHIP_NOT_IN_ACTIVE_LOCAL_FLIGHT'::text;
    RETURN;
  END IF;

  RETURN QUERY SELECT
    v_ship_id, v_trip_id, v_travel_type, v_refill_at, NULL::text;
END;
$function$


CREATE OR REPLACE FUNCTION private.reschedule_ship_travel_tick(p_trip_id uuid, p_travel_type text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_player_id uuid;
  v_ship_fuel numeric;
  v_departed_at timestamptz;
  v_arrives_at timestamptz;
  v_fuel_cost numeric;
  v_fuel_accounted_until timestamptz;
  v_duration_seconds numeric;
  v_depletion_at timestamptz;
  v_event_type text;
BEGIN
  IF p_travel_type = 'planetary' THEN
    SELECT s.player_id, s.fuel, t.departed_at, t.arrives_at,
           t.fuel_cost, t.fuel_accounted_until
    INTO v_player_id, v_ship_fuel, v_departed_at, v_arrives_at,
         v_fuel_cost, v_fuel_accounted_until
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.id = p_trip_id
      AND t.completed_at IS NULL;
    v_event_type := 'planetary_travel_tick';
  ELSIF p_travel_type = 'interplanetary' THEN
    SELECT s.player_id, s.fuel, t.departed_at, t.arrives_at,
           t.fuel_cost, t.fuel_accounted_until
    INTO v_player_id, v_ship_fuel, v_departed_at, v_arrives_at,
         v_fuel_cost, v_fuel_accounted_until
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.id = p_trip_id
      AND t.completed_at IS NULL;
    v_event_type := 'interplanetary_travel_tick';
  ELSE
    RAISE EXCEPTION 'INVALID_LOCAL_TRAVEL_TYPE' USING ERRCODE = '22023';
  END IF;

  IF NOT FOUND THEN
    RETURN;
  END IF;

  v_duration_seconds := GREATEST(
    0,
    EXTRACT(EPOCH FROM (v_arrives_at - v_departed_at))::numeric
  );

  IF v_fuel_cost > 0 AND v_duration_seconds > 0 THEN
    v_depletion_at := v_fuel_accounted_until
      + make_interval(secs => (
          GREATEST(0, v_ship_fuel) * v_duration_seconds / v_fuel_cost
        )::double precision);
  ELSE
    v_depletion_at := v_arrives_at;
  END IF;

  INSERT INTO private.scheduled_game_events (
    event_type, aggregate_id, player_id, scheduled_at, payload
  )
  VALUES (
    v_event_type,
    p_trip_id,
    v_player_id,
    LEAST(v_arrives_at, v_depletion_at),
    jsonb_build_object('travel_type', p_travel_type)
  )
  ON CONFLICT (event_type, aggregate_id)
  DO UPDATE SET
    player_id = EXCLUDED.player_id,
    scheduled_at = EXCLUDED.scheduled_at,
    payload = EXCLUDED.payload,
    status = 'pending',
    attempt_count = 0,
    failure_count = 0,
    last_attempt_at = NULL,
    last_error = NULL,
    processed_at = NULL;
END;
$function$


CREATE OR REPLACE FUNCTION private.unpack_ship_fuel(p_good_code text, p_quantity integer)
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
  v_inventory_quantity integer;
  v_fuel_added numeric;
  v_new_fuel numeric;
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
      AND v_good.fuel_type = ANY(c.accepted_fuel_types)
  ) INTO v_compatible;

  IF NOT v_compatible THEN
    RAISE EXCEPTION 'FUEL_NOT_COMPATIBLE_WITH_ENGINE' USING ERRCODE = '55000';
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

  UPDATE public.ships SET fuel = v_new_fuel WHERE id = v_ship.id;

  IF v_preparation.travel_type = 'planetary' THEN
    UPDATE public.ship_planetary_travels
    SET fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at)
    WHERE id = v_preparation.trip_id AND completed_at IS NULL;
  ELSE
    UPDATE public.ship_interplanetary_travels
    SET fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at)
    WHERE id = v_preparation.trip_id AND completed_at IS NULL;
  END IF;

  PERFORM private.reschedule_ship_travel_tick(
    v_preparation.trip_id,
    v_preparation.travel_type
  );

  RETURN jsonb_build_object(
    'good_code', v_good.code,
    'quantity_consumed', p_quantity,
    'fuel_added', v_fuel_added,
    'fuel', v_new_fuel,
    'max_fuel', v_ship.max_fuel,
    'inventory_quantity', v_inventory_quantity - p_quantity
  );
END;
$function$


CREATE OR REPLACE FUNCTION private.unpack_ship_food(p_good_code text, p_quantity integer)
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
  v_inventory_quantity integer;
  v_food_added numeric(14,8);
  v_new_food numeric(14,8);
  v_has_vending boolean;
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

  SELECT g.* INTO v_good
  FROM public.goods AS g
  WHERE g.code = p_good_code
    AND g.category = 'food'
    AND g.food_units_per_item IS NOT NULL;

  IF NOT FOUND OR v_good.food_units_per_item IS NULL THEN
    RAISE EXCEPTION 'GOOD_IS_NOT_CONSUMABLE_FOOD' USING ERRCODE = '22023';
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.ship_modules AS m
    JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
    WHERE m.ship_id = v_ship.id AND c.family = 'vending'
  ) INTO v_has_vending;

  IF NOT v_has_vending THEN
    RAISE EXCEPTION 'FOOD_MODULE_NOT_INSTALLED' USING ERRCODE = '55000';
  END IF;

  SELECT i.quantity INTO v_inventory_quantity
  FROM public.ship_inventory AS i
  WHERE i.ship_id = v_ship.id
    AND i.good_code = v_good.code
  FOR UPDATE;

  IF NOT FOUND OR v_inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;

  v_food_added := p_quantity * v_good.food_units_per_item;
  v_new_food := v_ship.food + v_food_added;

  IF v_new_food > v_ship.max_food THEN
    RAISE EXCEPTION 'INSUFFICIENT_VENDING_FOOD_CAPACITY' USING ERRCODE = '23514';
  END IF;

  IF v_inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory
    WHERE ship_id = v_ship.id AND good_code = v_good.code;
  ELSE
    UPDATE public.ship_inventory
    SET quantity = quantity - p_quantity, updated_at = clock_timestamp()
    WHERE ship_id = v_ship.id AND good_code = v_good.code;
  END IF;

  UPDATE public.ships SET food = v_new_food WHERE id = v_ship.id;
  PERFORM private.schedule_local_consumables_event(
    v_preparation.trip_id,
    v_preparation.travel_type
  );

  RETURN jsonb_build_object(
    'good_code', v_good.code,
    'quantity_consumed', p_quantity,
    'food_added', v_food_added,
    'food', v_new_food,
    'max_food', v_ship.max_food,
    'inventory_quantity', v_inventory_quantity - p_quantity
  );
END;
$function$


CREATE OR REPLACE FUNCTION private.unpack_ship_water(p_good_code text, p_quantity integer)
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
  v_inventory_quantity integer;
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
  PERFORM private.schedule_local_consumables_event(
    v_preparation.trip_id,
    v_preparation.travel_type
  );

  RETURN jsonb_build_object(
    'good_code', v_good.code,
    'quantity_consumed', p_quantity,
    'water_added', v_water_added,
    'water', v_new_water,
    'max_water', v_ship.max_water,
    'inventory_quantity', v_inventory_quantity - p_quantity
  );
END;
$function$


REVOKE ALL ON FUNCTION private.prepare_ship_supply_refill(uuid) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION private.reschedule_ship_travel_tick(uuid, text) FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION private.prepare_ship_supply_refill(uuid) IS 'Settles all active local-travel resource consumption before an authenticated mid-flight supply transfer.';

COMMENT ON FUNCTION private.reschedule_ship_travel_tick(uuid, text) IS 'Recomputes the next fuel-depletion event after an in-flight fuel transfer.';

COMMENT ON FUNCTION private.unpack_ship_fuel(text, integer) IS 'Transfers compatible cargo fuel into the engine while a local planetary or interplanetary flight is active.';

COMMENT ON FUNCTION private.unpack_ship_food(text, integer) IS 'Transfers consumable cargo food into the vending reserve during active local flight.';

COMMENT ON FUNCTION private.unpack_ship_water(text, integer) IS 'Transfers cargo water into the reservoir during active local flight.';
