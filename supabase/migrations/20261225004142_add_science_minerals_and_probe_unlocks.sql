-- Add the first complete mineral prospecting progression and its probe gates.
-- Minerals remain raw science commodities; no fabrication recipes or market purchases are added.

INSERT INTO public.goods (
  code, name, branch, cargo_volume_m3, reference_price_credits,
  functional_type, fuel_type, sales_channel, category,
  food_units_per_item, water_units_per_item, generation,
  physical_state, quantity_unit, bulk_density_kg_m3,
  probe_type, discovery_class, market_buyable
)
VALUES
  ('chatarix','Chatarix','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,1,'solid','kg',2000,NULL,'raw',false),
  ('norbio','Ñorbio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,2,'solid','kg',2000,NULL,'raw',false),
  ('tragoluz','Tragoluz','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,2,'solid','kg',2000,NULL,'raw',false),
  ('fulgorcio','Fulgorcio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,3,'solid','kg',2000,NULL,'raw',false),
  ('escarchon','Escarchón','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,3,'solid','kg',2000,NULL,'raw',false),
  ('sombrerio','Sombrerio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,4,'solid','kg',2000,NULL,'raw',false),
  ('pedorio','Pedorio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,4,'solid','kg',2000,NULL,'raw',false),
  ('zumbalita','Zumbalita','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,4,'solid','kg',2000,NULL,'raw',false),
  ('chisporon','Chisporón','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,4,'solid','kg',2000,NULL,'raw',false),
  ('solomio','Solomio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,5,'solid','kg',2000,NULL,'raw',false),
  ('mordeluz','Mordeluz','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,5,'solid','kg',2000,NULL,'raw',false),
  ('revoltio','Revoltio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,5,'solid','kg',2000,NULL,'raw',false),
  ('tardalio','Tardalio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,5,'solid','kg',2000,NULL,'raw',false),
  ('pompurio','Pompurio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,6,'solid','kg',2000,NULL,'raw',false),
  ('raroxido','Raróxido','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,6,'solid','kg',2000,NULL,'raw',false),
  ('estropicio','Estropicio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,6,'solid','kg',2000,NULL,'raw',false),
  ('mugrelula','Mugrélula','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,6,'solid','kg',2000,NULL,'raw',false),
  ('nambrio','Ñambrio','science',0.000500000,8,'commodity',NULL,'market','material',NULL,NULL,6,'solid','kg',2000,NULL,'raw',false)
ON CONFLICT (code) DO UPDATE SET
  name=EXCLUDED.name, branch=EXCLUDED.branch, cargo_volume_m3=EXCLUDED.cargo_volume_m3,
  reference_price_credits=EXCLUDED.reference_price_credits,
  functional_type=EXCLUDED.functional_type, fuel_type=NULL,
  sales_channel=EXCLUDED.sales_channel, category=EXCLUDED.category,
  generation=EXCLUDED.generation, physical_state=EXCLUDED.physical_state,
  quantity_unit=EXCLUDED.quantity_unit, bulk_density_kg_m3=EXCLUDED.bulk_density_kg_m3,
  probe_type=NULL, discovery_class='raw', market_buyable=false;

-- Every mineral can occur in its generation's three-ring window, bounded by the
-- six configured rings. Quantities and cargo density follow the existing copper-ore
-- baseline; no discovery probabilities or sampling-cycle mechanics are changed.
INSERT INTO private.probe_resource_discovery_profiles (
  good_code, ring_index, selection_weight, quantity_min, quantity_max
)
SELECT g.code, ring.ring_index, 50,
       CASE ring.ring_index WHEN 1 THEN 100 WHEN 2 THEN 250 ELSE 500 END,
       CASE ring.ring_index WHEN 1 THEN 450 WHEN 2 THEN 800 ELSE 1200 END
FROM public.goods g
CROSS JOIN LATERAL generate_series(
  g.generation::integer, LEAST(6,g.generation::integer+2)
) AS ring(ring_index)
WHERE g.code IN (
  'chatarix','norbio','tragoluz','fulgorcio','escarchon','sombrerio',
  'pedorio','zumbalita','chisporon','solomio','mordeluz','revoltio',
  'tardalio','pompurio','raroxido','estropicio','mugrelula','nambrio'
)
ON CONFLICT (good_code,ring_index) DO UPDATE SET
  selection_weight=EXCLUDED.selection_weight,
  quantity_min=EXCLUDED.quantity_min,
  quantity_max=EXCLUDED.quantity_max,
  updated_at=clock_timestamp();

-- Attach each mineral to its agreed sequential science node.
WITH unlocks(good_code, rank, node_index, display_name) AS (
  VALUES
    ('chatarix',1,3,'Prospección de Chatarix'),
    ('norbio',2,2,'Prospección de Ñorbio'),
    ('tragoluz',2,5,'Prospección de Tragoluz'),
    ('fulgorcio',3,3,'Prospección de Fulgorcio'),
    ('escarchon',3,6,'Prospección de Escarchón'),
    ('sombrerio',4,2,'Prospección de Sombrerio'),
    ('pedorio',4,5,'Prospección de Pedorio'),
    ('zumbalita',4,8,'Prospección de Zumbalita'),
    ('chisporon',4,11,'Prospección de Chisporón'),
    ('solomio',5,3,'Prospección de Solomio'),
    ('mordeluz',5,6,'Prospección de Mordeluz'),
    ('revoltio',5,9,'Prospección de Revoltio'),
    ('tardalio',5,12,'Prospección de Tardalio'),
    ('pompurio',6,2,'Prospección de Pompurio'),
    ('raroxido',6,5,'Prospección de Raróxido'),
    ('estropicio',6,8,'Prospección de Estropicio'),
    ('mugrelula',6,11,'Prospección de Mugrélula'),
    ('nambrio',6,14,'Prospección de Ñambrio')
)
UPDATE private.crew_research_node_catalog node
SET display_name=unlocks.display_name,
    summary='Desbloquea el hallazgo de ' || (SELECT name FROM public.goods WHERE code=unlocks.good_code) || ' mediante sondas.',
    reward_definition=jsonb_set(
      COALESCE(node.reward_definition,'{}'::jsonb),
      '{resource_discovery}',
      CASE
        WHEN COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
             @> jsonb_build_array(unlocks.good_code)
          THEN COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
        ELSE COALESCE(node.reward_definition->'resource_discovery','[]'::jsonb)
             || jsonb_build_array(unlocks.good_code)
      END,
      true
    ),
    content_configured=true,
    updated_at=clock_timestamp()
FROM unlocks
WHERE node.class_code='science'
  AND node.rank=unlocks.rank
  AND node.node_index=unlocks.node_index;

-- Existing crew members who already unlocked one of these nodes receive its
-- corresponding knowledge, matching the existing node-knowledge backfill pattern.
DO $backfill$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT progress.crew_member_id, progress.rank, progress.node_index,
           progress.unlocked_at
    FROM private.crew_research_node_progress progress
    JOIN public.crew_members member ON member.id=progress.crew_member_id
    WHERE progress.class_code='science'
      AND progress.status='unlocked'
      AND (
        (progress.rank=1 AND progress.node_index=3) OR
        (progress.rank=2 AND progress.node_index IN (2,5)) OR
        (progress.rank=3 AND progress.node_index IN (3,6)) OR
        (progress.rank=4 AND progress.node_index IN (2,5,8,11)) OR
        (progress.rank=5 AND progress.node_index IN (3,6,9,12)) OR
        (progress.rank=6 AND progress.node_index IN (2,5,8,11,14))
      )
  LOOP
    PERFORM private.grant_crew_member_node_knowledge(
      r.crew_member_id,'science'::text,r.rank::smallint,
      r.node_index::smallint,COALESCE(r.unlocked_at,clock_timestamp())
    );
  END LOOP;
END;
$backfill$;

-- Make all raw science minerals subject to the same onboard-scientist research
-- gate as copper ore, without changing the probe's cycle, probability or yield logic.
DO $patch_probe_gate$
DECLARE
  v_definition text;
  v_old text := $$profile.good_code NOT IN ('copper_ore','petreoro','spatial_viscosity')$$;
  v_new text := $$(NOT (
      profile.good_code IN ('copper_ore','petreoro','spatial_viscosity')
      OR EXISTS (
        SELECT 1 FROM public.goods eligible_good
        WHERE eligible_good.code=profile.good_code
          AND eligible_good.discovery_class='raw'
          AND eligible_good.branch='science'
          AND eligible_good.category='material'
      )
    ))$$;
BEGIN
  SELECT pg_get_functiondef('private.process_probe_sampling_cycles(uuid)'::regprocedure)
  INTO v_definition;
  IF v_definition IS NULL THEN
    RAISE EXCEPTION 'PROBE_SAMPLING_FUNCTION_NOT_FOUND';
  END IF;
  IF length(v_definition)-length(replace(v_definition,v_old,'')) <> 2*length(v_old) THEN
    RAISE EXCEPTION 'UNEXPECTED_PROBE_GATE_DEFINITION';
  END IF;
  v_definition := replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END;
$patch_probe_gate$;

NOTIFY pgrst,'reload schema';
