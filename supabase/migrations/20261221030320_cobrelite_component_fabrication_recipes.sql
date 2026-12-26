
ALTER TABLE private.ship_fabrication_recipe_catalog
  ADD COLUMN IF NOT EXISTS seconds_per_output_unit numeric(8,3) NOT NULL DEFAULT 6;

ALTER TABLE private.ship_fabrication_recipe_catalog
  DROP CONSTRAINT IF EXISTS ship_fabrication_recipe_catalog_seconds_per_output_unit_check;

ALTER TABLE private.ship_fabrication_recipe_catalog
  ADD CONSTRAINT ship_fabrication_recipe_catalog_seconds_per_output_unit_check
  CHECK (seconds_per_output_unit > 0 AND seconds_per_output_unit <= 3600);

ALTER TABLE private.ship_fabrication_jobs
  DROP CONSTRAINT IF EXISTS ship_fabrication_jobs_seconds_per_unit_check;

ALTER TABLE private.ship_fabrication_jobs
  ADD CONSTRAINT ship_fabrication_jobs_seconds_per_unit_check
  CHECK (seconds_per_unit > 0 AND seconds_per_unit <= 3600);

INSERT INTO public.goods (
  code, name, branch, category, functional_type, sales_channel,
  physical_state, quantity_unit, bulk_density_kg_m3, cargo_volume_m3,
  reference_price_credits, generation, discovery_class, market_buyable,
  fuel_type, food_units_per_item, water_units_per_item, probe_type
)
VALUES
  ('cobrelite_pipe', 'Tuberías de cobrelita', 'engineering', 'material', 'commodity', 'workshop',
   'discrete', 'unit', NULL, 0.002000000, 80, 1, NULL, false, NULL, NULL, NULL, NULL),
  ('cobrelite_screw', 'Tornillos de cobrelita', 'engineering', 'material', 'commodity', 'workshop',
   'discrete', 'unit', NULL, 0.000150000, 20, 1, NULL, false, NULL, NULL, NULL, NULL),
  ('cobrelite_plate', 'Placa de cobrelita', 'defense', 'material', 'commodity', 'workshop',
   'discrete', 'unit', NULL, 0.030000000, 2600, 1, NULL, false, NULL, NULL, NULL, NULL),
  ('engine_drip_retrofeeder', 'Retroalimentador de goteras', 'engineering', 'equipment', 'commodity', 'workshop',
   'discrete', 'unit', NULL, 0.200000000, 16400, 1, NULL, false, NULL, NULL, NULL, NULL)
ON CONFLICT (code) DO UPDATE
SET name = EXCLUDED.name,
    branch = EXCLUDED.branch,
    category = EXCLUDED.category,
    functional_type = EXCLUDED.functional_type,
    sales_channel = EXCLUDED.sales_channel,
    physical_state = EXCLUDED.physical_state,
    quantity_unit = EXCLUDED.quantity_unit,
    bulk_density_kg_m3 = EXCLUDED.bulk_density_kg_m3,
    cargo_volume_m3 = EXCLUDED.cargo_volume_m3,
    reference_price_credits = EXCLUDED.reference_price_credits,
    generation = EXCLUDED.generation,
    discovery_class = EXCLUDED.discovery_class,
    market_buyable = EXCLUDED.market_buyable,
    fuel_type = EXCLUDED.fuel_type,
    food_units_per_item = EXCLUDED.food_units_per_item,
    water_units_per_item = EXCLUDED.water_units_per_item,
    probe_type = EXCLUDED.probe_type;

INSERT INTO private.ship_fabrication_recipe_catalog (
  recipe_code, output_good_code, output_quantity, description, seconds_per_output_unit
)
VALUES
  ('cobrelite_pipe', 'cobrelite_pipe', 2,
   'Confecciona dos tuberías de cobrelita a partir de una barra de cobrelita y Petreoro.', 6),
  ('cobrelite_screw', 'cobrelite_screw', 10,
   'Confecciona diez tornillos de cobrelita a partir de una barra de cobrelita y Petreoro.', 6),
  ('cobrelite_plate', 'cobrelite_plate', 1,
   'Prensa veinte barras de cobrelita y Petreoro para obtener una placa de cobrelita.', 60),
  ('engine_drip_retrofeeder', 'engine_drip_retrofeeder', 1,
   'Ensambla un Retroalimentador de goteras con placas, tuberías y tornillos de cobrelita.', 300)
ON CONFLICT (recipe_code) DO UPDATE
SET output_good_code = EXCLUDED.output_good_code,
    output_quantity = EXCLUDED.output_quantity,
    description = EXCLUDED.description,
    seconds_per_output_unit = EXCLUDED.seconds_per_output_unit,
    updated_at = clock_timestamp();

DELETE FROM private.ship_fabrication_recipe_ingredients
WHERE recipe_code IN (
  'cobrelite_pipe', 'cobrelite_screw', 'cobrelite_plate', 'engine_drip_retrofeeder'
);

INSERT INTO private.ship_fabrication_recipe_ingredients (
  recipe_code, good_code, ingredient_quantity, storage_source
)
VALUES
  ('cobrelite_pipe', 'cobrelite_bar', 1, 'cargo'),
  ('cobrelite_pipe', 'petreoro', 1, 'reserve_tank'),
  ('cobrelite_screw', 'cobrelite_bar', 1, 'cargo'),
  ('cobrelite_screw', 'petreoro', 2, 'reserve_tank'),
  ('cobrelite_plate', 'cobrelite_bar', 20, 'cargo'),
  ('cobrelite_plate', 'petreoro', 5, 'reserve_tank'),
  ('engine_drip_retrofeeder', 'cobrelite_plate', 6, 'cargo'),
  ('engine_drip_retrofeeder', 'cobrelite_pipe', 5, 'cargo'),
  ('engine_drip_retrofeeder', 'cobrelite_screw', 20, 'cargo');

UPDATE private.crew_research_node_catalog
SET summary = 'La ingeniería fabrica tuberías y tornillos de cobrelita y ensambla el Retroalimentador de goteras.',
    reward_definition = jsonb_build_object(
      'recipes',
      jsonb_build_array('cobrelite_pipe', 'cobrelite_screw', 'engine_drip_retrofeeder')
    ),
    content_configured = true,
    updated_at = clock_timestamp()
WHERE class_code = 'engineering'
  AND rank = 1
  AND node_index = 1;

UPDATE private.crew_research_node_catalog
SET display_name = 'Placa de cobrelita',
    summary = 'Conocimiento inicial para fabricar placas de cobrelita destinadas al refuerzo estructural.',
    reward_definition = jsonb_build_object('recipes', jsonb_build_array('cobrelite_plate')),
    content_configured = true,
    updated_at = clock_timestamp()
WHERE class_code = 'defense'
  AND rank = 1
  AND node_index = 1;

DELETE FROM private.crew_member_knowledge
WHERE (source_class_code = 'engineering' AND source_rank = 1 AND source_node_index = 1
       AND knowledge_type = 'upgrade' AND knowledge_code = 'engine_leak_patch')
   OR (source_class_code = 'defense' AND source_rank = 1 AND source_node_index = 1
       AND knowledge_type = 'blueprint' AND knowledge_code = 'cobrelite_patch');

DO $backfill_new_component_recipes$
DECLARE
  v_member record;
BEGIN
  FOR v_member IN
    SELECT progress.crew_member_id, progress.class_code, progress.rank,
           progress.node_index, progress.unlocked_at
    FROM private.crew_research_node_progress progress
    WHERE progress.status = 'unlocked'
      AND progress.rank = 1
      AND progress.node_index = 1
      AND progress.class_code IN ('engineering', 'defense')
  LOOP
    PERFORM private.grant_crew_member_node_knowledge(
      v_member.crew_member_id,
      v_member.class_code,
      v_member.rank,
      v_member.node_index,
      COALESCE(v_member.unlocked_at, clock_timestamp())
    );
  END LOOP;
END;
$backfill_new_component_recipes$;

DO $update_fabrication_duration_functions$
DECLARE
  v_definition text;
  v_updated text;
BEGIN
  SELECT pg_get_functiondef('private.fabricate_ship_good(text,integer)'::regprocedure)
  INTO v_definition;

  v_updated := replace(
    v_definition,
    'round(6.0 * (1 - v_time_reduction / 100.0), 3)',
    'round(v_recipe.seconds_per_output_unit * v_recipe.output_quantity * (1 - v_time_reduction / 100.0), 3)'
  );
  IF v_updated = v_definition THEN
    RAISE EXCEPTION 'FABRICATION_DURATION_REPLACEMENT_NOT_FOUND: fabricate_ship_good';
  END IF;
  EXECUTE v_updated;

  SELECT pg_get_functiondef('private.get_ship_fabrication()'::regprocedure)
  INTO v_definition;

  v_updated := replace(
    v_definition,
    '6.0 * (1 - COALESCE((team.synergy->>''time_reduction_percent'')::numeric, 0) / 100.0)',
    'r.seconds_per_output_unit * r.output_quantity * (1 - COALESCE((team.synergy->>''time_reduction_percent'')::numeric, 0) / 100.0)'
  );
  IF v_updated = v_definition THEN
    RAISE EXCEPTION 'FABRICATION_DURATION_REPLACEMENT_NOT_FOUND: get_ship_fabrication';
  END IF;
  EXECUTE v_updated;
END;
$update_fabrication_duration_functions$;

NOTIFY pgrst, 'reload schema';
