
-- Establish one canonical, one-based galactic ring number across game systems.
CREATE OR REPLACE FUNCTION private.galactic_ring_number(
  p_system_x smallint,
  p_system_y smallint,
  p_system_z smallint
)
RETURNS smallint
LANGUAGE sql
IMMUTABLE
STRICT
PARALLEL SAFE
SET search_path TO ''
AS $function$
  SELECT (
    GREATEST(
      ABS(p_system_x)::integer,
      ABS(p_system_y)::integer,
      ABS(p_system_z)::integer
    ) + 1
  )::smallint;
$function$;

COMMENT ON FUNCTION private.galactic_ring_number(smallint,smallint,smallint)
IS 'Returns the one-based playable galactic ring number. The central system (A,A,A / 0,0,0) is ring 1.';

-- Move sampling configurations from geometric indices 0..5 to playable rings 1..6.
ALTER TABLE private.probe_ring_sampling_config
  DROP CONSTRAINT probe_ring_sampling_config_ring_index_check;
ALTER TABLE private.probe_resource_discovery_profiles
  DROP CONSTRAINT probe_resource_discovery_profiles_ring_index_check;
ALTER TABLE private.ship_probe_instances
  DROP CONSTRAINT ship_probe_instances_deployed_ring_index_check;

-- Offset through a temporary range to avoid collisions with the existing primary key.
UPDATE private.probe_ring_sampling_config
SET ring_index = ring_index + 100;
UPDATE private.probe_ring_sampling_config
SET ring_index = ring_index - 99;

-- Reinterpret any probes already deployed under the previous zero-based convention.
UPDATE private.ship_probe_instances
SET deployed_ring_index = deployed_ring_index + 1,
    updated_at = clock_timestamp()
WHERE status = 'deployed'
  AND deployed_ring_index IS NOT NULL;

ALTER TABLE private.probe_ring_sampling_config
  ADD CONSTRAINT probe_ring_sampling_config_ring_index_check
  CHECK (ring_index BETWEEN 1 AND 6);
ALTER TABLE private.probe_resource_discovery_profiles
  ADD CONSTRAINT probe_resource_discovery_profiles_ring_index_check
  CHECK (ring_index BETWEEN 1 AND 6);
ALTER TABLE private.ship_probe_instances
  ADD CONSTRAINT ship_probe_instances_deployed_ring_index_check
  CHECK (deployed_ring_index BETWEEN 1 AND 6);

COMMENT ON COLUMN private.probe_ring_sampling_config.ring_index
IS 'One-based playable galactic ring number; ring 1 is the central system.';
COMMENT ON COLUMN private.probe_resource_discovery_profiles.ring_index
IS 'One-based playable galactic ring number; ring 1 is the central system.';
COMMENT ON COLUMN private.ship_probe_instances.deployed_ring_index
IS 'One-based playable galactic ring number at deployment; ring 1 is the central system.';

-- Deploy probes using the canonical ring calculation.
DO $patch_probe_deployment_ring$
DECLARE
  v_definition text;
  v_old text := 'ring:=GREATEST(ABS(s.x),ABS(s.y),ABS(s.z));';
BEGIN
  SELECT pg_get_functiondef('private.deploy_probe(uuid,integer)'::regprocedure)
  INTO v_definition;

  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'EXPECTED_PROBE_RING_CALCULATION_NOT_FOUND';
  END IF;

  v_definition := replace(
    v_definition,
    v_old,
    'ring:=private.galactic_ring_number(s.x,s.y,s.z);'
  );
  EXECUTE v_definition;
END;
$patch_probe_deployment_ring$;

-- Use the same one-based numbering for recruitment-agency restocking.
DO $patch_recruitment_ring$
DECLARE
  v_definition text;
  v_old text := 'SELECT greatest(abs(s.x), abs(s.y), abs(s.z))::integer';
BEGIN
  SELECT pg_get_functiondef(
    'private.refresh_due_recruitment_slots(smallint,smallint,smallint)'::regprocedure
  ) INTO v_definition;

  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'EXPECTED_RECRUITMENT_RING_CALCULATION_NOT_FOUND';
  END IF;

  v_definition := replace(
    v_definition,
    v_old,
    'SELECT private.galactic_ring_number(s.x, s.y, s.z)::integer'
  );
  EXECUTE v_definition;
END;
$patch_recruitment_ring$;

-- Shift recruitment tiers by one ring without changing the existing level progression.
DO $patch_recruitment_candidate_tiers$
DECLARE
  v_definition text;
  v_old_validation text := 'IF p_ring NOT BETWEEN 0 AND 5 THEN';
  v_old_case text := $old$
  v_level := CASE p_ring
    WHEN 0 THEN 1
    WHEN 1 THEN CASE WHEN random() < v_rare_probability THEN 2 ELSE 1 END
    WHEN 2 THEN CASE WHEN random() < v_rare_probability THEN 3 ELSE 2 END
    WHEN 3 THEN CASE WHEN random() < v_rare_probability THEN 4 ELSE 3 END
    WHEN 4 THEN CASE WHEN random() < v_rare_probability THEN 5 ELSE 4 END
    WHEN 5 THEN 5
  END;
$old$;
  v_new_case text := $new$
  v_level := CASE p_ring
    WHEN 1 THEN 1
    WHEN 2 THEN CASE WHEN random() < v_rare_probability THEN 2 ELSE 1 END
    WHEN 3 THEN CASE WHEN random() < v_rare_probability THEN 3 ELSE 2 END
    WHEN 4 THEN CASE WHEN random() < v_rare_probability THEN 4 ELSE 3 END
    WHEN 5 THEN CASE WHEN random() < v_rare_probability THEN 5 ELSE 4 END
    WHEN 6 THEN 5
  END;
$new$;
BEGIN
  SELECT pg_get_functiondef(
    'private.generate_recruitment_candidate(integer,text)'::regprocedure
  ) INTO v_definition;

  IF position(v_old_validation IN v_definition) = 0
     OR position(v_old_case IN v_definition) = 0 THEN
    RAISE EXCEPTION 'EXPECTED_RECRUITMENT_TIER_MAPPING_NOT_FOUND';
  END IF;

  v_definition := replace(
    v_definition,
    v_old_validation,
    'IF p_ring NOT BETWEEN 1 AND 6 THEN'
  );
  v_definition := replace(v_definition, v_old_case, v_new_case);
  EXECUTE v_definition;
END;
$patch_recruitment_candidate_tiers$;

COMMENT ON FUNCTION private.generate_recruitment_candidate(integer,text)
IS 'Generates recruitment candidates from a one-based playable galactic ring number (1..6); preserves the existing level progression by physical distance from the central system.';
