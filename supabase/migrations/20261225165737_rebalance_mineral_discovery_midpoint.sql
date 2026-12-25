-- Move one Gen-III common mineral into the middle of the research progression.
-- This concentrates the only flexible extra discovery in Gen-IV while keeping
-- every node populated, preserving all 66 unique minerals and late rare/epic unlocks.

UPDATE private.crew_research_node_catalog
SET reward_definition=jsonb_set(
      COALESCE(reward_definition,'{}'::jsonb),
      '{resource_discovery}',
      '["densitio"]'::jsonb,
      true
    ),
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=3 AND node_index=3;

UPDATE private.crew_research_node_catalog
SET reward_definition=jsonb_set(
      COALESCE(reward_definition,'{}'::jsonb),
      '{resource_discovery}',
      '["chatarix","escarchon"]'::jsonb,
      true
    ),
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=4 AND node_index=6;

DO $verify$
DECLARE
  v_nodes integer;
  v_populated integer;
  v_total integer;
  v_distinct integer;
  v_missing integer;
  v_duplicates integer;
  v_early_rare integer;
  v_future_generation integer;
  v_profiles integer;
BEGIN
  SELECT count(*),count(*) FILTER(WHERE mineral_count>0)
  INTO v_nodes,v_populated
  FROM (
    SELECT node.rank,node.node_index,
      count(good.code) FILTER(WHERE good.mineral_rarity IS NOT NULL) mineral_count
    FROM private.crew_research_node_catalog node
    LEFT JOIN LATERAL jsonb_array_elements_text(
      COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
    ) item(code) ON true
    LEFT JOIN public.goods good ON good.code=item.code
    WHERE node.class_code='science'
    GROUP BY node.rank,node.node_index
  ) nodes;

  SELECT count(*),count(DISTINCT item.code)
  INTO v_total,v_distinct
  FROM private.crew_research_node_catalog node
  CROSS JOIN LATERAL jsonb_array_elements_text(
    COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
  ) item(code)
  JOIN public.goods good ON good.code=item.code AND good.mineral_rarity IS NOT NULL
  WHERE node.class_code='science';

  SELECT count(*) INTO v_missing
  FROM public.goods good
  WHERE good.mineral_rarity IS NOT NULL
    AND NOT EXISTS (
      SELECT 1 FROM private.crew_research_node_catalog node
      CROSS JOIN LATERAL jsonb_array_elements_text(
        COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
      ) item(code)
      WHERE node.class_code='science' AND item.code=good.code
    );

  SELECT count(*) INTO v_duplicates
  FROM (
    SELECT item.code
    FROM private.crew_research_node_catalog node
    CROSS JOIN LATERAL jsonb_array_elements_text(
      COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
    ) item(code)
    JOIN public.goods good ON good.code=item.code AND good.mineral_rarity IS NOT NULL
    WHERE node.class_code='science'
    GROUP BY item.code HAVING count(*)>1
  ) duplicate_codes;

  SELECT count(*) INTO v_early_rare
  FROM private.crew_research_node_catalog node
  CROSS JOIN LATERAL jsonb_array_elements_text(
    COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
  ) item(code)
  JOIN public.goods good ON good.code=item.code
  WHERE node.class_code='science'
    AND good.mineral_rarity IN ('rare','epic')
    AND node.node_index < CASE node.rank
      WHEN 1 THEN 2 WHEN 2 THEN 3 WHEN 3 THEN 3
      WHEN 4 THEN 7 WHEN 5 THEN 9 WHEN 6 THEN 13
    END;

  SELECT count(*) INTO v_future_generation
  FROM private.crew_research_node_catalog node
  CROSS JOIN LATERAL jsonb_array_elements_text(
    COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
  ) item(code)
  JOIN public.goods good ON good.code=item.code AND good.mineral_rarity IS NOT NULL
  WHERE node.class_code='science' AND good.generation>node.rank;

  SELECT count(*) INTO v_profiles FROM private.probe_resource_discovery_profiles;

  IF v_nodes<>56 OR v_populated<>56 OR v_total<>66 OR v_distinct<>66
     OR v_missing<>0 OR v_duplicates<>0 OR v_early_rare<>0
     OR v_future_generation<>0 OR v_profiles<>180 THEN
    RAISE EXCEPTION 'MINERAL_MIDPOINT_REBALANCE_FAILED nodes=% populated=% total=% distinct=% missing=% duplicates=% early_rare=% future_generation=% profiles=%',
      v_nodes,v_populated,v_total,v_distinct,v_missing,v_duplicates,
      v_early_rare,v_future_generation,v_profiles;
  END IF;
END
$verify$;
