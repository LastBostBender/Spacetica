-- Keep module-upgrade ownership attached to one physical module instance
-- while that instance moves between installed and packaged storage.
CREATE OR REPLACE FUNCTION private.enforce_module_upgrade_instance_integrity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_ids uuid[] := ARRAY[]::uuid[];
  v_id uuid;
  v_locations integer;
  v_upgrade_count integer;
  v_ship_id uuid;
  v_module_ship_id uuid;
  v_module_code text;
  v_family text;
  v_generation smallint;
  v_max_upgrades integer;
BEGIN
  IF TG_TABLE_NAME = 'ship_module_upgrades' THEN
    IF TG_OP <> 'INSERT' THEN
      v_ids := array_append(v_ids, OLD.module_instance_id);
    END IF;
    IF TG_OP <> 'DELETE' THEN
      v_ids := array_append(v_ids, NEW.module_instance_id);
    END IF;
  ELSE
    IF TG_OP <> 'INSERT' THEN
      v_ids := array_append(v_ids, OLD.id);
    END IF;
    IF TG_OP <> 'DELETE' THEN
      v_ids := array_append(v_ids, NEW.id);
    END IF;
  END IF;

  FOREACH v_id IN ARRAY v_ids LOOP
    IF v_id IS NULL THEN
      CONTINUE;
    END IF;

    SELECT
      (SELECT count(*) FROM public.ship_modules m WHERE m.id = v_id)
      +
      (SELECT count(*) FROM public.ship_module_inventory i WHERE i.id = v_id)
    INTO v_locations;

    IF v_locations > 1 THEN
      RAISE EXCEPTION 'MODULE_INSTANCE_DUPLICATE_LOCATION'
        USING ERRCODE = '23514',
              DETAIL = 'A physical module instance must be either installed or packaged, never both.';
    END IF;

    SELECT count(*)::integer
    INTO v_upgrade_count
    FROM private.ship_module_upgrades u
    WHERE u.module_instance_id = v_id;

    IF v_upgrade_count = 0 THEN
      CONTINUE;
    END IF;

    IF v_locations <> 1 THEN
      RAISE EXCEPTION 'MODULE_UPGRADE_INSTANCE_ORPHANED'
        USING ERRCODE = '23503',
              DETAIL = 'An upgraded physical module must exist in exactly one module location.';
    END IF;

    SELECT module_row.ship_id, module_row.module_code, catalog.family, catalog.generation, catalog.max_upgrades
    INTO v_module_ship_id, v_module_code, v_family, v_generation, v_max_upgrades
    FROM (
      SELECT m.ship_id, m.module_code
      FROM public.ship_modules m
      WHERE m.id = v_id
      UNION ALL
      SELECT i.ship_id, i.module_code
      FROM public.ship_module_inventory i
      WHERE i.id = v_id
    ) AS module_row
    JOIN public.ship_module_catalog catalog
      ON catalog.module_code = module_row.module_code;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'MODULE_UPGRADE_INSTANCE_CATALOG_MISSING'
        USING ERRCODE = '23503';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM private.ship_module_upgrades u
      WHERE u.module_instance_id = v_id
        AND u.ship_id <> v_module_ship_id
    ) THEN
      RAISE EXCEPTION 'MODULE_UPGRADE_SHIP_MISMATCH'
        USING ERRCODE = '23514';
    END IF;

    IF v_upgrade_count > COALESCE(v_max_upgrades, 0) THEN
      RAISE EXCEPTION 'MODULE_UPGRADE_CAPACITY_INTEGRITY_VIOLATION'
        USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM private.ship_module_upgrades u
      JOIN private.ship_module_upgrade_catalog upgrade_catalog
        ON upgrade_catalog.good_code = u.upgrade_code
      JOIN public.goods good
        ON good.code = upgrade_catalog.good_code
      WHERE u.module_instance_id = v_id
        AND (
          upgrade_catalog.compatible_family <> v_family
          OR upgrade_catalog.compatible_generation <> v_generation
          OR good.functional_type <> 'module_upgrade'
          OR good.physical_state <> 'discrete'
          OR good.quantity_unit <> 'unit'
        )
    ) THEN
      RAISE EXCEPTION 'MODULE_UPGRADE_COMPATIBILITY_INTEGRITY_VIOLATION'
        USING ERRCODE = '23514';
    END IF;
  END LOOP;

  RETURN NULL;
END;
$function$;

REVOKE ALL ON FUNCTION private.enforce_module_upgrade_instance_integrity()
FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS ship_modules_upgrade_instance_integrity
ON public.ship_modules;
CREATE CONSTRAINT TRIGGER ship_modules_upgrade_instance_integrity
AFTER INSERT OR UPDATE OR DELETE ON public.ship_modules
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
EXECUTE FUNCTION private.enforce_module_upgrade_instance_integrity();

DROP TRIGGER IF EXISTS ship_module_inventory_upgrade_instance_integrity
ON public.ship_module_inventory;
CREATE CONSTRAINT TRIGGER ship_module_inventory_upgrade_instance_integrity
AFTER INSERT OR UPDATE OR DELETE ON public.ship_module_inventory
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
EXECUTE FUNCTION private.enforce_module_upgrade_instance_integrity();

DROP TRIGGER IF EXISTS ship_module_upgrades_instance_integrity
ON private.ship_module_upgrades;
CREATE CONSTRAINT TRIGGER ship_module_upgrades_instance_integrity
AFTER INSERT OR UPDATE OR DELETE ON private.ship_module_upgrades
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
EXECUTE FUNCTION private.enforce_module_upgrade_instance_integrity();

-- Do not advertise catalog entries that have ceased to be valid upgrade goods.
CREATE OR REPLACE FUNCTION private.get_available_module_upgrades_json(
  p_ship_id uuid,
  p_family text,
  p_generation smallint
)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path TO ''
AS $function$
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'good_code', catalog.good_code,
        'name', good.name,
        'description', catalog.description,
        'effects', catalog.effects,
        'available_quantity', inventory.quantity
      )
      ORDER BY good.name, catalog.good_code
    ),
    '[]'::jsonb
  )
  FROM private.ship_module_upgrade_catalog catalog
  JOIN public.goods good
    ON good.code = catalog.good_code
   AND good.functional_type = 'module_upgrade'
   AND good.physical_state = 'discrete'
   AND good.quantity_unit = 'unit'
  JOIN public.ship_inventory inventory
    ON inventory.ship_id = p_ship_id
   AND inventory.good_code = catalog.good_code
   AND inventory.quantity >= 1
  WHERE catalog.compatible_family = p_family
    AND catalog.compatible_generation = p_generation;
$function$;

REVOKE ALL ON FUNCTION private.get_available_module_upgrades_json(uuid, text, smallint)
FROM PUBLIC, anon, authenticated;

DO $validation$
DECLARE
  v_invalid_count integer;
BEGIN
  SELECT count(*)::integer
  INTO v_invalid_count
  FROM private.ship_module_upgrades u
  LEFT JOIN public.ship_modules m
    ON m.id = u.module_instance_id
   AND m.ship_id = u.ship_id
  LEFT JOIN public.ship_module_inventory i
    ON i.id = u.module_instance_id
   AND i.ship_id = u.ship_id
  WHERE (m.id IS NULL AND i.id IS NULL)
     OR (m.id IS NOT NULL AND i.id IS NOT NULL);

  IF v_invalid_count <> 0 THEN
    RAISE EXCEPTION 'EXISTING_MODULE_UPGRADE_INSTANCE_INTEGRITY_FAILURE:%', v_invalid_count;
  END IF;
END;
$validation$;
