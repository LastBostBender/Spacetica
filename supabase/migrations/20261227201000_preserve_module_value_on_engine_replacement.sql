-- Preserve the incoming engine's recorded acquisition value when install_ship_module
-- reuses the primary engine row during an engine-family replacement.
CREATE OR REPLACE FUNCTION private.install_ship_module(p_module_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  s public.ships%ROWTYPE;
  packaged public.ship_module_inventory%ROWTYPE;
  c public.ship_module_catalog%ROWTYPE;
  primary_engine public.ship_modules%ROWTYPE;
  engine_count integer := 0;
  old_engine_physical numeric(12,2) := 0;
  old_engine_packaged numeric(12,2) := 0;
  occupied numeric(12,2) := 0;
  used_cargo numeric(12,2) := 0;
  used_after numeric(12,2) := 0;
  next_cargo numeric(12,2) := 0;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO s
  FROM public.ships
  WHERE player_id = uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT * INTO packaged
  FROM public.ship_module_inventory
  WHERE id = p_module_id
    AND ship_id = s.id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PACKAGED_MODULE_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO c
  FROM public.ship_module_catalog
  WHERE module_code = packaged.module_code
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MODULE_NOT_AVAILABLE' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(SUM(catalog.physical_volume_m3), 0)
  INTO occupied
  FROM public.ship_modules AS installed
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = installed.module_code
  WHERE installed.ship_id = s.id;

  used_cargo := private.ship_used_cargo_volume(s.id);

  IF c.family = 'engine' THEN
    SELECT
      COUNT(*)::integer,
      COALESCE(SUM(catalog.physical_volume_m3), 0),
      COALESCE(SUM(catalog.packaged_volume_m3), 0)
    INTO engine_count, old_engine_physical, old_engine_packaged
    FROM public.ship_modules AS installed
    JOIN public.ship_module_catalog AS catalog
      ON catalog.module_code = installed.module_code
    WHERE installed.ship_id = s.id
      AND catalog.family = 'engine';

    IF s.fuel > c.fuel_capacity THEN
      RAISE EXCEPTION 'INSUFFICIENT_ENGINE_FUEL_CAPACITY'
        USING ERRCODE = '23514';
    END IF;

    IF s.fuel > 0 AND s.fuel_type IS NULL THEN
      RAISE EXCEPTION 'SHIP_FUEL_TYPE_UNKNOWN'
        USING ERRCODE = '23514';
    END IF;

    IF s.fuel > 0 AND NOT (
      s.fuel_type = ANY(COALESCE(c.accepted_fuel_types, ARRAY[]::text[]))
    ) THEN
      RAISE EXCEPTION 'FUEL_NOT_COMPATIBLE_WITH_ENGINE'
        USING ERRCODE = '23514';
    END IF;

    IF occupied - old_engine_physical + c.physical_volume_m3 > s.hull_volume_m3 THEN
      RAISE EXCEPTION 'INSUFFICIENT_HULL_VOLUME' USING ERRCODE = '23514';
    END IF;

    used_after := used_cargo - c.packaged_volume_m3 + old_engine_packaged;
    IF used_after > s.cargo_capacity_m3 THEN
      RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
    END IF;

    IF engine_count > 0 THEN
      SELECT installed.*
      INTO primary_engine
      FROM public.ship_modules AS installed
      JOIN public.ship_module_catalog AS catalog
        ON catalog.module_code = installed.module_code
      WHERE installed.ship_id = s.id
        AND catalog.family = 'engine'
      ORDER BY installed.installed_at, installed.id
      LIMIT 1
      FOR UPDATE OF installed;

      INSERT INTO public.ship_module_inventory (id, ship_id, module_code)
      SELECT installed.id, installed.ship_id, installed.module_code
      FROM public.ship_modules AS installed
      JOIN public.ship_module_catalog AS catalog
        ON catalog.module_code = installed.module_code
      WHERE installed.ship_id = s.id
        AND catalog.family = 'engine';

      DELETE FROM public.ship_modules AS installed
      USING public.ship_module_catalog AS catalog
      WHERE installed.ship_id = s.id
        AND catalog.module_code = installed.module_code
        AND catalog.family = 'engine'
        AND installed.id <> primary_engine.id;

      UPDATE public.ship_modules
      SET id = packaged.id,
          module_code = packaged.module_code,
          installed_at = clock_timestamp(),
          acquisition_price_credits = packaged.acquisition_price_credits,
          upgrade_acquisition_price_credits = packaged.upgrade_acquisition_price_credits
      WHERE id = primary_engine.id
        AND ship_id = s.id;

      DELETE FROM public.ship_module_inventory
      WHERE id = packaged.id
        AND ship_id = s.id;
    ELSE
      INSERT INTO public.ship_modules (id, ship_id, module_code)
      VALUES (packaged.id, s.id, packaged.module_code);

      DELETE FROM public.ship_module_inventory
      WHERE id = packaged.id
        AND ship_id = s.id;
    END IF;

  ELSE
    IF occupied + c.physical_volume_m3 > s.hull_volume_m3 THEN
      RAISE EXCEPTION 'INSUFFICIENT_HULL_VOLUME' USING ERRCODE = '23514';
    END IF;

    IF c.family = 'cargo_bay' AND NOT EXISTS (
      SELECT 1
      FROM public.ship_modules AS installed
      JOIN public.ship_module_catalog AS catalog
        ON catalog.module_code = installed.module_code
      WHERE installed.ship_id = s.id
        AND catalog.family = 'cargo_bay'
    ) THEN
      next_cargo := s.cargo_capacity_m3 + c.cargo_capacity_m3;
      IF used_cargo > next_cargo THEN
        RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
      END IF;
    END IF;

    INSERT INTO public.ship_modules (id, ship_id, module_code)
    VALUES (packaged.id, s.id, packaged.module_code);

    DELETE FROM public.ship_module_inventory
    WHERE id = packaged.id
      AND ship_id = s.id;
  END IF;

  SELECT * INTO s
  FROM public.ships
  WHERE id = s.id;

  SELECT COALESCE(SUM(catalog.physical_volume_m3), 0)
  INTO occupied
  FROM public.ship_modules AS installed
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = installed.module_code
  WHERE installed.ship_id = s.id;

  RETURN jsonb_build_object(
    'module_id', packaged.id,
    'module_code', c.module_code,
    'module_name', c.name,
    'replaced_engine_count', CASE WHEN c.family = 'engine' THEN engine_count ELSE 0 END,
    'occupied_module_volume_m3', occupied,
    'hull_volume_m3', s.hull_volume_m3,
    'free_module_volume_m3', s.hull_volume_m3 - occupied
  );
END;
$function$

REVOKE ALL ON FUNCTION private.install_ship_module(uuid) FROM PUBLIC, anon, authenticated;