DO $migration$
DECLARE
  v_probe public.goods%ROWTYPE;
  v_petreoro public.goods%ROWTYPE;
  v_system record;
  v_index integer;
  v_deleted_available integer;
  v_created integer := 0;
  v_system_count integer;
  v_accepted_before integer;
  v_accepted_after integer;
BEGIN
  SELECT * INTO v_probe
  FROM public.goods
  WHERE code = 'analysis_probe'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'ANALYSIS_PROBE_CATALOG_ENTRY_NOT_FOUND';
  END IF;

  SELECT * INTO v_petreoro
  FROM public.goods
  WHERE code = 'petreoro'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PETREORO_CATALOG_ENTRY_NOT_FOUND';
  END IF;

  IF v_probe.branch <> 'science'
     OR v_probe.reference_price_credits <> 12000 THEN
    RAISE EXCEPTION 'UNEXPECTED_ANALYSIS_PROBE_CATALOG_STATE';
  END IF;

  IF v_petreoro.branch <> 'engineering'
     OR v_petreoro.reference_price_credits <> 7200
     OR v_petreoro.fuel_type <> 'petreoro'
     OR v_petreoro.sales_channel <> 'workshop' THEN
    RAISE EXCEPTION 'UNEXPECTED_PETREORO_CATALOG_STATE';
  END IF;

  SELECT count(*)::integer
  INTO v_accepted_before
  FROM public.planetary_demand_missions
  WHERE status = 'accepted';

  UPDATE public.goods
  SET branch = 'engineering'
  WHERE code = 'analysis_probe';

  UPDATE public.goods
  SET branch = 'science'
  WHERE code = 'petreoro';

  -- Available offers are snapshots of the previous catalog weights and prices.
  -- Rebuild only the public offer boards; accepted player contracts remain intact.
  DELETE FROM public.planetary_demand_missions
  WHERE status = 'available';

  GET DIAGNOSTICS v_deleted_available = ROW_COUNT;

  SELECT count(*)::integer
  INTO v_system_count
  FROM public.systems;

  FOR v_system IN
    SELECT x, y, z
    FROM public.systems
    ORDER BY x, y, z
  LOOP
    FOR v_index IN 1..10 LOOP
      PERFORM private.create_planetary_demand_mission(
        v_system.x,
        v_system.y,
        v_system.z
      );
      v_created := v_created + 1;
    END LOOP;
  END LOOP;

  SELECT count(*)::integer
  INTO v_accepted_after
  FROM public.planetary_demand_missions
  WHERE status = 'accepted';

  IF v_deleted_available <> v_system_count * 10
     OR v_created <> v_system_count * 10
     OR v_accepted_after <> v_accepted_before THEN
    RAISE EXCEPTION
      'MISSION_BOARD_RESEED_VALIDATION_FAILED: deleted %, created %, systems %, accepted before %, after %',
      v_deleted_available, v_created, v_system_count,
      v_accepted_before, v_accepted_after;
  END IF;
END;
$migration$;
