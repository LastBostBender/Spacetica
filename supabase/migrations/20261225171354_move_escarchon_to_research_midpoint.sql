-- Move the flexible duplicate mineral unlock from Science IV-6 to the
-- midpoint of the 56-node Science progression (Science V-2).
-- The initial five minerals, Petrolongo, rare/epic placement and probe profiles
-- remain unchanged. No crew research progress is modified.

DO $guard$
DECLARE
  v_iv6 jsonb;
  v_v2 jsonb;
  v_unlocked integer;
BEGIN
  SELECT reward_definition->'resource_discovery'
    INTO v_iv6
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=4 AND node_index=6;

  SELECT reward_definition->'resource_discovery'
    INTO v_v2
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=5 AND node_index=2;

  IF v_iv6 IS DISTINCT FROM '["chatarix","escarchon"]'::jsonb
     OR v_v2 IS DISTINCT FROM '["mordeluz"]'::jsonb THEN
    RAISE EXCEPTION 'UNEXPECTED_MINERAL_MIDPOINT_SOURCE_STATE iv6=% v2=%',
      v_iv6,v_v2;
  END IF;

  SELECT count(*) INTO v_unlocked
  FROM private.crew_research_node_progress
  WHERE class_code='science'
    AND status='unlocked'
    AND ((rank=4 AND node_index=6) OR (rank=5 AND node_index=2));

  IF v_unlocked <> 0 THEN
    RAISE EXCEPTION 'MINERAL_MIDPOINT_SOURCE_OR_TARGET_ALREADY_UNLOCKED rows=%',
      v_unlocked;
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM private.crew_research_node_catalog
    WHERE class_code='science' AND rank=1 AND node_index=1
      AND reward_definition->'resource_discovery' @>
        '["cobaltron","copper_ore","ferrumbio","nicotril","plomurio","petreoro"]'::jsonb
  ) THEN
    RAISE EXCEPTION 'INITIAL_MINERAL_AND_PETROLONGO_UNLOCKS_CHANGED';
  END IF;
END
$guard$;

UPDATE private.crew_research_node_catalog
SET reward_definition=jsonb_set(
      COALESCE(reward_definition,'{}'::jsonb),
      '{resource_discovery}',
      '["chatarix"]'::jsonb,
      true
    ),
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=4 AND node_index=6;

UPDATE private.crew_research_node_catalog
SET reward_definition=jsonb_set(
      COALESCE(reward_definition,'{}'::jsonb),
      '{resource_discovery}',
      '["mordeluz","escarchon"]'::jsonb,
      true
    ),
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=5 AND node_index=2;

DO $verify$
DECLARE
  v_node_count integer;
  v_populated_nodes integer;
  v_total integer;
  v_distinct integer;
  v_missing integer;
  v_duplicates integer;
  v_early_rare integer;
  v_profiles integer;
  v_initial boolean;
  v_iv6 jsonb;
  v_v2 jsonb;
BEGIN
  SELECT count(*),count(*) FILTER(WHERE mineral_count>0)
  INTO v_node_count,v_populated_nodes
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
      SELECT 1
      FROM private.crew_research_node_catalog node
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

  SELECT count(*) INTO v_profiles
  FROM private.probe_resource_discovery_profiles;

  SELECT reward_definition->'resource_discovery' @>
    '["cobaltron","copper_ore","ferrumbio","nicotril","plomurio","petreoro"]'::jsonb
  INTO v_initial
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=1 AND node_index=1;

  SELECT reward_definition->'resource_discovery'
    INTO v_iv6
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=4 AND node_index=6;

  SELECT reward_definition->'resource_discovery'
    INTO v_v2
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=5 AND node_index=2;

  IF v_node_count<>56 OR v_populated_nodes<>56
     OR v_total<>66 OR v_distinct<>66 OR v_missing<>0 OR v_duplicates<>0
     OR v_early_rare<>0 OR v_profiles<>180
     OR NOT v_initial
     OR v_iv6 IS DISTINCT FROM '["chatarix"]'::jsonb
     OR v_v2 IS DISTINCT FROM '["mordeluz","escarchon"]'::jsonb THEN
    RAISE EXCEPTION
      'MINERAL_MIDPOINT_DISTRIBUTION_FAILED nodes=% populated=% total=% distinct=% missing=% duplicates=% early_rare=% profiles=% initial=% iv6=% v2=%',
      v_node_count,v_populated_nodes,v_total,v_distinct,v_missing,v_duplicates,
      v_early_rare,v_profiles,v_initial,v_iv6,v_v2;
  END IF;
END
$verify$;
