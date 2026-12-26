DO $migration$
DECLARE
  v_definition text;
  v_updated_definition text;
BEGIN
  SELECT pg_get_functiondef('private.remove_ship_module(uuid)'::regprocedure)
  INTO v_definition;

  v_updated_definition := replace(
    v_definition,
    $old$v_mdas_probe_volume numeric(16,9) := 0;$old$,
    $new$v_mdas_probe_volume numeric(16,9) := 0;
  v_mdas_probe_quantity integer := 0;$new$
  );

  v_updated_definition := replace(
    v_updated_definition,
    $old$SELECT COALESCE(SUM(g.cargo_volume_m3), 0)
    INTO v_mdas_probe_volume
    FROM public.ship_mdas_probe_slots AS slots
    JOIN public.goods AS g ON g.code = slots.probe_code
    WHERE slots.module_id = installed.id;$old$,
    $new$SELECT COALESCE(SUM(g.cargo_volume_m3), 0), COUNT(*)::integer
    INTO v_mdas_probe_volume, v_mdas_probe_quantity
    FROM public.ship_mdas_probe_slots AS slots
    JOIN public.goods AS g ON g.code = slots.probe_code
    WHERE slots.module_id = installed.id;$new$
  );

  v_updated_definition := replace(
    v_updated_definition,
    $old$'probes_returned_to_storage', CASE WHEN c.family = 'mdas' THEN v_mdas_probe_volume ELSE 0 END$old$,
    $new$'probes_returned_to_storage', CASE WHEN c.family = 'mdas' THEN v_mdas_probe_quantity ELSE 0 END,
    'probe_cargo_volume_returned_m3', CASE WHEN c.family = 'mdas' THEN v_mdas_probe_volume ELSE 0 END$new$
  );

  IF v_updated_definition = v_definition
    OR position('v_mdas_probe_quantity' in v_updated_definition) = 0
    OR position('probe_cargo_volume_returned_m3' in v_updated_definition) = 0
  THEN
    RAISE EXCEPTION 'MDAS_REMOVAL_RESULT_UPDATE_FAILED';
  END IF;

  EXECUTE v_updated_definition;
END;
$migration$;

NOTIFY pgrst, 'reload schema';