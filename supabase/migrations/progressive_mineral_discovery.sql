-- Spread mineral discovery across more science nodes without changing generation,
-- probe profiles, selection weights, discovery probability, or quantity ranges.

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["copper_ore","cobaltron","ferrumbio","plomurio","petreoro"]'::jsonb,
      true
    ),
    updated_at = clock_timestamp()
WHERE class_code='science' AND rank=1 AND node_index=1;

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["chatarix","nicotril","vanadisco"]'::jsonb,
      true
    ),
    updated_at = clock_timestamp()
WHERE class_code='science' AND rank=1 AND node_index=2;

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["iridon","osmelita","titanurio","xenocristal"]'::jsonb,
      true
    ),
    updated_at = clock_timestamp()
WHERE class_code='science' AND rank=1 AND node_index=3;

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["brumario","ferraluz","grafenio"]'::jsonb,
      true
    ),
    display_name='Prospección mineralógica II-2',
    summary='Desbloquea hallazgos minerales de esta generación mediante sondas.',
    content_configured=true,
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=2 AND node_index=2;

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["norbio","siliconix","tragoluz"]'::jsonb,
      true
    ),
    display_name='Prospección mineralógica II-3',
    summary='Desbloquea hallazgos minerales de esta generación mediante sondas.',
    content_configured=true,
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=2 AND node_index=3;

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["luminita","paladrito","rodonio"]'::jsonb,
      true
    ),
    display_name='Prospección mineralógica II-4',
    summary='Desbloquea hallazgos minerales de esta generación mediante sondas.',
    content_configured=true,
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=2 AND node_index=4;

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["cronocuarzo","vortelita"]'::jsonb,
      true
    ),
    display_name='Prospección mineralógica II-5',
    summary='Desbloquea hallazgos minerales de esta generación mediante sondas.',
    content_configured=true,
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=2 AND node_index=5;

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["carbonio","cuarzon","escarchon"]'::jsonb,
      true
    ),
    display_name='Prospección mineralógica III-3',
    summary='Desbloquea hallazgos minerales de esta generación mediante sondas.',
    content_configured=true,
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=3 AND node_index=3;

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["fulgorcio","heliodron","plasmurio"]'::jsonb,
      true
    ),
    display_name='Prospección mineralógica III-4',
    summary='Desbloquea hallazgos minerales de esta generación mediante sondas.',
    content_configured=true,
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=3 AND node_index=4;

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["densitio","neodimio","prismalio"]'::jsonb,
      true
    ),
    display_name='Prospección mineralógica III-5',
    summary='Desbloquea hallazgos minerales de esta generación mediante sondas.',
    content_configured=true,
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=3 AND node_index=5;

UPDATE private.crew_research_node_catalog
SET reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      '["taquionita","vantrax"]'::jsonb,
      true
    ),
    display_name='Prospección mineralógica III-6',
    summary='Desbloquea hallazgos minerales de esta generación mediante sondas.',
    content_configured=true,
    updated_at=clock_timestamp()
WHERE class_code='science' AND rank=3 AND node_index=6;

DO $verify$
DECLARE
  v_total integer;
  v_distinct integer;
  v_missing integer;
  v_duplicates integer;
  v_max_batch integer;
  v_petrolongo boolean;
BEGIN
  SELECT count(*), count(DISTINCT discovered.good_code)
  INTO v_total, v_distinct
  FROM private.crew_research_node_catalog node
  CROSS JOIN LATERAL jsonb_array_elements_text(
    COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
  ) discovered(good_code)
  JOIN public.goods good ON good.code=discovered.good_code
  WHERE node.class_code='science' AND good.mineral_rarity IS NOT NULL;

  SELECT count(*) INTO v_missing
  FROM public.goods good
  WHERE good.mineral_rarity IS NOT NULL
    AND NOT EXISTS (
      SELECT 1
      FROM private.crew_research_node_catalog node
      CROSS JOIN LATERAL jsonb_array_elements_text(
        COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
      ) discovered(good_code)
      WHERE node.class_code='science' AND discovered.good_code=good.code
    );

  SELECT count(*) INTO v_duplicates
  FROM (
    SELECT discovered.good_code
    FROM private.crew_research_node_catalog node
    CROSS JOIN LATERAL jsonb_array_elements_text(
      COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
    ) discovered(good_code)
    JOIN public.goods good ON good.code=discovered.good_code
    WHERE node.class_code='science' AND good.mineral_rarity IS NOT NULL
    GROUP BY discovered.good_code
    HAVING count(*)>1
  ) duplicate_codes;

  SELECT COALESCE(max(batch_size),0) INTO v_max_batch
  FROM (
    SELECT count(*) AS batch_size
    FROM private.crew_research_node_catalog node
    CROSS JOIN LATERAL jsonb_array_elements_text(
      COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
    ) discovered(good_code)
    JOIN public.goods good ON good.code=discovered.good_code
    WHERE node.class_code='science' AND good.mineral_rarity IS NOT NULL
    GROUP BY node.rank,node.node_index
  ) batches;

  SELECT EXISTS (
    SELECT 1
    FROM private.crew_research_node_catalog node
    CROSS JOIN LATERAL jsonb_array_elements_text(
      COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
    ) discovered(good_code)
    WHERE node.class_code='science' AND node.rank=1 AND node.node_index=1
      AND discovered.good_code='petreoro'
  ) INTO v_petrolongo;

  IF v_total<>66 OR v_distinct<>66 OR v_missing<>0 OR v_duplicates<>0
     OR v_max_batch>4 OR NOT v_petrolongo THEN
    RAISE EXCEPTION
      'MINERAL_DISCOVERY_DISTRIBUTION_FAILED total=% distinct=% missing=% duplicates=% max_batch=% petreoro=%',
      v_total,v_distinct,v_missing,v_duplicates,v_max_batch,v_petrolongo;
  END IF;
END
$verify$;
