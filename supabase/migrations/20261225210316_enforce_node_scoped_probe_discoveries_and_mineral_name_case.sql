-- Enforce the current one-node/one-resource progression for probe discoveries.
-- The legacy resource_discovery_initial array bypassed the redistributed nodes:
-- Science I-1 could still find Cobaltron and Ferrumbio despite their later unlocks.

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb) - 'resource_discovery_initial',
      '{resource_discovery}',
      '["copper_ore","petreoro"]'::jsonb,
      true
    ),
    updated_at = clock_timestamp()
WHERE class_code = 'science' AND rank = 1 AND node_index = 1;

DO $patch_probe_sampling$
DECLARE
  v_definition text;
  v_original text;
  v_old text := 'node.reward_definition->''resource_discovery'' @> jsonb_build_array(profile.good_code) OR node.reward_definition->''resource_discovery_initial'' @> jsonb_build_array(profile.good_code)';
  v_new text := 'node.reward_definition->''resource_discovery'' @> jsonb_build_array(profile.good_code)';
  v_occurrences integer;
BEGIN
  SELECT pg_get_functiondef(
    'private.process_probe_sampling_cycles(uuid)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL THEN
    RAISE EXCEPTION 'PROBE_SAMPLING_FUNCTION_NOT_FOUND';
  END IF;

  v_original := v_definition;
  v_occurrences := (
    length(v_definition) - length(replace(v_definition, v_old, ''))
  ) / length(v_old);

  IF v_occurrences <> 2 THEN
    RAISE EXCEPTION 'UNEXPECTED_PROBE_RESEARCH_GATE_SHAPE occurrences=%', v_occurrences;
  END IF;

  v_definition := replace(v_definition, v_old, v_new);

  IF v_definition = v_original THEN
    RAISE EXCEPTION 'PROBE_RESEARCH_GATE_NOT_PATCHED';
  END IF;

  EXECUTE v_definition;
END
$patch_probe_sampling$;

-- The noun is a proper catalog prefix in every display surface.
UPDATE public.goods
SET name = regexp_replace(name, '^mineral de ', 'Mineral de ', 'i')
WHERE name ~* '^mineral de ';

DO $verify$
DECLARE
  v_minerals integer;
  v_bad_names integer;
  v_assigned integer;
  v_distinct integer;
  v_legacy_gate boolean;
  v_node1 jsonb;
  v_cobaltron_node boolean;
  v_ferrumbio_node boolean;
  v_spatial_viscosity_node boolean;
BEGIN
  SELECT count(*), count(*) FILTER (WHERE name !~ '^Mineral de .+')
  INTO v_minerals, v_bad_names
  FROM public.goods
  WHERE mineral_rarity IS NOT NULL;

  SELECT count(*), count(DISTINCT item.good_code)
  INTO v_assigned, v_distinct
  FROM private.crew_research_node_catalog node
  CROSS JOIN LATERAL jsonb_array_elements_text(
    COALESCE(node.reward_definition->'resource_discovery', '[]'::jsonb)
  ) item(good_code)
  JOIN public.goods good ON good.code = item.good_code
  WHERE node.class_code = 'science' AND good.mineral_rarity IS NOT NULL;

  SELECT reward_definition
  INTO v_node1
  FROM private.crew_research_node_catalog
  WHERE class_code = 'science' AND rank = 1 AND node_index = 1;

  SELECT EXISTS (
    SELECT 1 FROM private.crew_research_node_catalog
    WHERE class_code = 'science' AND rank = 1 AND node_index = 2
      AND reward_definition->'resource_discovery' @> '["cobaltron"]'::jsonb
  ) INTO v_cobaltron_node;

  SELECT EXISTS (
    SELECT 1 FROM private.crew_research_node_catalog
    WHERE class_code = 'science' AND rank = 2 AND node_index = 1
      AND reward_definition->'resource_discovery' @> '["ferrumbio"]'::jsonb
  ) INTO v_ferrumbio_node;

  SELECT EXISTS (
    SELECT 1 FROM private.crew_research_node_catalog
    WHERE class_code = 'agriculture' AND rank = 1 AND node_index = 1
      AND reward_definition->'resource_discovery' @> '["spatial_viscosity"]'::jsonb
  ) INTO v_spatial_viscosity_node;

  SELECT pg_get_functiondef(
    'private.process_probe_sampling_cycles(uuid)'::regprocedure
  ) LIKE '%resource_discovery_initial%'
  INTO v_legacy_gate;

  IF v_minerals <> 66 OR v_bad_names <> 0
     OR v_assigned <> 66 OR v_distinct <> 66
     OR NOT (v_node1->'resource_discovery' @> '["copper_ore","petreoro"]'::jsonb)
     OR (v_node1 ? 'resource_discovery_initial')
     OR NOT v_cobaltron_node OR NOT v_ferrumbio_node
     OR NOT v_spatial_viscosity_node OR v_legacy_gate THEN
    RAISE EXCEPTION
      'PROBE_DISCOVERY_ALIGNMENT_FAILED minerals=% bad_names=% assigned=% distinct=% node1=% cobaltron_node=% ferrumbio_node=% viscosity_node=% legacy_gate=%',
      v_minerals, v_bad_names, v_assigned, v_distinct, v_node1,
      v_cobaltron_node, v_ferrumbio_node, v_spatial_viscosity_node, v_legacy_gate;
  END IF;
END
$verify$;

NOTIFY pgrst, 'reload schema';
