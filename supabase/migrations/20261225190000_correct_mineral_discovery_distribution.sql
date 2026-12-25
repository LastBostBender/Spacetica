-- Correct the 66 mineral rewards to the approved 56-node density vector.
-- Keep the five initial minerals and Petrolongo available from Science I-1
-- through a separate eligibility list; do not display them as extra rewards.
-- Probe profiles, weights, quantities, crew progress and learned knowledge are untouched.

WITH distribution(rank,node_index,goods) AS (
  VALUES
  (1,1,ARRAY['chatarix']::text[]),
  (1,2,ARRAY['cobaltron']::text[]),
  (1,3,ARRAY['copper_ore']::text[]),
  (2,1,ARRAY['ferrumbio']::text[]),
  (2,2,ARRAY['nicotril']::text[]),
  (2,3,ARRAY['plomurio','iridon']::text[]),
  (2,4,ARRAY['osmelita']::text[]),
  (2,5,ARRAY['titanurio']::text[]),
  (3,1,ARRAY['vanadisco']::text[]),
  (3,2,ARRAY['xenocristal']::text[]),
  (3,3,ARRAY['brumario','ferraluz']::text[]),
  (3,4,ARRAY['grafenio','norbio']::text[]),
  (3,5,ARRAY['siliconix']::text[]),
  (3,6,ARRAY['tragoluz']::text[]),
  (3,7,ARRAY['luminita']::text[]),
  (4,1,ARRAY['paladrito']::text[]),
  (4,2,ARRAY['rodonio']::text[]),
  (4,3,ARRAY['vortelita']::text[]),
  (4,4,ARRAY['cronocuarzo','carbonio']::text[]),
  (4,5,ARRAY['cuarzon','escarchon']::text[]),
  (4,6,ARRAY['fulgorcio','heliodron']::text[]),
  (4,7,ARRAY['plasmurio','densitio']::text[]),
  (4,8,ARRAY['neodimio']::text[]),
  (4,9,ARRAY['prismalio']::text[]),
  (4,10,ARRAY['vantrax']::text[]),
  (4,11,ARRAY['taquionita']::text[]),
  (5,1,ARRAY['chisporon']::text[]),
  (5,2,ARRAY['cinetita']::text[]),
  (5,3,ARRAY['pedorio']::text[]),
  (5,4,ARRAY['sombrerio']::text[]),
  (5,5,ARRAY['volframio']::text[]),
  (5,6,ARRAY['zumbalita','arcanita']::text[]),
  (5,7,ARRAY['gravital','obsidron']::text[]),
  (5,8,ARRAY['umbrelio']::text[]),
  (5,9,ARRAY['singularita']::text[]),
  (5,10,ARRAY['ferrolux']::text[]),
  (5,11,ARRAY['mordeluz']::text[]),
  (5,12,ARRAY['revoltio']::text[]),
  (5,13,ARRAY['silvetrio']::text[]),
  (6,1,ARRAY['solomio']::text[]),
  (6,2,ARRAY['tardalio']::text[]),
  (6,3,ARRAY['isotoprax']::text[]),
  (6,4,ARRAY['magnetrilo']::text[]),
  (6,5,ARRAY['nucleon']::text[]),
  (6,6,ARRAY['quasarita']::text[]),
  (6,7,ARRAY['estelario']::text[]),
  (6,8,ARRAY['estropicio']::text[]),
  (6,9,ARRAY['hiperon','mugrelula']::text[]),
  (6,10,ARRAY['nambrio']::text[]),
  (6,11,ARRAY['pompurio']::text[]),
  (6,12,ARRAY['raroxido']::text[]),
  (6,13,ARRAY['exoterrio']::text[]),
  (6,14,ARRAY['graviton']::text[]),
  (6,15,ARRAY['planckita']::text[]),
  (6,16,ARRAY['vacuolita']::text[]),
  (6,17,ARRAY['omniferrita']::text[])
),
updated AS (
  UPDATE private.crew_research_node_catalog node
  SET reward_definition = jsonb_set(
        COALESCE(node.reward_definition,'{}'::jsonb),
        '{resource_discovery}',
        to_jsonb(distribution.goods),
        true
      ),
      updated_at=clock_timestamp()
  FROM distribution
  WHERE node.class_code='science'
    AND node.rank=distribution.rank
    AND node.node_index=distribution.node_index
  RETURNING node.rank,node.node_index
)
UPDATE private.crew_research_node_catalog node
SET reward_definition=jsonb_set(
      COALESCE(node.reward_definition,'{}'::jsonb),
      '{resource_discovery_initial}',
      '["cobaltron","copper_ore","ferrumbio","nicotril","plomurio","petreoro"]'::jsonb,
      true
    ),
    updated_at=clock_timestamp()
WHERE node.class_code='science' AND node.rank=1 AND node.node_index=1;

DO $patch_probe_gate$
DECLARE
  v_definition text;
  v_original text;
  v_old text := 'node.reward_definition->''resource_discovery'' @> jsonb_build_array(profile.good_code)';
  v_new text := '(node.reward_definition->''resource_discovery'' @> jsonb_build_array(profile.good_code) OR node.reward_definition->''resource_discovery_initial'' @> jsonb_build_array(profile.good_code))';
  v_occurrences integer;
BEGIN
  SELECT pg_get_functiondef('private.process_probe_sampling_cycles(uuid)'::regprocedure)
  INTO v_definition;
  v_original:=v_definition;
  v_occurrences := (length(v_definition)-length(replace(v_definition,v_old,'')))/length(v_old);
  IF v_occurrences<>2 THEN
    RAISE EXCEPTION 'UNEXPECTED_PROBE_RESEARCH_GATE_SHAPE occurrences=%',v_occurrences;
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);
  IF v_definition=v_original THEN
    RAISE EXCEPTION 'PROBE_RESEARCH_GATE_NOT_PATCHED';
  END IF;
  EXECUTE v_definition;
END
$patch_probe_gate$;

DO $verify$
DECLARE
  v_nodes integer;
  v_populated integer;
  v_total integer;
  v_distinct integer;
  v_missing integer;
  v_duplicates integer;
  v_initial jsonb;
  v_profile_count integer;
  v_rank_counts integer[];
  v_petrel_gate boolean;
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
  ) x;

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
  ) d;

  SELECT array_agg(node_count ORDER BY rank) INTO v_rank_counts
  FROM (
    SELECT node.rank,count(item.code)::integer node_count
    FROM private.crew_research_node_catalog node
    CROSS JOIN LATERAL jsonb_array_elements_text(
      COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
    ) item(code)
    JOIN public.goods good ON good.code=item.code AND good.mineral_rarity IS NOT NULL
    WHERE node.class_code='science'
    GROUP BY node.rank
  ) r;

  SELECT reward_definition->'resource_discovery_initial'
  INTO v_initial
  FROM private.crew_research_node_catalog
  WHERE class_code='science' AND rank=1 AND node_index=1;

  SELECT count(*) INTO v_profile_count FROM private.probe_resource_discovery_profiles;

  SELECT pg_get_functiondef('private.process_probe_sampling_cycles(uuid)'::regprocedure)
    LIKE '%resource_discovery_initial%'
  INTO v_petrel_gate;

  IF v_nodes<>56 OR v_populated<>56 OR v_total<>66 OR v_distinct<>66
     OR v_missing<>0 OR v_duplicates<>0
     OR v_rank_counts<>ARRAY[3,6,9,15,15,18]
     OR v_initial<>'["cobaltron","copper_ore","ferrumbio","nicotril","plomurio","petreoro"]'::jsonb
     OR v_profile_count<>180 OR NOT v_petrel_gate THEN
    RAISE EXCEPTION 'MINERAL_DISTRIBUTION_VERIFY_FAILED nodes=% populated=% total=% distinct=% missing=% duplicates=% rank_counts=% initial=% profiles=% gate=%',
      v_nodes,v_populated,v_total,v_distinct,v_missing,v_duplicates,
      v_rank_counts,v_initial,v_profile_count,v_petrel_gate;
  END IF;
END
$verify$;

NOTIFY pgrst,'reload schema';
