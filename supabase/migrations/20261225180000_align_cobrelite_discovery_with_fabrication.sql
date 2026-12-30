-- Align cobrelite mineral discovery with its Science I-1 fabrication unlock.
-- Keep all 56 nodes populated and preserve the generation-I discovery count.
UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["copper_ore"]'::jsonb,
      true
    ),
    updated_at = clock_timestamp()
WHERE class_code='science' AND rank=1 AND node_index=1;

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["chatarix"]'::jsonb,
      true
    ),
    updated_at = clock_timestamp()
WHERE class_code='science' AND rank=1 AND node_index=3;

DO $verify$
DECLARE
  v_node1 jsonb;
  v_node3 jsonb;
  v_recipe boolean;
  v_initial boolean;
BEGIN
  SELECT reward_definition->'resource_discovery'
  INTO v_node1
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=1 AND node_index=1;

  SELECT reward_definition->'resource_discovery'
  INTO v_node3
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=1 AND node_index=3;

  SELECT reward_definition->'recipes' @> '["cobrelite_bar"]'::jsonb
  INTO v_recipe
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=1 AND node_index=1;

  SELECT reward_definition->'resource_discovery_initial' @> '["copper_ore"]'::jsonb
  INTO v_initial
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=1 AND node_index=1;

  IF v_node1 <> '["copper_ore"]'::jsonb
     OR v_node3 <> '["chatarix"]'::jsonb
     OR NOT v_recipe OR NOT v_initial THEN
    RAISE EXCEPTION 'COBRELITE_DISCOVERY_ALIGNMENT_FAILED node1=% node3=% recipe=% initial=%',
      v_node1,v_node3,v_recipe,v_initial;
  END IF;
END
$verify$;

NOTIFY pgrst,'reload schema';
