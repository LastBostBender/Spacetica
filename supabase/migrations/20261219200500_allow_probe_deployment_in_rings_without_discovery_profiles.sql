DO $allow_empty_ring_deployment$
DECLARE
  v_definition text;
  v_guard text := $guard$  IF NOT EXISTS(
    SELECT 1
    FROM private.probe_resource_discovery_profiles
    WHERE ring_index=ring
  ) THEN
    RAISE EXCEPTION 'NO_DISCOVERABLE_RESOURCES_AT_COORDINATE'
      USING ERRCODE='23514';
  END IF;

$guard$;
BEGIN
  SELECT pg_get_functiondef(
    'private.deploy_probe(uuid,integer)'::regprocedure
  ) INTO v_definition;

  IF position(v_guard IN v_definition)=0 THEN
    RAISE EXCEPTION 'EXPECTED_EMPTY_RING_GUARD_NOT_FOUND';
  END IF;

  v_definition:=replace(v_definition,v_guard,'');
  EXECUTE v_definition;
END;
$allow_empty_ring_deployment$;
