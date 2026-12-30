CREATE OR REPLACE FUNCTION private.remove_ship_module(p_module_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  s public.ships%ROWTYPE;
  installed public.ship_modules%ROWTYPE;
  c public.ship_module_catalog%ROWTYPE;
  family_count integer := 0;
  used_before numeric(16,9) := 0;
  used_after numeric(16,9) := 0;
  next_cargo numeric(16,9) := 0;
  next_fuel integer;
  next_food integer;
  next_water integer;
  occupied_after numeric(12,2) := 0;
  is_last_cargo_bay boolean := false;
  v_mdas_probe_volume numeric(16,9) := 0;
  v_mdas_probe_quantity integer := 0;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT *
  INTO s
  FROM public.ships
  WHERE player_id = uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT *
  INTO installed
  FROM public.ship_modules
  WHERE id = p_module_id
    AND ship_id = s.id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INSTALLED_MODULE_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO c
  FROM public.ship_module_catalog
  WHERE module_code = installed.module_code
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MODULE_NOT_AVAILABLE' USING ERRCODE = 'P0002';
  END IF;

  SELECT COUNT(*)::integer
  INTO family_count
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND catalog.family = c.family;

  IF c.family NOT IN ('cargo_bay', 'liquid_tank', 'mdas')
    AND family_count <= 1
  THEN
    RAISE EXCEPTION 'MODULE_FAMILY_REQUIRED'
      USING ERRCODE = '23514';
  END IF;

  IF c.family = 'liquid_tank' AND EXISTS (
    SELECT 1
    FROM private.ship_liquid_tank_contents AS contents
    WHERE contents.ship_module_id = installed.id
  ) THEN
    RAISE EXCEPTION 'MODULE_RESOURCE_CAPACITY_IN_USE' USING ERRCODE = '23514';
  END IF;

  IF c.family = 'mdas' THEN
    SELECT COALESCE(SUM(g.cargo_volume_m3), 0), COUNT(*)::integer
    INTO v_mdas_probe_volume, v_mdas_probe_quantity
    FROM public.ship_mdas_probe_slots AS slots
    JOIN public.goods AS g ON g.code = slots.probe_code
    WHERE slots.module_id = installed.id;
  END IF;

  used_before := private.ship_used_cargo_volume(s.id);
  is_last_cargo_bay := c.family = 'cargo_bay' AND family_count = 1;

  IF is_last_cargo_bay THEN
    IF used_before > 0 THEN
      RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
    END IF;
    used_after := 0;
  ELSE
    used_after := used_before + c.packaged_volume_m3 + v_mdas_probe_volume;
  END IF;

  SELECT COALESCE(SUM(catalog.cargo_capacity_m3), 0)
  INTO next_cargo
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  IF used_after > next_cargo THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;

  SELECT
    GREATEST(1, COALESCE(SUM(catalog.fuel_capacity), 0))::integer,
    GREATEST(1, COALESCE(SUM(catalog.food_capacity), 0))::integer,
    GREATEST(1, COALESCE(SUM(catalog.water_capacity), 0))::integer
  INTO next_fuel, next_food, next_water
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  IF s.fuel > next_fuel OR s.food > next_food OR s.water > next_water THEN
    RAISE EXCEPTION 'MODULE_RESOURCE_CAPACITY_IN_USE' USING ERRCODE = '23514';
  END IF;

  SELECT COALESCE(SUM(catalog.physical_volume_m3), 0)
  INTO occupied_after
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  IF c.family = 'mdas' THEN
    INSERT INTO public.ship_probe_inventory (
      ship_id, probe_code, quantity, updated_at
    )
    SELECT
      s.id,
      slots.probe_code,
      COUNT(*)::integer,
      clock_timestamp()
    FROM public.ship_mdas_probe_slots AS slots
    WHERE slots.module_id = installed.id
    GROUP BY slots.probe_code
    ON CONFLICT (ship_id, probe_code)
    DO UPDATE SET
      quantity = public.ship_probe_inventory.quantity + EXCLUDED.quantity,
      updated_at = EXCLUDED.updated_at;
  END IF;

  INSERT INTO public.ship_module_inventory (id, ship_id, module_code)
  VALUES (installed.id, s.id, installed.module_code);

  DELETE FROM public.ship_modules
  WHERE id = installed.id
    AND ship_id = s.id;

  SELECT *
  INTO s
  FROM public.ships
  WHERE id = s.id;

  RETURN jsonb_build_object(
    'module_id', installed.id,
    'module_code', c.module_code,
    'module_name', c.name,
    'packaged_volume_m3', CASE WHEN is_last_cargo_bay THEN 0 ELSE c.packaged_volume_m3 END,
    'used_cargo_m3', used_after,
    'cargo_capacity_m3', next_cargo,
    'free_cargo_m3', next_cargo - used_after,
    'occupied_module_volume_m3', occupied_after,
    'hull_volume_m3', s.hull_volume_m3,
    'free_module_volume_m3', s.hull_volume_m3 - occupied_after,
    'recovery_cargo_bay', is_last_cargo_bay,
    'probes_returned_to_storage', CASE WHEN c.family = 'mdas' THEN v_mdas_probe_quantity ELSE 0 END,
    'probe_cargo_volume_returned_m3', CASE WHEN c.family = 'mdas' THEN v_mdas_probe_volume ELSE 0 END
  );
END;
$function$


NOTIFY pgrst, 'reload schema';
