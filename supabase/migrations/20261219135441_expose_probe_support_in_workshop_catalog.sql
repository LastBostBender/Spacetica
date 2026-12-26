DO $migration$
DECLARE
  v_definition text;
  v_updated_definition text;
BEGIN
  SELECT pg_get_functiondef('private.get_planet_workshop()'::regprocedure)
  INTO v_definition;

  v_updated_definition := replace(
    v_definition,
    $old$'liquid_capacity_l', c.liquid_capacity_l,
          'crew_capacity', c.crew_capacity,$old$,
    $new$'liquid_capacity_l', c.liquid_capacity_l,
          'probe_capacity', LEAST(5, GREATEST(0, COALESCE(NULLIF(c.properties->>'probe_capacity', '')::integer, 0))),
          'supported_probe_types', COALESCE(c.properties->'supported_probe_types', '[]'::jsonb),
          'crew_capacity', c.crew_capacity,$new$
  );

  IF v_updated_definition = v_definition THEN
    RAISE EXCEPTION 'WORKSHOP_MODULE_PAYLOAD_REPLACEMENT_ANCHOR_NOT_FOUND';
  END IF;

  EXECUTE v_updated_definition;
END;
$migration$;

NOTIFY pgrst, 'reload schema';