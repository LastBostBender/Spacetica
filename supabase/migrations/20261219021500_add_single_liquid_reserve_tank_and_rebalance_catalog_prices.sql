
-- New price basis: valuation is assigned independently of previous in-game references.
-- Bulk goods are priced by physical volume and processing/energy premiums.
-- Ammo is excluded until its 100-projectile package definition is finalized.

UPDATE public.goods
SET reference_price_credits = CASE code
  WHEN 'water' THEN 10
  WHEN 'petreoro' THEN 40
  WHEN 'copper_ore' THEN 8
  WHEN 'freeze_dried_protein' THEN 30
  WHEN 'synthetic_pizza' THEN 120
  WHEN 'analysis_probe' THEN 30000
  ELSE reference_price_credits
END
WHERE code IN (
  'water','petreoro','copper_ore',
  'freeze_dried_protein','synthetic_pizza','analysis_probe'
);

-- Preserve accepted contracts as agreed terms; reprice only contracts that have
-- not yet been accepted. Future contracts use the same reference-price formula.
UPDATE public.planetary_demand_missions AS m
SET reward_credits = LEAST(
  9223372036854775807::numeric,
  round(g.reference_price_credits::numeric * m.quantity::numeric * 1.50)
)::bigint
FROM public.goods AS g
WHERE g.code = m.good_code
  AND m.status = 'available';

-- A separate tank module stores reserve liquid. Its physical envelope includes
-- tank wall, fittings, and expansion space; 250 L is usable capacity.
ALTER TABLE public.ship_module_catalog
  ADD COLUMN liquid_capacity_l numeric(10,3) NOT NULL DEFAULT 0,
  ADD CONSTRAINT ship_module_catalog_liquid_capacity_nonnegative
    CHECK (liquid_capacity_l >= 0);

UPDATE public.ship_module_catalog
SET reference_price_credits = CASE module_code
  WHEN 'bathroom_basic' THEN 7500
  WHEN 'cabin_basic' THEN 60000
  WHEN 'cargo_bay_basic' THEN 35000
  WHEN 'cleaning_basic' THEN 6000
  WHEN 'engine_basic' THEN 120000
  WHEN 'room_basic' THEN 28000
  WHEN 'vending_basic' THEN 22000
  WHEN 'water_tank_basic' THEN 12000
  ELSE reference_price_credits
END;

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
  crew_capacity,
  accepted_fuel_types,
  properties,
  water_capacity,
  reference_price_credits,
  generation,
  liquid_capacity_l
)
VALUES (
  'liquid_tank_basic',
  'liquid_tank',
  'Tanque de reserva básico',
  'Depósito auxiliar para almacenar un único tipo de líquido. El contenido permanece identificado y no se puede mezclar.',
  'basic',
  0.35,
  0.12,
  0,
  0,
  0,
  0,
  ARRAY[]::text[],
  '{"single_liquid_type":true,"usable_capacity_l":250,"expansion_space_included":true}'::jsonb,
  0,
  18000,
  1,
  250
)
ON CONFLICT (module_code) DO UPDATE
SET family = EXCLUDED.family,
    name = EXCLUDED.name,
    description = EXCLUDED.description,
    tier = EXCLUDED.tier,
    physical_volume_m3 = EXCLUDED.physical_volume_m3,
    packaged_volume_m3 = EXCLUDED.packaged_volume_m3,
    cargo_capacity_m3 = EXCLUDED.cargo_capacity_m3,
    fuel_capacity = EXCLUDED.fuel_capacity,
    food_capacity = EXCLUDED.food_capacity,
    water_capacity = EXCLUDED.water_capacity,
    accepted_fuel_types = EXCLUDED.accepted_fuel_types,
    properties = EXCLUDED.properties,
    reference_price_credits = EXCLUDED.reference_price_credits,
    generation = EXCLUDED.generation,
    liquid_capacity_l = EXCLUDED.liquid_capacity_l;

CREATE TABLE private.ship_liquid_tank_contents (
  ship_module_id uuid PRIMARY KEY
    REFERENCES public.ship_modules(id) ON DELETE CASCADE,
  good_code text NOT NULL
    REFERENCES public.goods(code) ON DELETE RESTRICT,
  quantity_l numeric(14,6) NOT NULL CHECK (quantity_l > 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE private.ship_liquid_tank_contents ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.ship_liquid_tank_contents FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.store_ship_liquid_tank(
  p_module_id uuid,
  p_good_code text,
  p_quantity numeric
)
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
  v_capacity numeric(10,3);
  v_inventory_quantity numeric(14,6);
  v_existing private.ship_liquid_tank_contents%ROWTYPE;
  v_new_quantity numeric(14,6);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 1000000
     OR p_quantity <> round(p_quantity, 3) THEN
    RAISE EXCEPTION 'INVALID_LIQUID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);
  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error', v_preparation.error_code);
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE id = v_preparation.ship_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT c.liquid_capacity_l
  INTO v_capacity
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.id = p_module_id
    AND m.ship_id = v_ship.id
    AND c.family = 'liquid_tank'
  FOR UPDATE OF m;
  IF NOT FOUND OR v_capacity <= 0 THEN
    RAISE EXCEPTION 'LIQUID_TANK_NOT_INSTALLED' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_good
  FROM public.goods
  WHERE code = p_good_code
    AND physical_state = 'liquid'
    AND quantity_unit = 'L';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_IS_NOT_A_LIQUID' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_existing
  FROM private.ship_liquid_tank_contents
  WHERE ship_module_id = p_module_id
  FOR UPDATE;

  IF FOUND AND v_existing.good_code <> v_good.code THEN
    RAISE EXCEPTION 'TANK_CONTAINS_DIFFERENT_LIQUID' USING ERRCODE = '23514';
  END IF;

  v_new_quantity := COALESCE(v_existing.quantity_l, 0) + p_quantity;
  IF v_new_quantity > v_capacity THEN
    RAISE EXCEPTION 'INSUFFICIENT_LIQUID_TANK_CAPACITY' USING ERRCODE = '23514';
  END IF;

  SELECT i.quantity INTO v_inventory_quantity
  FROM public.ship_inventory AS i
  WHERE i.ship_id = v_ship.id
    AND i.good_code = v_good.code
  FOR UPDATE;
  IF NOT FOUND OR v_inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE = '23514';
  END IF;

  IF v_inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory
    WHERE ship_id = v_ship.id AND good_code = v_good.code;
  ELSE
    UPDATE public.ship_inventory
    SET quantity = quantity - p_quantity,
        updated_at = clock_timestamp()
    WHERE ship_id = v_ship.id AND good_code = v_good.code;
  END IF;

  INSERT INTO private.ship_liquid_tank_contents(ship_module_id,good_code,quantity_l)
  VALUES (p_module_id,v_good.code,v_new_quantity)
  ON CONFLICT (ship_module_id) DO UPDATE
  SET quantity_l = EXCLUDED.quantity_l,
      updated_at = clock_timestamp();

  RETURN jsonb_build_object(
    'tank_module_id',p_module_id,
    'good_code',v_good.code,
    'quantity_stored_l',p_quantity,
    'tank_quantity_l',v_new_quantity,
    'capacity_l',v_capacity,
    'inventory_quantity',v_inventory_quantity-p_quantity
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.store_ship_liquid_tank(uuid,text,numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.store_ship_liquid_tank(uuid,text,numeric) TO authenticated;

CREATE OR REPLACE FUNCTION private.transfer_liquid_tank_to_engine(
  p_module_id uuid,
  p_quantity numeric
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_module public.ship_module_catalog%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_tank private.ship_liquid_tank_contents%ROWTYPE;
  v_new_fuel numeric(14,8);
  v_fuel_added numeric(14,8);
  v_compatible boolean;
  v_remaining numeric(14,6);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 1000000
     OR p_quantity <> round(p_quantity, 3) THEN
    RAISE EXCEPTION 'INVALID_LIQUID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);
  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error', v_preparation.error_code);
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE id = v_preparation.ship_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT c.* INTO v_module
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.id = p_module_id
    AND m.ship_id = v_ship.id
    AND c.family = 'liquid_tank'
  FOR UPDATE OF m;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'LIQUID_TANK_NOT_INSTALLED' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_tank
  FROM private.ship_liquid_tank_contents
  WHERE ship_module_id = p_module_id
  FOR UPDATE;
  IF NOT FOUND OR v_tank.quantity_l < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_TANK_LIQUID' USING ERRCODE = '23514';
  END IF;

  SELECT * INTO v_good
  FROM public.goods
  WHERE code = v_tank.good_code
    AND physical_state = 'liquid'
    AND quantity_unit = 'L'
    AND functional_type = 'fuel';
  IF NOT FOUND OR v_good.fuel_type IS NULL THEN
    RAISE EXCEPTION 'TANK_CONTENT_IS_NOT_FUEL' USING ERRCODE = '22023';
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

  v_fuel_added := p_quantity * v_good.fuel_units_per_item;
  v_new_fuel := v_ship.fuel + v_fuel_added;
  IF v_new_fuel > v_ship.max_fuel THEN
    RAISE EXCEPTION 'INSUFFICIENT_ENGINE_FUEL_CAPACITY' USING ERRCODE = '23514';
  END IF;

  v_remaining := v_tank.quantity_l - p_quantity;
  IF v_remaining = 0 THEN
    DELETE FROM private.ship_liquid_tank_contents WHERE ship_module_id = p_module_id;
  ELSE
    UPDATE private.ship_liquid_tank_contents
    SET quantity_l = v_remaining, updated_at = clock_timestamp()
    WHERE ship_module_id = p_module_id;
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
      v_preparation.trip_id,v_preparation.travel_type
    );
  END IF;

  RETURN jsonb_build_object(
    'tank_module_id',p_module_id,
    'good_code',v_good.code,
    'quantity_transferred_l',p_quantity,
    'fuel_added_l',v_fuel_added,
    'tank_quantity_l',v_remaining,
    'fuel',v_new_fuel,
    'max_fuel',v_ship.max_fuel
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.transfer_liquid_tank_to_engine(uuid,numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.transfer_liquid_tank_to_engine(uuid,numeric) TO authenticated;

CREATE OR REPLACE FUNCTION private.transfer_liquid_tank_to_water(
  p_module_id uuid,
  p_quantity numeric
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_module public.ship_module_catalog%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_tank private.ship_liquid_tank_contents%ROWTYPE;
  v_water_added numeric(14,8);
  v_new_water numeric(14,8);
  v_remaining numeric(14,6);
  v_has_water_tank boolean;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 1000000
     OR p_quantity <> round(p_quantity, 3) THEN
    RAISE EXCEPTION 'INVALID_LIQUID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);
  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error', v_preparation.error_code);
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE id = v_preparation.ship_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT c.* INTO v_module
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.id = p_module_id
    AND m.ship_id = v_ship.id
    AND c.family = 'liquid_tank'
  FOR UPDATE OF m;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'LIQUID_TANK_NOT_INSTALLED' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_tank
  FROM private.ship_liquid_tank_contents
  WHERE ship_module_id = p_module_id
  FOR UPDATE;
  IF NOT FOUND OR v_tank.quantity_l < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_TANK_LIQUID' USING ERRCODE = '23514';
  END IF;

  SELECT * INTO v_good
  FROM public.goods
  WHERE code = v_tank.good_code
    AND physical_state = 'liquid'
    AND quantity_unit = 'L'
    AND functional_type = 'water'
    AND water_units_per_item IS NOT NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'TANK_CONTENT_IS_NOT_WATER' USING ERRCODE = '22023';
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

  v_water_added := p_quantity * v_good.water_units_per_item;
  v_new_water := v_ship.water + v_water_added;
  IF v_new_water > v_ship.max_water THEN
    RAISE EXCEPTION 'INSUFFICIENT_WATER_TANK_CAPACITY' USING ERRCODE = '23514';
  END IF;

  v_remaining := v_tank.quantity_l - p_quantity;
  IF v_remaining = 0 THEN
    DELETE FROM private.ship_liquid_tank_contents WHERE ship_module_id = p_module_id;
  ELSE
    UPDATE private.ship_liquid_tank_contents
    SET quantity_l = v_remaining, updated_at = clock_timestamp()
    WHERE ship_module_id = p_module_id;
  END IF;

  UPDATE public.ships SET water = v_new_water WHERE id = v_ship.id;
  IF v_preparation.trip_id IS NOT NULL THEN
    PERFORM private.schedule_local_consumables_event(
      v_preparation.trip_id,v_preparation.travel_type
    );
  END IF;

  RETURN jsonb_build_object(
    'tank_module_id',p_module_id,
    'good_code',v_good.code,
    'quantity_transferred_l',p_quantity,
    'water_added_l',v_water_added,
    'tank_quantity_l',v_remaining,
    'water',v_new_water,
    'max_water',v_ship.max_water
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.transfer_liquid_tank_to_water(uuid,numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.transfer_liquid_tank_to_water(uuid,numeric) TO authenticated;

CREATE OR REPLACE FUNCTION public.store_ship_liquid_tank(
  p_module_id uuid,p_good_code text,p_quantity numeric
)
RETURNS jsonb
LANGUAGE sql
SET search_path = ''
AS $function$
  SELECT private.store_ship_liquid_tank(p_module_id,p_good_code,p_quantity);
$function$;
REVOKE ALL ON FUNCTION public.store_ship_liquid_tank(uuid,text,numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.store_ship_liquid_tank(uuid,text,numeric) TO authenticated;

CREATE OR REPLACE FUNCTION public.transfer_liquid_tank_to_engine(
  p_module_id uuid,p_quantity numeric
)
RETURNS jsonb
LANGUAGE sql
SET search_path = ''
AS $function$
  SELECT private.transfer_liquid_tank_to_engine(p_module_id,p_quantity);
$function$;
REVOKE ALL ON FUNCTION public.transfer_liquid_tank_to_engine(uuid,numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.transfer_liquid_tank_to_engine(uuid,numeric) TO authenticated;

CREATE OR REPLACE FUNCTION public.transfer_liquid_tank_to_water(
  p_module_id uuid,p_quantity numeric
)
RETURNS jsonb
LANGUAGE sql
SET search_path = ''
AS $function$
  SELECT private.transfer_liquid_tank_to_water(p_module_id,p_quantity);
$function$;
REVOKE ALL ON FUNCTION public.transfer_liquid_tank_to_water(uuid,numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.transfer_liquid_tank_to_water(uuid,numeric) TO authenticated;

-- A liquid tank is optional and can be removed only after it has been emptied.
DO $module_removal$
DECLARE
  v_definition text;
BEGIN
  v_definition := pg_get_functiondef('private.remove_ship_module(uuid)'::regprocedure);
  v_definition := replace(
    v_definition,
    'IF c.family <> ''cargo_bay'' AND family_count <= 1 THEN',
    'IF c.family NOT IN (''cargo_bay'',''liquid_tank'') AND family_count <= 1 THEN'
  );
  v_definition := replace(
    v_definition,
    '  used_before := private.ship_used_cargo_volume(s.id);',
    $insert$
  IF c.family = 'liquid_tank' AND EXISTS (
    SELECT 1
    FROM private.ship_liquid_tank_contents AS contents
    WHERE contents.ship_module_id = installed.id
  ) THEN
    RAISE EXCEPTION 'MODULE_RESOURCE_CAPACITY_IN_USE' USING ERRCODE = '23514';
  END IF;

  used_before := private.ship_used_cargo_volume(s.id);$insert$
  );
  EXECUTE v_definition;
END;
$module_removal$;

-- Extend the loadout payload with installed tank capacities and their individual contents.
DO $loadout_payload$
DECLARE
  v_definition text;
BEGIN
  v_definition := pg_get_functiondef('public.get_ship_loadout()'::regprocedure);
  v_definition := replace(v_definition,
    '  v_cargo_items jsonb;',
    '  v_cargo_items jsonb;' || E'\n  v_liquid_tanks jsonb;'
  );
  v_definition := replace(v_definition,
    $$'water_capacity', c.water_capacity,$$,
    $$'water_capacity', c.water_capacity,
        'liquid_capacity_l', c.liquid_capacity_l,$$
  );
  v_definition := replace(v_definition,
    '  RETURN jsonb_build_object(',
    $insert$
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id',m.id,
        'module_code',c.module_code,
        'name',c.name,
        'capacity_l',c.liquid_capacity_l,
        'good_code',contents.good_code,
        'good_name',g.name,
        'functional_type',g.functional_type,
        'fuel_type',g.fuel_type,
        'quantity_l',COALESCE(contents.quantity_l,0),
        'free_l',c.liquid_capacity_l-COALESCE(contents.quantity_l,0)
      )
      ORDER BY m.installed_at,m.id
    ),
    '[]'::jsonb
  )
  INTO v_liquid_tanks
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code=m.module_code
  LEFT JOIN private.ship_liquid_tank_contents AS contents
    ON contents.ship_module_id=m.id
  LEFT JOIN public.goods AS g ON g.code=contents.good_code
  WHERE m.ship_id=v_ship.id AND c.family='liquid_tank';

  RETURN jsonb_build_object($insert$
  );
  v_definition := replace(v_definition,
    $$'modules', v_modules,$$,
    $$'modules', v_modules,
    'liquid_tanks', v_liquid_tanks,$$
  );
  EXECUTE v_definition;
END;
$loadout_payload$;

-- Include the reserve tank capacity in the Astillero catalog payload.
DO $workshop_payload$
DECLARE
  v_definition text;
BEGIN
  v_definition := pg_get_functiondef('private.get_planet_workshop()'::regprocedure);
  v_definition := replace(
    v_definition,
    $$'water_capacity', c.water_capacity,$$,
    $$'water_capacity', c.water_capacity,
        'liquid_capacity_l', c.liquid_capacity_l,$$
  );
  EXECUTE v_definition;
END;
$workshop_payload$;

COMMENT ON COLUMN public.ship_module_catalog.liquid_capacity_l IS
  'Usable liquid reserve capacity in litres. Each installed liquid_tank module may contain only one good_code at a time.';

NOTIFY pgrst, 'reload schema';
