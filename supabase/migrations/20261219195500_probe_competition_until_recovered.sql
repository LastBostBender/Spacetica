DO $patch_probe_competition$
DECLARE
  v_definition text;
  v_old text := $old$        AND competitors.stop_reason IS NULL
        AND competitors.deployed_system_x=$old$;
  v_new text := $new$        AND competitors.deployed_system_x=$new$;
BEGIN
  SELECT pg_get_functiondef(
    'private.process_probe_sampling_cycles(uuid)'::regprocedure
  ) INTO v_definition;

  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'EXPECTED_PROBE_COMPETITION_FILTER_NOT_FOUND';
  END IF;

  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END;
$patch_probe_competition$;
