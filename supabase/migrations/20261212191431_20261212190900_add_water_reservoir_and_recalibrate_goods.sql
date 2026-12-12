ALTER TABLE public.ships
  ADD COLUMN water numeric(14,8) NOT NULL DEFAULT 100
    CHECK (water >= 0),
  ADD COLUMN max_water smallint NOT NULL DEFAULT 100
    CHECK (max_water > 0),
  ADD CONSTRAINT ships_water_within_capacity
    CHECK (water <= max_water);

COMMENT ON COLUMN public.ships.water IS
  'Current usable water reserve. Stored separately from water goods in cargo inventory.';
COMMENT ON COLUMN public.ships.max_water IS
  'Maximum usable water reserve provided by installed water-tank modules.';

ALTER TABLE public.ship_module_catalog
  ADD COLUMN water_capacity smallint NOT NULL DEFAULT 0
    CHECK (water_capacity >= 0);

COMMENT ON COLUMN public.ship_module_catalog.water_capacity IS
  'Usable water-reserve capacity supplied by this installed module, in water units.';

ALTER TABLE public.goods
  ADD COLUMN water_units_per_item numeric(10,2);

ALTER TABLE public.goods
  ADD CONSTRAINT goods_water_metadata_valid
  CHECK (
    (functional_type = 'water'
      AND category = 'material'
      AND water_units_per_item > 0)
    OR
    (functional_type <> 'water'
      AND water_units_per_item IS NULL)
  );

UPDATE public.goods SET cargo_volume_m3 = 0.20 WHERE code = 'copper_ore';
UPDATE public.goods SET cargo_volume_m3 = 0.10, reference_price_credits = 12000 WHERE code = 'petreoro';
UPDATE public.goods SET cargo_volume_m3 = 5.00, reference_price_credits = 12000 WHERE code = 'analysis_probe';
UPDATE public.goods SET cargo_volume_m3 = 0.20, reference_price_credits = 1000 WHERE code = 'synthetic_pizza';
UPDATE public.goods SET cargo_volume_m3 = 0.05 WHERE code = 'freeze_dried_protein';

INSERT INTO public.goods (
  code, name, branch, cargo_volume_m3, reference_price_credits,
  functional_type, fuel_type, fuel_units_per_item, sales_channel,
  category, food_units_per_item, water_units_per_item
)
VALUES (
  'water', 'Agua', 'agriculture', 0.10, 500,
  'water', NULL, NULL, 'market',
  'material', NULL, 10
)
ON CONFLICT (code) DO UPDATE
SET name = EXCLUDED.name,
    branch = EXCLUDED.branch,
    cargo_volume_m3 = EXCLUDED.cargo_volume_m3,
    reference_price_credits = EXCLUDED.reference_price_credits,
    functional_type = EXCLUDED.functional_type,
    fuel_type = EXCLUDED.fuel_type,
    fuel_units_per_item = EXCLUDED.fuel_units_per_item,
    sales_channel = EXCLUDED.sales_channel,
    category = EXCLUDED.category,
    food_units_per_item = EXCLUDED.food_units_per_item,
    water_units_per_item = EXCLUDED.water_units_per_item;

COMMENT ON COLUMN public.goods.cargo_volume_m3 IS
  'Cargo hold volume occupied by one whole commercial inventory unit. Mission, market, recipe and cargo quantities remain integer units.';
COMMENT ON COLUMN public.goods.water_units_per_item IS
  'Usable water-reserve units obtained by unpacking one cargo unit of this good.';

INSERT INTO public.ship_module_catalog (
  module_code, family, name, description, tier, physical_volume_m3,
  cargo_capacity_m3, fuel_capacity, food_capacity, water_capacity,
  crew_capacity, accepted_fuel_types, properties
)
VALUES (
  'water_tank_basic', 'water_tank', 'Depósito de agua',
  'Reserva y distribuye agua para la navegación y la tripulación.',
  'basic', 2, 0, 0, 0, 100, 0, '{}',
  '{"water_consumption_factor":0.75}'::jsonb
)
ON CONFLICT (module_code) DO UPDATE
SET family = EXCLUDED.family,
    name = EXCLUDED.name,
    description = EXCLUDED.description,
    tier = EXCLUDED.tier,
    physical_volume_m3 = EXCLUDED.physical_volume_m3,
    water_capacity = EXCLUDED.water_capacity,
    properties = EXCLUDED.properties;

CREATE OR REPLACE FUNCTION private.refresh_ship_module_outputs()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  target_ship_id uuid;
  cargo_capacity numeric(8,2);
  fuel_capacity integer;
  food_capacity integer;
  water_capacity integer;
BEGIN
  IF TG_OP = 'DELETE' THEN
    target_ship_id := OLD.ship_id;
  ELSE
    target_ship_id := NEW.ship_id;
  END IF;

  SELECT
    COALESCE(sum(c.cargo_capacity_m3), 0),
    COALESCE(sum(c.fuel_capacity), 0),
    COALESCE(sum(c.food_capacity), 0),
    COALESCE(sum(c.water_capacity), 0)
  INTO cargo_capacity, fuel_capacity, food_capacity, water_capacity
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = target_ship_id;

  UPDATE public.ships AS s
  SET cargo_capacity_m3 = cargo_capacity,
      max_fuel = GREATEST(1, fuel_capacity)::smallint,
      fuel = LEAST(s.fuel, GREATEST(1, fuel_capacity)),
      max_food = GREATEST(1, food_capacity)::smallint,
      food = LEAST(s.food, GREATEST(1, food_capacity)),
      max_water = GREATEST(1, water_capacity)::smallint,
      water = LEAST(s.water, GREATEST(1, water_capacity))
  WHERE s.id = target_ship_id;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.refresh_ship_module_outputs() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.seed_default_ship_modules()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  INSERT INTO public.ship_modules (ship_id, module_code)
  VALUES
    (NEW.id, 'cabin_basic'),
    (NEW.id, 'engine_basic'),
    (NEW.id, 'room_basic'),
    (NEW.id, 'bathroom_basic'),
    (NEW.id, 'cleaning_basic'),
    (NEW.id, 'vending_basic'),
    (NEW.id, 'water_tank_basic'),
    (NEW.id, 'seats_basic'),
    (NEW.id, 'cargo_bay_basic');
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.seed_default_ship_modules() FROM PUBLIC, anon, authenticated;

INSERT INTO public.ship_modules (ship_id, module_code)
SELECT s.id, 'water_tank_basic'
FROM public.ships AS s
WHERE NOT EXISTS (
  SELECT 1 FROM public.ship_modules AS m
  WHERE m.ship_id = s.id AND m.module_code = 'water_tank_basic'
);

ALTER TABLE public.ship_planetary_travels
  ADD COLUMN water_consumed numeric(14,8) NOT NULL DEFAULT 0,
  ADD COLUMN water_accounted_until timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD COLUMN water_consumption_multiplier numeric(8,6) NOT NULL DEFAULT 1,
  ADD CONSTRAINT ship_planetary_travels_water_values_valid
    CHECK (water_consumed >= 0 AND water_consumption_multiplier >= 0);

ALTER TABLE public.ship_interplanetary_travels
  ADD COLUMN water_consumed numeric(14,8) NOT NULL DEFAULT 0,
  ADD COLUMN water_accounted_until timestamptz NOT NULL DEFAULT clock_timestamp(),
  ADD COLUMN water_consumption_multiplier numeric(8,6) NOT NULL DEFAULT 1,
  ADD CONSTRAINT ship_interplanetary_travels_water_values_valid
    CHECK (water_consumed >= 0 AND water_consumption_multiplier >= 0);

CREATE OR REPLACE FUNCTION private.get_ship_water_consumption_multiplier(p_ship_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = ''
AS $function$
  SELECT 1::numeric;
$function$;

REVOKE ALL ON FUNCTION private.get_ship_water_consumption_multiplier(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.prepare_ship_food_for_local_flight()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE;
  v_crew_count smallint;
  v_food_multiplier numeric(8,6);
  v_water_multiplier numeric(8,6);
  v_food_departure_charge numeric(14,8);
  v_water_departure_charge numeric(14,8);
BEGIN
  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id = NEW.ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;
  IF v_ship.food <= 0 THEN
    RAISE EXCEPTION 'NO_FOOD_TO_MOVE' USING ERRCODE = '22023';
  END IF;
  IF v_ship.water <= 0 THEN
    RAISE EXCEPTION 'NO_WATER_TO_MOVE' USING ERRCODE = '22023';
  END IF;

  v_crew_count := GREATEST(1, private.get_active_ship_crew_count(v_ship.id));
  v_food_multiplier := GREATEST(0, private.get_ship_food_consumption_multiplier(v_ship.id))::numeric(8,6);
  v_water_multiplier := GREATEST(0, private.get_ship_water_consumption_multiplier(v_ship.id))::numeric(8,6);
  v_food_departure_charge := LEAST(v_ship.food, v_food_multiplier);
  v_water_departure_charge := LEAST(v_ship.water, 0.75 * v_water_multiplier);

  UPDATE public.ships
  SET food = GREATEST(0, food - v_food_departure_charge),
      water = GREATEST(0, water - v_water_departure_charge)
  WHERE id = v_ship.id;

  NEW.food_consumed := v_food_departure_charge;
  NEW.food_accounted_until := NEW.departed_at;
  NEW.food_crew_count := v_crew_count;
  NEW.food_consumption_multiplier := v_food_multiplier;
  NEW.water_consumed := v_water_departure_charge;
  NEW.water_accounted_until := NEW.departed_at;
  NEW.water_consumption_multiplier := v_water_multiplier;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.prepare_ship_food_for_local_flight()
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.process_water_consumption_ticks(p_player_id uuid DEFAULT NULL)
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
  v_water_due numeric(14,8);
  v_water_delta numeric(14,8);
  v_processed integer := 0;
BEGIN
  FOR v_trip IN
    SELECT t.id,t.ship_id,t.water_accounted_until,t.completed_at,t.arrives_at,
           t.food_crew_count,t.water_consumption_multiplier
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.water_accounted_until < LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id = p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    SELECT s.* INTO v_ship FROM public.ships AS s WHERE s.id=v_trip.ship_id FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;
    v_effective_until := LEAST(v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at);
    v_elapsed_seconds := GREATEST(0,EXTRACT(EPOCH FROM (v_effective_until-v_trip.water_accounted_until))::numeric);
    v_water_due := (v_elapsed_seconds / 60 * 1.5 * v_trip.food_crew_count * v_trip.water_consumption_multiplier)::numeric(14,8);
    v_water_delta := LEAST(v_ship.water,GREATEST(0,v_water_due));
    UPDATE public.ships SET water=GREATEST(0,water-v_water_delta) WHERE id=v_ship.id;
    UPDATE public.ship_planetary_travels
    SET water_consumed=water_consumed+v_water_delta,water_accounted_until=v_effective_until
    WHERE id=v_trip.id;
    v_processed := v_processed + 1;
  END LOOP;

  FOR v_trip IN
    SELECT t.id,t.ship_id,t.water_accounted_until,t.completed_at,t.arrives_at,
           t.food_crew_count,t.water_consumption_multiplier
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.water_accounted_until < LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id = p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    SELECT s.* INTO v_ship FROM public.ships AS s WHERE s.id=v_trip.ship_id FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;
    v_effective_until := LEAST(v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at);
    v_elapsed_seconds := GREATEST(0,EXTRACT(EPOCH FROM (v_effective_until-v_trip.water_accounted_until))::numeric);
    v_water_due := (v_elapsed_seconds / 60 * 1.5 * v_trip.food_crew_count * v_trip.water_consumption_multiplier)::numeric(14,8);
    v_water_delta := LEAST(v_ship.water,GREATEST(0,v_water_due));
    UPDATE public.ships SET water=GREATEST(0,water-v_water_delta) WHERE id=v_ship.id;
    UPDATE public.ship_interplanetary_travels
    SET water_consumed=water_consumed+v_water_delta,water_accounted_until=v_effective_until
    WHERE id=v_trip.id;
    v_processed := v_processed + 1;
  END LOOP;
  RETURN v_processed;
END;
$function$;

REVOKE ALL ON FUNCTION private.process_water_consumption_ticks(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.resolve_all_due_food_consumption()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_food_processed integer;
  v_water_processed integer;
BEGIN
  v_food_processed := private.process_food_consumption_ticks(NULL);
  v_water_processed := private.process_water_consumption_ticks(NULL);
  RETURN v_food_processed + v_water_processed;
END;
$function$;

REVOKE ALL ON FUNCTION private.resolve_all_due_food_consumption()
  FROM PUBLIC, anon, authenticated;

DO $water_travel_sync$
DECLARE
  v_definition text;
  v_anchor text := 'PERFORM private.process_food_consumption_ticks(current_player_id);';
BEGIN
  v_definition := pg_get_functiondef('private.start_planetary_travel(smallint)'::regprocedure);
  IF position(v_anchor IN v_definition) = 0 THEN
    RAISE EXCEPTION 'PLANETARY_WATER_SYNC_ANCHOR_NOT_FOUND';
  END IF;
  v_definition := replace(
    v_definition,
    v_anchor,
    v_anchor || E'\n\n  PERFORM private.process_water_consumption_ticks(current_player_id);'
  );
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.start_interplanetary_travel(text)'::regprocedure);
  IF position(v_anchor IN v_definition) = 0 THEN
    RAISE EXCEPTION 'INTERPLANETARY_WATER_SYNC_ANCHOR_NOT_FOUND';
  END IF;
  v_definition := replace(
    v_definition,
    v_anchor,
    v_anchor || E'\n\n  PERFORM private.process_water_consumption_ticks(current_player_id);'
  );
  EXECUTE v_definition;
END;
$water_travel_sync$;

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

  SELECT s.* INTO v_ship FROM public.ships AS s
  WHERE s.player_id=v_user_id LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT COALESCE(sum(c.physical_volume_m3),0) INTO v_occupied_volume
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code=m.module_code
  WHERE m.ship_id=v_ship.id;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'id',m.id,'module_code',c.module_code,'family',c.family,'name',c.name,
      'tier',c.tier,'physical_volume_m3',c.physical_volume_m3,
      'cargo_capacity_m3',c.cargo_capacity_m3,'fuel_capacity',c.fuel_capacity,
      'food_capacity',c.food_capacity,'water_capacity',c.water_capacity,
      'crew_capacity',c.crew_capacity,'accepted_fuel_types',c.accepted_fuel_types,
      'properties',c.properties
    ) ORDER BY c.family,m.installed_at,m.id),'[]'::jsonb)
  INTO v_modules
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code=m.module_code
  WHERE m.ship_id=v_ship.id;

  SELECT COALESCE(sum(i.quantity*g.cargo_volume_m3),0),
         COALESCE(jsonb_agg(jsonb_build_object(
           'good_code',g.code,'name',g.name,'branch',g.branch,
           'functional_type',g.functional_type,'fuel_type',g.fuel_type,
           'fuel_units_per_item',g.fuel_units_per_item,'category',g.category,
           'food_units_per_item',g.food_units_per_item,'water_units_per_item',g.water_units_per_item,
           'quantity',i.quantity,'cargo_volume_m3',g.cargo_volume_m3,
           'total_volume_m3',i.quantity*g.cargo_volume_m3
         ) ORDER BY g.name),'[]'::jsonb)
  INTO v_used_cargo,v_cargo_items
  FROM public.ship_inventory AS i
  JOIN public.goods AS g ON g.code=i.good_code
  WHERE i.ship_id=v_ship.id;

  RETURN jsonb_build_object(
    'physical',jsonb_build_object('hull_volume_m3',v_ship.hull_volume_m3,
      'occupied_volume_m3',v_occupied_volume,'free_volume_m3',v_ship.hull_volume_m3-v_occupied_volume),
    'modules',v_modules,
    'cargo',jsonb_build_object('capacity_m3',v_ship.cargo_capacity_m3,'used_m3',v_used_cargo,
      'free_m3',v_ship.cargo_capacity_m3-v_used_cargo,'items',v_cargo_items),
    'fuel',jsonb_build_object('current',v_ship.fuel,'maximum',v_ship.max_fuel),
    'food',jsonb_build_object('current',v_ship.food,'maximum',v_ship.max_food),
    'water',jsonb_build_object('current',v_ship.water,'maximum',v_ship.max_water)
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_ship_loadout() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_ship_loadout() TO authenticated;

CREATE OR REPLACE FUNCTION private.unpack_ship_water(p_good_code text,p_quantity integer)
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
  v_water_added numeric(14,8);
  v_new_water numeric(14,8);
  v_has_water_tank boolean;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000'; END IF;
  IF p_quantity IS NULL OR p_quantity<=0 OR p_quantity>1000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;
  SELECT s.* INTO v_ship FROM public.ships AS s
  WHERE s.player_id=v_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;
  IF NOT private.market_ship_is_docked(v_ship.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;
  SELECT g.* INTO v_good FROM public.goods AS g
  WHERE g.code=p_good_code AND g.functional_type='water' AND g.water_units_per_item IS NOT NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'GOOD_IS_NOT_WATER' USING ERRCODE = '22023'; END IF;
  SELECT EXISTS (
    SELECT 1 FROM public.ship_modules AS m
    JOIN public.ship_module_catalog AS c ON c.module_code=m.module_code
    WHERE m.ship_id=v_ship.id AND c.family='water_tank'
  ) INTO v_has_water_tank;
  IF NOT v_has_water_tank THEN RAISE EXCEPTION 'WATER_TANK_NOT_INSTALLED' USING ERRCODE = '55000'; END IF;
  SELECT i.quantity INTO v_inventory_quantity FROM public.ship_inventory AS i
  WHERE i.ship_id=v_ship.id AND i.good_code=v_good.code FOR UPDATE;
  IF NOT FOUND OR v_inventory_quantity<p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;
  v_water_added := p_quantity*v_good.water_units_per_item;
  v_new_water := v_ship.water+v_water_added;
  IF v_new_water>v_ship.max_water THEN
    RAISE EXCEPTION 'INSUFFICIENT_WATER_TANK_CAPACITY' USING ERRCODE = '23514';
  END IF;
  IF v_inventory_quantity=p_quantity THEN
    DELETE FROM public.ship_inventory WHERE ship_id=v_ship.id AND good_code=v_good.code;
  ELSE
    UPDATE public.ship_inventory SET quantity=quantity-p_quantity,updated_at=clock_timestamp()
    WHERE ship_id=v_ship.id AND good_code=v_good.code;
  END IF;
  UPDATE public.ships SET water=v_new_water WHERE id=v_ship.id;
  RETURN jsonb_build_object('good_code',v_good.code,'quantity_consumed',p_quantity,
    'water_added',v_water_added,'water',v_new_water,'max_water',v_ship.max_water,
    'inventory_quantity',v_inventory_quantity-p_quantity);
END;
$function$;

REVOKE ALL ON FUNCTION private.unpack_ship_water(text,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.unpack_ship_water(text,integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.unpack_ship_water(p_good_code text,p_quantity integer)
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.unpack_ship_water(p_good_code,p_quantity);
$function$;

REVOKE ALL ON FUNCTION public.unpack_ship_water(text,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.unpack_ship_water(text,integer) TO authenticated;

DO $reseed_missions$
DECLARE
  v_system record;
  v_index integer;
BEGIN
  DELETE FROM public.planetary_demand_missions WHERE status='available';
  FOR v_system IN SELECT s.x,s.y,s.z FROM public.systems AS s ORDER BY s.x,s.y,s.z
  LOOP
    FOR v_index IN 1..10 LOOP
      PERFORM private.create_planetary_demand_mission(v_system.x,v_system.y,v_system.z);
    END LOOP;
  END LOOP;
END;
$reseed_missions$;
