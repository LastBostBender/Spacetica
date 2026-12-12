ALTER TABLE public.ships
  ADD COLUMN hull_volume_m3 numeric(8,2) NOT NULL DEFAULT 50
  CHECK (hull_volume_m3 > 0);

ALTER TABLE public.goods
  ADD COLUMN functional_type text NOT NULL DEFAULT 'commodity'
    CHECK (functional_type = btrim(functional_type) AND functional_type <> ''),
  ADD COLUMN fuel_type text,
  ADD COLUMN fuel_units_per_item numeric(10,2),
  ADD CONSTRAINT goods_fuel_metadata_valid CHECK (
    (
      functional_type = 'fuel'
      AND fuel_type IS NOT NULL
      AND btrim(fuel_type) <> ''
      AND fuel_units_per_item > 0
    )
    OR (
      functional_type <> 'fuel'
      AND fuel_type IS NULL
      AND fuel_units_per_item IS NULL
    )
  );

UPDATE public.goods
SET functional_type = 'fuel',
    fuel_type = 'petreoro',
    fuel_units_per_item = 10
WHERE code = 'petreoro';

CREATE TABLE public.ship_module_catalog (
  module_code text PRIMARY KEY,
  family text NOT NULL CHECK (family = btrim(family) AND family <> ''),
  name text NOT NULL CHECK (btrim(name) <> ''),
  description text NOT NULL DEFAULT '',
  tier text NOT NULL DEFAULT 'basic' CHECK (tier = btrim(tier) AND tier <> ''),
  physical_volume_m3 numeric(8,2) NOT NULL CHECK (physical_volume_m3 > 0),
  cargo_capacity_m3 numeric(8,2) NOT NULL DEFAULT 0 CHECK (cargo_capacity_m3 >= 0),
  fuel_capacity smallint NOT NULL DEFAULT 0 CHECK (fuel_capacity >= 0),
  food_capacity smallint NOT NULL DEFAULT 0 CHECK (food_capacity >= 0),
  crew_capacity smallint NOT NULL DEFAULT 0 CHECK (crew_capacity >= 0),
  accepted_fuel_types text[] NOT NULL DEFAULT ARRAY[]::text[],
  properties jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

INSERT INTO public.ship_module_catalog (
  module_code, family, name, description, tier, physical_volume_m3,
  cargo_capacity_m3, fuel_capacity, food_capacity, crew_capacity,
  accepted_fuel_types, properties
)
VALUES
  ('cabin_basic', 'cabin', 'Cabina', 'Puesto de mando y control de la nave.', 'basic', 6, 0, 0, 0, 0, '{}', '{}'),
  ('engine_basic', 'engine', 'Motor básico', 'Propulsor inicial compatible con Petreoro.', 'basic', 8, 0, 100, 0, 0, ARRAY['petreoro']::text[], '{"fuel_per_distance":5}'::jsonb),
  ('room_basic', 'room', 'Habitación', 'Alojamiento para dos tripulantes.', 'basic', 3, 0, 0, 0, 2, '{}', '{}'),
  ('bathroom_basic', 'bathroom', 'Baño', 'Módulo sanitario básico.', 'basic', 1, 0, 0, 0, 0, '{}', '{}'),
  ('cleaning_basic', 'cleaning', 'Limpieza', 'Sistema básico de higiene y mantenimiento interior.', 'basic', 1, 0, 0, 0, 0, '{}', '{}'),
  ('vending_basic', 'vending', 'Expendedora', 'Almacena y distribuye alimentos para la tripulación.', 'basic', 2, 0, 0, 100, 0, '{}', '{}'),
  ('seats_basic', 'seats', 'Asientos', 'Asientos interiores para la tripulación.', 'basic', 2, 0, 0, 0, 0, '{}', '{}'),
  ('cargo_bay_basic', 'cargo_bay', 'Bodega básica', 'Almacenamiento de mercancías con ratio de 3:1.', 'basic', 5, 15, 0, 0, 0, '{}', '{"cargo_ratio":3}'::jsonb);

CREATE TABLE public.ship_modules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  module_code text NOT NULL REFERENCES public.ship_module_catalog(module_code) ON DELETE RESTRICT,
  installed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX ship_modules_ship_id_idx ON public.ship_modules(ship_id);

ALTER TABLE public.ship_module_catalog ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ship_modules ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Authenticated players can read the module catalog"
  ON public.ship_module_catalog
  FOR SELECT
  TO authenticated
  USING (true);

CREATE POLICY "Players can read their own installed modules"
  ON public.ship_modules
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.ships AS s
      WHERE s.id = ship_id
        AND s.player_id = (SELECT auth.uid())
    )
  );

GRANT SELECT ON public.ship_module_catalog, public.ship_modules TO authenticated;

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
BEGIN
  IF TG_OP = 'DELETE' THEN
    target_ship_id := OLD.ship_id;
  ELSE
    target_ship_id := NEW.ship_id;
  END IF;

  SELECT
    COALESCE(sum(c.cargo_capacity_m3), 0),
    COALESCE(sum(c.fuel_capacity), 0),
    COALESCE(sum(c.food_capacity), 0)
  INTO cargo_capacity, fuel_capacity, food_capacity
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = target_ship_id;

  UPDATE public.ships AS s
  SET cargo_capacity_m3 = cargo_capacity,
      max_fuel = GREATEST(1, fuel_capacity)::smallint,
      fuel = LEAST(s.fuel, GREATEST(1, fuel_capacity)),
      max_food = GREATEST(1, food_capacity)::smallint,
      food = LEAST(s.food, GREATEST(1, food_capacity))
  WHERE s.id = target_ship_id;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.refresh_ship_module_outputs() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER ship_modules_refresh_outputs
AFTER INSERT OR UPDATE OR DELETE ON public.ship_modules
FOR EACH ROW
EXECUTE FUNCTION private.refresh_ship_module_outputs();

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
    (NEW.id, 'seats_basic'),
    (NEW.id, 'cargo_bay_basic');

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.seed_default_ship_modules() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER ships_seed_default_modules
AFTER INSERT ON public.ships
FOR EACH ROW
EXECUTE FUNCTION private.seed_default_ship_modules();

INSERT INTO public.ship_modules (ship_id, module_code)
SELECT s.id, modules.module_code
FROM public.ships AS s
CROSS JOIN (
  VALUES
    ('cabin_basic'),
    ('engine_basic'),
    ('room_basic'),
    ('bathroom_basic'),
    ('cleaning_basic'),
    ('vending_basic'),
    ('seats_basic'),
    ('cargo_bay_basic')
) AS modules(module_code);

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

CREATE OR REPLACE FUNCTION private.unpack_ship_fuel(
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
  )
  INTO v_compatible;

  IF NOT v_compatible THEN
    RAISE EXCEPTION 'FUEL_NOT_COMPATIBLE_WITH_ENGINE' USING ERRCODE = '55000';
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

  v_fuel_added := p_quantity * v_good.fuel_units_per_item;
  v_new_fuel := v_ship.fuel + v_fuel_added;

  IF v_new_fuel > v_ship.max_fuel THEN
    RAISE EXCEPTION 'INSUFFICIENT_ENGINE_FUEL_CAPACITY' USING ERRCODE = '23514';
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
  SET fuel = v_new_fuel
  WHERE id = v_ship.id;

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

REVOKE ALL ON FUNCTION private.unpack_ship_fuel(text, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.unpack_ship_fuel(text, integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.unpack_ship_fuel(
  p_good_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.unpack_ship_fuel(p_good_code, p_quantity);
$function$;

REVOKE ALL ON FUNCTION public.unpack_ship_fuel(text, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.unpack_ship_fuel(text, integer) TO authenticated;
