CREATE OR REPLACE FUNCTION private.get_ship_module_removal_availability()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_module record;
  v_family_count integer;
  v_used_before numeric(16,9) := 0;
  v_used_after numeric(16,9) := 0;
  v_cargo_capacity_after numeric(16,9) := 0;
  v_fuel_capacity_after integer := 1;
  v_food_capacity_after integer := 1;
  v_water_capacity_after integer := 1;
  v_crew_capacity_after integer := 0;
  v_occupied_crew integer := 1;
  v_mdas_probe_volume numeric(16,9) := 0;
  v_removable_ids uuid[] := ARRAY[]::uuid[];
  v_is_last_cargo_bay boolean;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT *
  INTO v_ship
  FROM public.ships
  WHERE player_id = v_uid
  LIMIT 1;

  IF NOT FOUND OR NOT private.market_ship_is_docked(v_ship.id) THEN
    RETURN jsonb_build_object('removable_module_ids', '[]'::jsonb);
  END IF;

  v_used_before := private.ship_used_cargo_volume(v_ship.id);

  SELECT 1 + COUNT(*)::integer
  INTO v_occupied_crew
  FROM public.crew_members
  WHERE assigned_ship_id = v_ship.id
    AND status = 'onboard';

  FOR v_module IN
    SELECT
      m.id,
      m.module_code,
      c.family,
      c.cargo_capacity_m3,
      c.packaged_volume_m3,
      c.fuel_capacity,
      c.food_capacity,
      c.water_capacity,
      c.crew_capacity
    FROM public.ship_modules AS m
    JOIN public.ship_module_catalog AS c
      ON c.module_code = m.module_code
    WHERE m.ship_id = v_ship.id
    ORDER BY c.family, m.installed_at, m.id
  LOOP
    SELECT COUNT(*)::integer
    INTO v_family_count
    FROM public.ship_modules AS sibling
    JOIN public.ship_module_catalog AS sibling_catalog
      ON sibling_catalog.module_code = sibling.module_code
    WHERE sibling.ship_id = v_ship.id
      AND sibling_catalog.family = v_module.family;

    IF v_module.family NOT IN ('cargo_bay', 'liquid_tank', 'mdas', 'research', 'fabrication')
      AND v_family_count <= 1
    THEN
      CONTINUE;
    END IF;

    IF v_module.family = 'fabrication' AND EXISTS (
      SELECT 1
      FROM private.ship_fabrication_jobs AS jobs
      WHERE jobs.ship_id = v_ship.id
        AND jobs.status = 'processing'
    ) THEN
      CONTINUE;
    END IF;

    IF v_module.family = 'liquid_tank' AND EXISTS (
      SELECT 1
      FROM private.ship_liquid_tank_contents AS contents
      WHERE contents.ship_module_id = v_module.id
    ) THEN
      CONTINUE;
    END IF;

    IF v_module.family = 'mdas' AND EXISTS (
      SELECT 1
      FROM public.ship_mdas_probe_slots AS slots
      JOIN private.ship_probe_instances AS instances
        ON instances.id = slots.probe_instance_id
      WHERE slots.module_id = v_module.id
        AND instances.status = 'deployed'
    ) THEN
      CONTINUE;
    END IF;

    SELECT COALESCE(SUM(g.cargo_volume_m3), 0)
    INTO v_mdas_probe_volume
    FROM public.ship_mdas_probe_slots AS slots
    JOIN public.goods AS g
      ON g.code = slots.probe_code
    WHERE slots.module_id = v_module.id
      AND v_module.family = 'mdas';

    v_is_last_cargo_bay := v_module.family = 'cargo_bay' AND v_family_count = 1;

    IF v_is_last_cargo_bay THEN
      IF v_used_before > 0 THEN
        CONTINUE;
      END IF;
      v_used_after := 0;
    ELSE
      v_used_after := v_used_before
        + v_module.packaged_volume_m3
        + v_mdas_probe_volume;
    END IF;

    SELECT
      GREATEST(0, COALESCE(SUM(c.cargo_capacity_m3), 0)),
      GREATEST(1, COALESCE(SUM(c.fuel_capacity), 0))::integer,
      GREATEST(1, COALESCE(SUM(c.food_capacity), 0))::integer,
      GREATEST(1, COALESCE(SUM(c.water_capacity), 0))::integer,
      GREATEST(0, COALESCE(SUM(c.crew_capacity), 0))::integer
    INTO
      v_cargo_capacity_after,
      v_fuel_capacity_after,
      v_food_capacity_after,
      v_water_capacity_after,
      v_crew_capacity_after
    FROM public.ship_modules AS remaining
    JOIN public.ship_module_catalog AS c
      ON c.module_code = remaining.module_code
    WHERE remaining.ship_id = v_ship.id
      AND remaining.id <> v_module.id;

    IF v_used_after > v_cargo_capacity_after + 0.000001
      OR v_ship.fuel > v_fuel_capacity_after
      OR v_ship.food > v_food_capacity_after
      OR v_ship.water > v_water_capacity_after
      OR (v_module.crew_capacity > 0 AND v_occupied_crew > v_crew_capacity_after)
    THEN
      CONTINUE;
    END IF;

    v_removable_ids := array_append(v_removable_ids, v_module.id);
  END LOOP;

  RETURN jsonb_build_object(
    'removable_module_ids',
    to_jsonb(v_removable_ids)
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.get_ship_module_removal_availability() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.get_ship_module_removal_availability() TO authenticated;

CREATE OR REPLACE FUNCTION public.get_ship_module_removal_availability()
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.get_ship_module_removal_availability();
$function$;

REVOKE ALL ON FUNCTION public.get_ship_module_removal_availability() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_ship_module_removal_availability() TO authenticated;
