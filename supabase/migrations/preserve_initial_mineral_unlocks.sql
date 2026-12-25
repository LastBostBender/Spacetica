-- Preserve the original Gen-I node-1 unlocks for existing crew progress.
-- Split only the minerals that were previously behind the still-locked node 3.

UPDATE private.crew_research_node_catalog
SET reward_definition=jsonb_set(
  COALESCE(reward_definition,'{}'::jsonb),
  '{resource_discovery}',
  '["cobaltron","copper_ore","ferrumbio","nicotril","petreoro","plomurio"]'::jsonb,
  true
), updated_at=clock_timestamp()
WHERE class_code='science' AND rank=1 AND node_index=1;

UPDATE private.crew_research_node_catalog
SET reward_definition=jsonb_set(
  COALESCE(reward_definition,'{}'::jsonb),
  '{resource_discovery}',
  '["chatarix","titanurio","vanadisco"]'::jsonb,
  true
), updated_at=clock_timestamp()
WHERE class_code='science' AND rank=1 AND node_index=2;

UPDATE private.crew_research_node_catalog
SET reward_definition=jsonb_set(
  COALESCE(reward_definition,'{}'::jsonb),
  '{resource_discovery}',
  '["iridon","osmelita","xenocristal"]'::jsonb,
  true
), updated_at=clock_timestamp()
WHERE class_code='science' AND rank=1 AND node_index=3;

DO $verify$
DECLARE v_total integer; v_distinct integer; v_missing integer; v_duplicates integer;
        v_max_batch integer; v_initial_unlocks boolean; v_gen1_batches integer[];
BEGIN
  SELECT count(*),count(DISTINCT discovered.good_code)
  INTO v_total,v_distinct
  FROM private.crew_research_node_catalog node
  CROSS JOIN LATERAL jsonb_array_elements_text(COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)) discovered(good_code)
  JOIN public.goods good ON good.code=discovered.good_code
  WHERE node.class_code='science' AND good.mineral_rarity IS NOT NULL;

  SELECT count(*) INTO v_missing
  FROM public.goods good
  WHERE good.mineral_rarity IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM private.crew_research_node_catalog node
    CROSS JOIN LATERAL jsonb_array_elements_text(COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)) discovered(good_code)
    WHERE node.class_code='science' AND discovered.good_code=good.code
  );

  SELECT count(*) INTO v_duplicates FROM (
    SELECT discovered.good_code
    FROM private.crew_research_node_catalog node
    CROSS JOIN LATERAL jsonb_array_elements_text(COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)) discovered(good_code)
    JOIN public.goods good ON good.code=discovered.good_code
    WHERE node.class_code='science' AND good.mineral_rarity IS NOT NULL
    GROUP BY discovered.good_code HAVING count(*)>1
  ) d;

  SELECT COALESCE(max(n),0) INTO v_max_batch FROM (
    SELECT count(*) n FROM private.crew_research_node_catalog node
    CROSS JOIN LATERAL jsonb_array_elements_text(COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)) discovered(good_code)
    JOIN public.goods good ON good.code=discovered.good_code
    WHERE node.class_code='science' AND good.mineral_rarity IS NOT NULL
    GROUP BY node.rank,node.node_index
  ) batches;

  SELECT array_agg(n ORDER BY node_index) INTO v_gen1_batches FROM (
    SELECT node.node_index,count(*) FILTER(WHERE good.mineral_rarity IS NOT NULL) n
    FROM private.crew_research_node_catalog node
    CROSS JOIN LATERAL jsonb_array_elements_text(COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)) discovered(good_code)
    LEFT JOIN public.goods good ON good.code=discovered.good_code
    WHERE node.class_code='science' AND node.rank=1 AND node.node_index IN (1,2,3)
    GROUP BY node.node_index
  ) batches;

  SELECT
    (reward_definition->'resource_discovery') @> '["cobaltron","copper_ore","ferrumbio","nicotril","plomurio","petreoro"]'::jsonb
  INTO v_initial_unlocks
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=1 AND node_index=1;

  IF v_total<>66 OR v_distinct<>66 OR v_missing<>0 OR v_duplicates<>0
     OR v_max_batch>5 OR v_gen1_batches<>ARRAY[5,3,3] OR NOT v_initial_unlocks THEN
    RAISE EXCEPTION 'MINERAL_UNLOCK_PRESERVATION_FAILED total=% distinct=% missing=% duplicates=% max_batch=% gen1=% initial=%',
      v_total,v_distinct,v_missing,v_duplicates,v_max_batch,v_gen1_batches,v_initial_unlocks;
  END IF;
END
$verify$;
