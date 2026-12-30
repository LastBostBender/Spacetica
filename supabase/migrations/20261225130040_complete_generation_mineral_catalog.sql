-- Complete the six-generation mineral catalogue and encode discovery rarity.
-- Common/rare/epic weights are relative selection weights, not absolute cycle chances.
-- The existing probe cycle probability, quantity ranges, and storage mechanics remain intact.

ALTER TABLE public.goods
  ADD COLUMN IF NOT EXISTS mineral_rarity text;

DO $constraint$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.goods'::regclass
      AND conname='goods_mineral_rarity_valid'
  ) THEN
    ALTER TABLE public.goods
      ADD CONSTRAINT goods_mineral_rarity_valid
      CHECK (
        mineral_rarity IS NULL
        OR (
          mineral_rarity IN ('common','rare','epic')
          AND category='material'
          AND branch='science'
          AND physical_state='solid'
          AND discovery_class='raw'
        )
      );
  END IF;
END
$constraint$;

INSERT INTO public.goods (
  code,name,branch,cargo_volume_m3,reference_price_credits,
  functional_type,fuel_type,sales_channel,category,
  food_units_per_item,water_units_per_item,generation,
  physical_state,quantity_unit,bulk_density_kg_m3,
  probe_type,discovery_class,market_buyable,mineral_rarity
)
VALUES
  ('ferrumbio','Ferrumbio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,1,'solid','kg',2000,NULL,'raw',false,'common'),
  ('nicotril','Nicotril','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,1,'solid','kg',2000,NULL,'raw',false,'common'),
  ('cobaltron','Cobaltrón','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,1,'solid','kg',2000,NULL,'raw',false,'common'),
  ('plomurio','Plomurio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,1,'solid','kg',2000,NULL,'raw',false,'common'),
  ('vanadisco','Vanadisco','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,1,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('titanurio','Titanurio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,1,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('osmelita','Osmelita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,1,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('iridon','Iridón','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,1,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('xenocristal','Xenocristal','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,1,'solid','kg',2000,NULL,'raw',false,'epic'),
  ('brumario','Brumario','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,2,'solid','kg',2000,NULL,'raw',false,'common'),
  ('grafenio','Grafenio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,2,'solid','kg',2000,NULL,'raw',false,'common'),
  ('siliconix','Silicónix','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,2,'solid','kg',2000,NULL,'raw',false,'common'),
  ('ferraluz','Ferraluz','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,2,'solid','kg',2000,NULL,'raw',false,'common'),
  ('paladrito','Paladrito','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,2,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('rodonio','Rodonio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,2,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('luminita','Luminita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,2,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('vortelita','Vortelita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,2,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('cronocuarzo','Cronocuarzo','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,2,'solid','kg',2000,NULL,'raw',false,'epic'),
  ('heliodron','Heliodrón','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,3,'solid','kg',2000,NULL,'raw',false,'common'),
  ('plasmurio','Plasmurio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,3,'solid','kg',2000,NULL,'raw',false,'common'),
  ('carbonio','Carbonio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,3,'solid','kg',2000,NULL,'raw',false,'common'),
  ('cuarzon','Cuarzón','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,3,'solid','kg',2000,NULL,'raw',false,'common'),
  ('neodimio','Neodimio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,3,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('vantrax','Vantrax','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,3,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('prismalio','Prismalio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,3,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('densitio','Densitio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,3,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('taquionita','Taquionita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,3,'solid','kg',2000,NULL,'raw',false,'epic'),
  ('volframio','Volframio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,4,'solid','kg',2000,NULL,'raw',false,'common'),
  ('cinetita','Cinetita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,4,'solid','kg',2000,NULL,'raw',false,'common'),
  ('obsidron','Obsidrón','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,4,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('gravital','Gravital','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,4,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('arcanita','Arcanita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,4,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('umbrelio','Umbrelio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,4,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('singularita','Singularita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,4,'solid','kg',2000,NULL,'raw',false,'epic'),
  ('ferrolux','Ferrolux','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,5,'solid','kg',2000,NULL,'raw',false,'common'),
  ('silvetrio','Silvetrio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,5,'solid','kg',2000,NULL,'raw',false,'common'),
  ('quasarita','Quasarita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,5,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('nucleon','Nucleón','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,5,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('isotoprax','Isotoprax','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,5,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('magnetrilo','Magnetrilo','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,5,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('estelario','Estelario','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,5,'solid','kg',2000,NULL,'raw',false,'epic'),
  ('hiperon','Hiperón','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,6,'solid','kg',2000,NULL,'raw',false,'common'),
  ('vacuolita','Vacuolita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,6,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('exoterrio','Exoterrio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,6,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('planckita','Planckita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,6,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('graviton','Gravitón','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,6,'solid','kg',2000,NULL,'raw',false,'rare'),
  ('omniferrita','Omniferrita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,6,'solid','kg',2000,NULL,'raw',false,'epic')
ON CONFLICT (code) DO UPDATE SET
  name=EXCLUDED.name,
  branch=EXCLUDED.branch,
  cargo_volume_m3=EXCLUDED.cargo_volume_m3,
  reference_price_credits=EXCLUDED.reference_price_credits,
  functional_type=EXCLUDED.functional_type,
  fuel_type=NULL,
  sales_channel=EXCLUDED.sales_channel,
  category=EXCLUDED.category,
  generation=EXCLUDED.generation,
  physical_state=EXCLUDED.physical_state,
  quantity_unit=EXCLUDED.quantity_unit,
  bulk_density_kg_m3=EXCLUDED.bulk_density_kg_m3,
  probe_type=NULL,
  discovery_class='raw',
  market_buyable=false,
  mineral_rarity=EXCLUDED.mineral_rarity;

UPDATE public.goods
SET mineral_rarity='common'
WHERE code IN ('copper_ore','chatarix','norbio','tragoluz','escarchon','fulgorcio','sombrerio','pedorio','zumbalita','chisporon','solomio','mordeluz','revoltio','tardalio','pompurio','raroxido','estropicio','mugrelula','nambrio')
  AND category='material'
  AND branch='science'
  AND physical_state='solid'
  AND discovery_class='raw';

-- Preserve the existing quantity ranges by ring. Only relative selection weights
-- change: common 50, rare 15, epic 5.
INSERT INTO private.probe_resource_discovery_profiles (
  good_code,ring_index,selection_weight,quantity_min,quantity_max
)
SELECT
  good.code,
  rings.ring_index,
  CASE good.mineral_rarity
    WHEN 'common' THEN 50
    WHEN 'rare' THEN 15
    WHEN 'epic' THEN 5
  END,
  CASE rings.ring_index WHEN 1 THEN 100 WHEN 2 THEN 250 ELSE 500 END,
  CASE rings.ring_index WHEN 1 THEN 450 WHEN 2 THEN 800 ELSE 1200 END
FROM public.goods good
CROSS JOIN LATERAL generate_series(
  good.generation::integer,
  LEAST(6,good.generation::integer+2)
) AS rings(ring_index)
WHERE good.mineral_rarity IS NOT NULL
ON CONFLICT (good_code,ring_index) DO UPDATE SET
  selection_weight=EXCLUDED.selection_weight,
  quantity_min=EXCLUDED.quantity_min,
  quantity_max=EXCLUDED.quantity_max,
  updated_at=clock_timestamp();

-- Each mineral is attached to an existing science research node in its generation.
-- Existing node rewards (recipes, upgrades, fuel, etc.) are retained.
WITH assignments(good_code,rank,node_index) AS (
  VALUES
    ('copper_ore',1,1),
    ('ferrumbio',1,1),
    ('nicotril',1,1),
    ('cobaltron',1,1),
    ('plomurio',1,1),
    ('chatarix',1,3),
    ('vanadisco',1,3),
    ('titanurio',1,3),
    ('osmelita',1,3),
    ('iridon',1,3),
    ('xenocristal',1,3),
    ('norbio',2,2),
    ('brumario',2,2),
    ('grafenio',2,2),
    ('paladrito',2,2),
    ('rodonio',2,2),
    ('tragoluz',2,5),
    ('siliconix',2,5),
    ('ferraluz',2,5),
    ('luminita',2,5),
    ('vortelita',2,5),
    ('cronocuarzo',2,5),
    ('fulgorcio',3,3),
    ('heliodron',3,3),
    ('plasmurio',3,3),
    ('neodimio',3,3),
    ('vantrax',3,3),
    ('escarchon',3,6),
    ('carbonio',3,6),
    ('cuarzon',3,6),
    ('prismalio',3,6),
    ('densitio',3,6),
    ('taquionita',3,6),
    ('sombrerio',4,2),
    ('volframio',4,2),
    ('obsidron',4,2),
    ('pedorio',4,5),
    ('cinetita',4,5),
    ('gravital',4,5),
    ('zumbalita',4,8),
    ('arcanita',4,8),
    ('umbrelio',4,8),
    ('chisporon',4,11),
    ('singularita',4,11),
    ('solomio',5,3),
    ('ferrolux',5,3),
    ('quasarita',5,3),
    ('mordeluz',5,6),
    ('silvetrio',5,6),
    ('nucleon',5,6),
    ('revoltio',5,9),
    ('isotoprax',5,9),
    ('magnetrilo',5,9),
    ('tardalio',5,12),
    ('estelario',5,12),
    ('pompurio',6,2),
    ('hiperon',6,2),
    ('raroxido',6,5),
    ('vacuolita',6,5),
    ('estropicio',6,8),
    ('exoterrio',6,8),
    ('planckita',6,8),
    ('mugrelula',6,11),
    ('graviton',6,11),
    ('nambrio',6,14),
    ('omniferrita',6,14)
),
node_rewards AS (
  SELECT rank,node_index,array_agg(good_code ORDER BY good_code) AS goods
  FROM assignments
  GROUP BY rank,node_index
)
UPDATE private.crew_research_node_catalog node
SET reward_definition=jsonb_set(
      COALESCE(node.reward_definition,'{}'::jsonb),
      '{resource_discovery}',
      (
        SELECT COALESCE(jsonb_agg(to_jsonb(merged.good_code) ORDER BY merged.good_code),'[]'::jsonb)
        FROM (
          SELECT DISTINCT codes.good_code
          FROM (
            SELECT jsonb_array_elements_text(
              COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
            ) AS good_code
            UNION ALL
            SELECT unnest(node_rewards.goods) AS good_code
          ) codes
        ) merged
      ),
      true
    ),
    display_name=CASE
      WHEN node.display_name LIKE 'Prospección de %'
        OR node.display_name LIKE 'Investigación pendiente%'
      THEN 'Prospección mineralógica '
        || CASE node.rank
          WHEN 1 THEN 'I' WHEN 2 THEN 'II' WHEN 3 THEN 'III'
          WHEN 4 THEN 'IV' WHEN 5 THEN 'V' WHEN 6 THEN 'VI'
        END
        || '-' || node.node_index::text
      ELSE node.display_name
    END,
    summary='Desbloquea hallazgos minerales de esta generación mediante sondas.',
    content_configured=true,
    updated_at=clock_timestamp()
FROM node_rewards
WHERE node.class_code='science'
  AND node.rank=node_rewards.rank
  AND node.node_index=node_rewards.node_index;

-- Probe eligibility follows the actual unlocked research node that grants the
-- resource. This fixes the previous hard-coded rank-1/node-1 gate, which prevented
-- later-generation mineral rewards from becoming eligible.
DO $patch_probe_gate$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
  v_count integer;
BEGIN
  SELECT pg_get_functiondef(
    'private.process_probe_sampling_cycles(uuid)'::regprocedure
  ) INTO v_definition;

  v_old := 'FROM private.crew_member_knowledge knowledge';
  v_count := (length(v_definition)-length(replace(v_definition,v_old,'')))/length(v_old);
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'UNEXPECTED_PROBE_KNOWLEDGE_SOURCE_COUNT: %',v_count;
  END IF;
  v_definition := replace(v_definition,v_old,'FROM private.crew_research_node_progress progress');

  v_old := 'JOIN public.crew_members member ON member.id = knowledge.crew_member_id';
  v_count := (length(v_definition)-length(replace(v_definition,v_old,'')))/length(v_old);
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'UNEXPECTED_PROBE_MEMBER_JOIN_COUNT: %',v_count;
  END IF;
  v_definition := replace(
    v_definition,
    v_old,
    'JOIN public.crew_members member ON member.id = progress.crew_member_id
        JOIN private.crew_research_node_catalog node
          ON node.class_code = progress.class_code
         AND node.rank = progress.rank
         AND node.node_index = progress.node_index'
  );

  v_old := 'knowledge.knowledge_type = ''resource_discovery''';
  v_count := (length(v_definition)-length(replace(v_definition,v_old,'')))/length(v_old);
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'UNEXPECTED_PROBE_KNOWLEDGE_TYPE_COUNT: %',v_count;
  END IF;
  v_definition := replace(v_definition,v_old,'progress.status = ''unlocked''');

  v_old := 'knowledge.knowledge_code = profile.good_code';
  v_count := (length(v_definition)-length(replace(v_definition,v_old,'')))/length(v_old);
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'UNEXPECTED_PROBE_KNOWLEDGE_CODE_COUNT: %',v_count;
  END IF;
  v_definition := replace(
    v_definition,
    v_old,
    'node.reward_definition->''resource_discovery'' @> jsonb_build_array(profile.good_code)'
  );

  v_old := '          AND knowledge.source_rank = 1
          AND knowledge.source_node_index = 1
          AND knowledge.source_class_code = CASE profile.good_code';
  v_count := (length(v_definition)-length(replace(v_definition,v_old,'')))/length(v_old);
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'UNEXPECTED_PROBE_SOURCE_NODE_FILTER_COUNT: %',v_count;
  END IF;
  v_definition := replace(
    v_definition,
    v_old,
    '          AND progress.class_code = CASE profile.good_code'
  );

  EXECUTE v_definition;
END
$patch_probe_gate$;

DO $verify$
DECLARE
  v_total integer;
  v_bad integer;
BEGIN
  SELECT count(*) INTO v_total
  FROM public.goods
  WHERE mineral_rarity IS NOT NULL;

  IF v_total <> 66 THEN
    RAISE EXCEPTION 'EXPECTED_66_MINERALS_GOT_%',v_total;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.goods
    WHERE mineral_rarity IS NOT NULL
    GROUP BY generation,mineral_rarity
    HAVING count(*) <> CASE mineral_rarity
      WHEN 'common' THEN 6
      WHEN 'rare' THEN 4
      WHEN 'epic' THEN 1
    END
  ) THEN
    RAISE EXCEPTION 'MINERAL_RARITY_DISTRIBUTION_INVALID';
  END IF;

  SELECT count(*) INTO v_bad
  FROM public.goods good
  WHERE good.mineral_rarity IS NOT NULL
    AND NOT EXISTS (
      SELECT 1
      FROM private.probe_resource_discovery_profiles profile
      WHERE profile.good_code=good.code
    );

  IF v_bad <> 0 THEN
    RAISE EXCEPTION 'MINERALS_WITHOUT_PROBE_PROFILES: %',v_bad;
  END IF;

  SELECT count(*) INTO v_bad
  FROM public.goods good
  WHERE good.mineral_rarity IS NOT NULL
    AND NOT EXISTS (
      SELECT 1
      FROM private.crew_research_node_catalog node
      WHERE node.class_code='science'
        AND node.reward_definition->'resource_discovery'
          @> jsonb_build_array(good.code)
    );

  IF v_bad <> 0 THEN
    RAISE EXCEPTION 'MINERALS_WITHOUT_RESEARCH_UNLOCK: %',v_bad;
  END IF;
END
$verify$;

NOTIFY pgrst,'reload schema';
