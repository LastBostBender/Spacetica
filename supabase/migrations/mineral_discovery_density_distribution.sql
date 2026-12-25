-- Redistribute the 66 mineral discoveries across all 56 Science research nodes.
-- Preserve the already-unlocked Gen-I node and Petrolongo discovery.
-- Keep rare/epic minerals in late nodes of their own generation.
-- Probe ring profiles, weights, quantities, and research progress are not modified.

WITH distribution(rank, node_index, goods) AS (
  VALUES
    (1, 1, ARRAY['cobaltron','copper_ore','ferrumbio','nicotril','plomurio','petreoro']::text[]),
    (1, 2, ARRAY['titanurio','vanadisco']::text[]),
    (1, 3, ARRAY['iridon','osmelita','xenocristal']::text[]),

    (2, 1, ARRAY['brumario']::text[]),
    (2, 2, ARRAY['ferraluz']::text[]),
    (2, 3, ARRAY['luminita']::text[]),
    (2, 4, ARRAY['paladrito','rodonio']::text[]),
    (2, 5, ARRAY['vortelita','cronocuarzo']::text[]),

    (3, 1, ARRAY['carbonio']::text[]),
    (3, 2, ARRAY['cuarzon']::text[]),
    (3, 3, ARRAY['escarchon','densitio']::text[]),
    (3, 4, ARRAY['neodimio']::text[]),
    (3, 5, ARRAY['prismalio']::text[]),
    (3, 6, ARRAY['vantrax']::text[]),
    (3, 7, ARRAY['taquionita']::text[]),

    (4, 1, ARRAY['chisporon']::text[]),
    (4, 2, ARRAY['cinetita']::text[]),
    (4, 3, ARRAY['pedorio']::text[]),
    (4, 4, ARRAY['sombrerio']::text[]),
    (4, 5, ARRAY['volframio']::text[]),
    (4, 6, ARRAY['zumbalita','chatarix']::text[]),
    (4, 7, ARRAY['arcanita']::text[]),
    (4, 8, ARRAY['gravital']::text[]),
    (4, 9, ARRAY['obsidron']::text[]),
    (4, 10, ARRAY['umbrelio']::text[]),
    (4, 11, ARRAY['singularita']::text[]),

    (5, 1, ARRAY['ferrolux']::text[]),
    (5, 2, ARRAY['mordeluz']::text[]),
    (5, 3, ARRAY['revoltio']::text[]),
    (5, 4, ARRAY['silvetrio']::text[]),
    (5, 5, ARRAY['solomio']::text[]),
    (5, 6, ARRAY['tardalio']::text[]),
    (5, 7, ARRAY['grafenio']::text[]),
    (5, 8, ARRAY['tragoluz']::text[]),
    (5, 9, ARRAY['isotoprax']::text[]),
    (5, 10, ARRAY['magnetrilo']::text[]),
    (5, 11, ARRAY['nucleon']::text[]),
    (5, 12, ARRAY['quasarita']::text[]),
    (5, 13, ARRAY['estelario']::text[]),

    (6, 1, ARRAY['estropicio']::text[]),
    (6, 2, ARRAY['hiperon']::text[]),
    (6, 3, ARRAY['mugrelula']::text[]),
    (6, 4, ARRAY['nambrio']::text[]),
    (6, 5, ARRAY['pompurio']::text[]),
    (6, 6, ARRAY['raroxido']::text[]),
    (6, 7, ARRAY['norbio']::text[]),
    (6, 8, ARRAY['siliconix']::text[]),
    (6, 9, ARRAY['fulgorcio']::text[]),
    (6, 10, ARRAY['heliodron']::text[]),
    (6, 11, ARRAY['plasmurio']::text[]),
    (6, 12, ARRAY['zumbalita']::text[]),
    (6, 13, ARRAY['exoterrio']::text[]),
    (6, 14, ARRAY['graviton']::text[]),
    (6, 15, ARRAY['planckita']::text[]),
    (6, 16, ARRAY['vacuolita']::text[]),
    (6, 17, ARRAY['omniferrita']::text[])
)
UPDATE private.crew_research_node_catalog node
SET reward_definition = jsonb_set(
      COALESCE(node.reward_definition, '{}'::jsonb),
      '{resource_discovery}',
      to_jsonb(distribution.goods),
      true
    ),
    display_name = CASE
      WHEN node.content_configured THEN node.display_name
      ELSE format('Prospección mineralógica %s-%s', node.rank, node.node_index)
    END,
    summary = CASE
      WHEN node.content_configured THEN node.summary
      ELSE 'Desbloquea recursos minerales para la prospección con sondas.'
    END,
    content_configured = true,
    updated_at = clock_timestamp()
FROM distribution
WHERE node.class_code = 'science'
  AND node.rank = distribution.rank
  AND node.node_index = distribution.node_index;

DO $verify$
DECLARE
  v_node_count integer;
  v_populated_nodes integer;
  v_total integer;
  v_distinct integer;
  v_missing integer;
  v_duplicates integer;
  v_early_rare integer;
  v_future_generation integer;
  v_profile_count integer;
  v_initial_unlocks boolean;
  v_preserved_recipe boolean;
  v_preserved_update boolean;
BEGIN
  SELECT count(*),
         count(*) FILTER (
           WHERE EXISTS (
             SELECT 1
             FROM jsonb_array_elements_text(
               COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
             ) item(code)
             JOIN public.goods good ON good.code=item.code
             WHERE good.mineral_rarity IS NOT NULL
           )
         )
  INTO v_node_count, v_populated_nodes
  FROM private.crew_research_node_catalog node
  WHERE node.class_code='science';

  SELECT count(*), count(DISTINCT item.code)
  INTO v_total, v_distinct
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
    GROUP BY item.code
    HAVING count(*)>1
  ) duplicates;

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
  WHERE node.class_code='science' AND good.generation > node.rank;

  SELECT count(*) INTO v_profile_count
  FROM private.probe_resource_discovery_profiles;

  SELECT
    (reward_definition->'resource_discovery') @>
      '["cobaltron","copper_ore","ferrumbio","nicotril","petreoro","plomurio"]'::jsonb
  INTO v_initial_unlocks
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=1 AND node_index=1;

  SELECT reward_definition->'recipes' @> '["cobrelite_bar"]'::jsonb
  INTO v_preserved_recipe
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=1 AND node_index=1;

  SELECT reward_definition->'updates' @> '["cobrelite_bar"]'::jsonb
  INTO v_preserved_update
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=1 AND node_index=2;

  IF v_node_count <> 56 OR v_populated_nodes <> 56
     OR v_total <> 66 OR v_distinct <> 66
     OR v_missing <> 0 OR v_duplicates <> 0
     OR v_early_rare <> 0 OR v_future_generation <> 0
     OR v_profile_count <> 180
     OR NOT v_initial_unlocks OR NOT v_preserved_recipe OR NOT v_preserved_update THEN
    RAISE EXCEPTION
      'MINERAL_DENSITY_DISTRIBUTION_FAILED nodes=% populated=% total=% distinct=% missing=% duplicates=% early_rare=% future_generation=% profiles=% initial=% recipe=% update=%',
      v_node_count,v_populated_nodes,v_total,v_distinct,v_missing,v_duplicates,
      v_early_rare,v_future_generation,v_profile_count,v_initial_unlocks,
      v_preserved_recipe,v_preserved_update;
  END IF;
END
$verify$;
