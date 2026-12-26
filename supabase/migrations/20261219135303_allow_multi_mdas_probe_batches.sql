CREATE OR REPLACE FUNCTION private.integrate_probe_to_mdas(
  p_probe_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  s public.ships%ROWTYPE;
  g public.goods%ROWTYPE;
  v_inventory_quantity integer;
  v_installed_mdas_count integer;
  v_compatible_mdas_count integer;
  v_free_slot_count integer;
  v_integrated integer := 0;
  v_slot record;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT *
  INTO s
  FROM public.ships
  WHERE player_id = uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO g
  FROM public.goods
  WHERE code = p_probe_code
    AND probe_type IS NOT NULL
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PROBE_NOT_AVAILABLE' USING ERRCODE = '22023';
  END IF;

  SELECT quantity
  INTO v_inventory_quantity
  FROM public.ship_probe_inventory
  WHERE ship_id = s.id
    AND probe_code = p_probe_code
  FOR UPDATE;

  IF NOT FOUND OR v_inventory_quantity < p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_PROBE_INVENTORY' USING ERRCODE = '23514';
  END IF;

  SELECT COUNT(*)::integer
  INTO v_installed_mdas_count
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = s.id
    AND c.family = 'mdas';

  IF v_installed_mdas_count = 0 THEN
    RAISE EXCEPTION 'MDAS_NOT_INSTALLED' USING ERRCODE = '23514';
  END IF;

  SELECT COUNT(*)::integer
  INTO v_compatible_mdas_count
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = s.id
    AND c.family = 'mdas'
    AND COALESCE(c.properties->'supported_probe_types', '[]'::jsonb) ? g.probe_type;

  IF v_compatible_mdas_count = 0 THEN
    RAISE EXCEPTION 'MDAS_PROBE_TYPE_UNSUPPORTED' USING ERRCODE = '23514';
  END IF;

  SELECT COUNT(*)::integer
  INTO v_free_slot_count
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  CROSS JOIN LATERAL generate_series(
    1,
    LEAST(5, GREATEST(0, COALESCE(NULLIF(c.properties->>'probe_capacity', '')::integer, 0)))
  ) AS available_slots(slot_number)
  WHERE m.ship_id = s.id
    AND c.family = 'mdas'
    AND COALESCE(c.properties->'supported_probe_types', '[]'::jsonb) ? g.probe_type
    AND NOT EXISTS (
      SELECT 1
      FROM public.ship_mdas_probe_slots AS occupied
      WHERE occupied.module_id = m.id
        AND occupied.slot_number = available_slots.slot_number
    );

  IF v_free_slot_count < p_quantity THEN
    RAISE EXCEPTION 'MDAS_CAPACITY_EXCEEDED' USING ERRCODE = '23514';
  END IF;

  FOR v_slot IN
    SELECT m.id AS module_id, available_slots.slot_number
    FROM public.ship_modules AS m
    JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
    CROSS JOIN LATERAL generate_series(
      1,
      LEAST(5, GREATEST(0, COALESCE(NULLIF(c.properties->>'probe_capacity', '')::integer, 0)))
    ) AS available_slots(slot_number)
    WHERE m.ship_id = s.id
      AND c.family = 'mdas'
      AND COALESCE(c.properties->'supported_probe_types', '[]'::jsonb) ? g.probe_type
      AND NOT EXISTS (
        SELECT 1
        FROM public.ship_mdas_probe_slots AS occupied
        WHERE occupied.module_id = m.id
          AND occupied.slot_number = available_slots.slot_number
      )
    ORDER BY m.installed_at, m.id, available_slots.slot_number
    LIMIT p_quantity
  LOOP
    INSERT INTO public.ship_mdas_probe_slots (
      module_id, slot_number, probe_code
    )
    VALUES (
      v_slot.module_id, v_slot.slot_number, g.code
    );
    v_integrated := v_integrated + 1;
  END LOOP;

  IF v_integrated <> p_quantity THEN
    RAISE EXCEPTION 'MDAS_CAPACITY_CHANGED_RETRY' USING ERRCODE = '40001';
  END IF;

  IF v_inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_probe_inventory
    WHERE ship_id = s.id
      AND probe_code = g.code;
  ELSE
    UPDATE public.ship_probe_inventory
    SET quantity = quantity - p_quantity,
        updated_at = clock_timestamp()
    WHERE ship_id = s.id
      AND probe_code = g.code;
  END IF;

  RETURN jsonb_build_object(
    'probe_code', g.code,
    'probe_type', g.probe_type,
    'quantity_integrated', v_integrated,
    'quantity_remaining', v_inventory_quantity - v_integrated
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.integrate_probe_to_mdas(text, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.integrate_probe_to_mdas(text, integer)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
