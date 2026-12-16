DO $migration$
DECLARE
  v_probe_branch text;
  v_petreoro_branch text;
BEGIN
  SELECT branch
  INTO v_probe_branch
  FROM public.goods
  WHERE code = 'analysis_probe'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'ANALYSIS_PROBE_CATALOG_ENTRY_NOT_FOUND';
  END IF;

  SELECT branch
  INTO v_petreoro_branch
  FROM public.goods
  WHERE code = 'petreoro'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PETREORO_CATALOG_ENTRY_NOT_FOUND';
  END IF;

  IF v_probe_branch <> 'science' OR v_petreoro_branch <> 'engineering' THEN
    RAISE EXCEPTION
      'UNEXPECTED_GOOD_VOCATIONS: analysis_probe=%, petreoro=%',
      v_probe_branch,
      v_petreoro_branch;
  END IF;

  UPDATE public.goods
  SET branch = CASE code
    WHEN 'analysis_probe' THEN 'engineering'
    WHEN 'petreoro' THEN 'science'
  END
  WHERE code IN ('analysis_probe', 'petreoro');
END;
$migration$;
