
ALTER TABLE public.goods
  ADD COLUMN IF NOT EXISTS category text NOT NULL DEFAULT 'material',
  ADD COLUMN IF NOT EXISTS food_units_per_item numeric(12,4);

UPDATE public.goods
SET category = CASE
  WHEN code = 'freeze_dried_protein' THEN 'food'
  WHEN functional_type = 'fuel' THEN 'fuel'
  WHEN code = 'cobrelite_ammunition' THEN 'warfare'
  WHEN code = 'analysis_probe' THEN 'equipment'
  ELSE 'material'
END;

ALTER TABLE public.goods
  DROP CONSTRAINT IF EXISTS goods_category_valid,
  ADD CONSTRAINT goods_category_valid
    CHECK (category = ANY (ARRAY['food','fuel','material','equipment','warfare']::text[])),
  DROP CONSTRAINT IF EXISTS goods_food_units_valid,
  ADD CONSTRAINT goods_food_units_valid
    CHECK (food_units_per_item IS NULL OR (category = 'food' AND food_units_per_item > 0));

UPDATE public.goods
SET category = 'food', food_units_per_item = NULL
WHERE code = 'freeze_dried_protein';

INSERT INTO public.goods (
  code, name, branch, cargo_volume_m3, reference_price_credits,
  functional_type, fuel_type, fuel_units_per_item, sales_channel,
  category, food_units_per_item
)
VALUES (
  'synthetic_pizza', 'Pizza sintética', 'agriculture', 1, 1000,
  'commodity', NULL, NULL, 'market', 'food', 10
)
ON CONFLICT (code) DO UPDATE
SET name = EXCLUDED.name,
    branch = EXCLUDED.branch,
    cargo_volume_m3 = EXCLUDED.cargo_volume_m3,
    reference_price_credits = EXCLUDED.reference_price_credits,
    functional_type = EXCLUDED.functional_type,
    sales_channel = EXCLUDED.sales_channel,
    category = EXCLUDED.category,
    food_units_per_item = EXCLUDED.food_units_per_item;

ALTER TABLE public.ships
  ALTER COLUMN food TYPE numeric(14,8) USING food::numeric(14,8);

ALTER TABLE public.ship_planetary_travels
  ADD COLUMN IF NOT EXISTS food_consumed numeric(14,8) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS food_accounted_until timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD COLUMN IF NOT EXISTS food_crew_count smallint NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS food_consumption_multiplier numeric(8,6) NOT NULL DEFAULT 1;

ALTER TABLE public.ship_interplanetary_travels
  ADD COLUMN IF NOT EXISTS food_consumed numeric(14,8) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS food_accounted_until timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD COLUMN IF NOT EXISTS food_crew_count smallint NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS food_consumption_multiplier numeric(8,6) NOT NULL DEFAULT 1;

ALTER TABLE public.ship_planetary_travels
  DROP CONSTRAINT IF EXISTS ship_planetary_travels_food_values_valid,
  ADD CONSTRAINT ship_planetary_travels_food_values_valid
    CHECK (food_consumed >= 0 AND food_crew_count >= 1 AND food_consumption_multiplier >= 0);

ALTER TABLE public.ship_interplanetary_travels
  DROP CONSTRAINT IF EXISTS ship_interplanetary_travels_food_values_valid,
  ADD CONSTRAINT ship_interplanetary_travels_food_values_valid
    CHECK (food_consumed >= 0 AND food_crew_count >= 1 AND food_consumption_multiplier >= 0);

CREATE OR REPLACE FUNCTION private.get_active_ship_crew_count(p_ship_id uuid)
RETURNS smallint
LANGUAGE sql
STABLE
SET search_path = ''
AS $function$
  SELECT 1::smallint;
$function$;

CREATE OR REPLACE FUNCTION private.get_ship_food_consumption_multiplier(p_ship_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = ''
AS $function$
  SELECT 1::numeric;
$function$;

REVOKE ALL ON FUNCTION private.get_active_ship_crew_count(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.get_ship_food_consumption_multiplier(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.prepare_ship_food_for_local_flight()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE;
  v_crew_count smallint;
  v_multiplier numeric(8,6);
  v_departure_charge numeric(14,8);
BEGIN
  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.id = NEW.ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_ship.food <= 0 THEN
    RAISE EXCEPTION 'NO_FOOD_TO_MOVE' USING ERRCODE = '22023';
  END IF;

  v_crew_count := GREATEST(1, private.get_active_ship_crew_count(v_ship.id));
  v_multiplier := GREATEST(0, private.get_ship_food_consumption_multiplier(v_ship.id))::numeric(8,6);
  v_departure_charge := LEAST(v_ship.food, v_multiplier);

  UPDATE public.ships
  SET food = GREATEST(0, food - v_departure_charge)
  WHERE id = v_ship.id;

  NEW.food_consumed := v_departure_charge;
  NEW.food_accounted_until := NEW.departed_at;
  NEW.food_crew_count := v_crew_count;
  NEW.food_consumption_multiplier := v_multiplier;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.prepare_ship_food_for_local_flight() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS ship_planetary_travels_prepare_food ON public.ship_planetary_travels;
CREATE TRIGGER ship_planetary_travels_prepare_food
BEFORE INSERT ON public.ship_planetary_travels
FOR EACH ROW
EXECUTE FUNCTION private.prepare_ship_food_for_local_flight();

DROP TRIGGER IF EXISTS ship_interplanetary_travels_prepare_food ON public.ship_interplanetary_travels;
CREATE TRIGGER ship_interplanetary_travels_prepare_food
BEFORE INSERT ON public.ship_interplanetary_travels
FOR EACH ROW
EXECUTE FUNCTION private.prepare_ship_food_for_local_flight();

CREATE OR REPLACE FUNCTION private.process_food_consumption_ticks(p_player_id uuid DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_tick_time timestamptz := clock_timestamp();
  v_trip record;
  v_ship public.ships%ROWTYPE;
  v_effective_until timestamptz;
  v_elapsed_seconds numeric;
  v_food_due numeric(14,8);
  v_food_delta numeric(14,8);
  v_processed integer := 0;
BEGIN
  FOR v_trip IN
    SELECT
      t.id,
      t.ship_id,
      t.food_accounted_until,
      t.completed_at,
      t.arrives_at,
      t.food_crew_count,
      t.food_consumption_multiplier
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.food_accounted_until < LEAST(COALESCE(t.completed_at, t.arrives_at), t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id = p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t, s SKIP LOCKED
  LOOP
    SELECT s.*
    INTO v_ship
    FROM public.ships AS s
    WHERE s.id = v_trip.ship_id
    FOR UPDATE;

    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    v_effective_until := LEAST(
      v_tick_time,
      COALESCE(v_trip.completed_at, v_trip.arrives_at),
      v_trip.arrives_at
    );

    v_elapsed_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (v_effective_until - v_trip.food_accounted_until))::numeric
    );

    v_food_due := (
      v_elapsed_seconds / 60
      * 2
      * v_trip.food_crew_count
      * v_trip.food_consumption_multiplier
    )::numeric(14,8);

    v_food_delta := LEAST(v_ship.food, GREATEST(0, v_food_due));

    UPDATE public.ships
    SET food = GREATEST(0, food - v_food_delta)
    WHERE id = v_ship.id;

    UPDATE public.ship_planetary_travels
    SET food_consumed = food_consumed + v_food_delta,
        food_accounted_until = v_effective_until
    WHERE id = v_trip.id;

    v_processed := v_processed + 1;
  END LOOP;

  FOR v_trip IN
    SELECT
      t.id,
      t.ship_id,
      t.food_accounted_until,
      t.completed_at,
      t.arrives_at,
      t.food_crew_count,
      t.food_consumption_multiplier
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.food_accounted_until < LEAST(COALESCE(t.completed_at, t.arrives_at), t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id = p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t, s SKIP LOCKED
  LOOP
    SELECT s.*
    INTO v_ship
    FROM public.ships AS s
    WHERE s.id = v_trip.ship_id
    FOR UPDATE;

    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    v_effective_until := LEAST(
      v_tick_time,
      COALESCE(v_trip.completed_at, v_trip.arrives_at),
      v_trip.arrives_at
    );

    v_elapsed_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (v_effective_until - v_trip.food_accounted_until))::numeric
    );

    v_food_due := (
      v_elapsed_seconds / 60
      * 2
      * v_trip.food_crew_count
      * v_trip.food_consumption_multiplier
    )::numeric(14,8);

    v_food_delta := LEAST(v_ship.food, GREATEST(0, v_food_due));

    UPDATE public.ships
    SET food = GREATEST(0, food - v_food_delta)
    WHERE id = v_ship.id;

    UPDATE public.ship_interplanetary_travels
    SET food_consumed = food_consumed + v_food_delta,
        food_accounted_until = v_effective_until
    WHERE id = v_trip.id;

    v_processed := v_processed + 1;
  END LOOP;

  RETURN v_processed;
END;
$function$;

REVOKE ALL ON FUNCTION private.process_food_consumption_ticks(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.resolve_all_due_food_consumption()
RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT private.process_food_consumption_ticks(NULL);
$function$;

REVOKE ALL ON FUNCTION private.resolve_all_due_food_consumption() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.unpack_ship_food(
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
    WHERE m.ship_id = v_ship.id
      AND c.family = 'vending'
  )
  INTO v_has_vending;

  IF NOT v_has_vending THEN
    RAISE EXCEPTION 'FOOD_MODULE_NOT_INSTALLED' USING ERRCODE = '55000';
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

  v_food_added := p_quantity * v_good.food_units_per_item;
  v_new_food := v_ship.food + v_food_added;

  IF v_new_food > v_ship.max_food THEN
    RAISE EXCEPTION 'INSUFFICIENT_VENDING_FOOD_CAPACITY' USING ERRCODE = '23514';
  END IF;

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

  UPDATE public.ships
  SET food = v_new_food
  WHERE id = v_ship.id;

  RETURN jsonb_build_object(
    'good_code', v_good.code,
    'quantity_consumed', p_quantity,
    'food_added', v_food_added,
    'food', v_new_food,
    'max_food', v_ship.max_food,
    'inventory_quantity', v_inventory_quantity - p_quantity
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.unpack_ship_food(text, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.unpack_ship_food(text, integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.unpack_ship_food(
  p_good_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.unpack_ship_food(p_good_code, p_quantity);
$function$;

REVOKE ALL ON FUNCTION public.unpack_ship_food(text, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.unpack_ship_food(text, integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_ship_loadout()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_occupied_volume numeric(8,2);
  v_used_cargo numeric(12,2);
  v_modules jsonb;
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
        'cargo_capacity_m3', c.cargo_capacity_m3,
        'fuel_capacity', c.fuel_capacity,
        'food_capacity', c.food_capacity,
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

  SELECT
    COALESCE(sum(i.quantity * g.cargo_volume_m3), 0),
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
    )
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_ship_loadout() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_ship_loadout() TO authenticated;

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

REVOKE ALL ON FUNCTION private.process_food_consumption_ticks(uuid) FROM PUBLIC, anon, authenticated;
SELECT cron.unschedule(jobid)
FROM cron.job
WHERE jobname = 'spacetica-process-local-food-consumption';
SELECT cron.schedule(
  'spacetica-process-local-food-consumption',
  '5 seconds',
  'SELECT private.resolve_all_due_food_consumption();'
);
