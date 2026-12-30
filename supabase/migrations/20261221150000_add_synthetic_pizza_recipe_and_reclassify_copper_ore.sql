-- Add the synthetic pizza recipe to the existing generation-I Agriculture node.
INSERT INTO private.ship_fabrication_recipe_catalog (
  recipe_code, output_good_code, output_quantity, description, seconds_per_output_unit
)
VALUES (
  'synthetic_pizza', 'synthetic_pizza', 1,
  'Prepara una pizza sintética con proteína liofilizada y agua.', 6
)
ON CONFLICT (recipe_code) DO UPDATE
SET output_good_code = EXCLUDED.output_good_code,
    output_quantity = EXCLUDED.output_quantity,
    description = EXCLUDED.description,
    seconds_per_output_unit = EXCLUDED.seconds_per_output_unit,
    updated_at = clock_timestamp();

DELETE FROM private.ship_fabrication_recipe_ingredients
WHERE recipe_code = 'synthetic_pizza';

INSERT INTO private.ship_fabrication_recipe_ingredients (
  recipe_code, good_code, ingredient_quantity, storage_source
)
VALUES
  ('synthetic_pizza', 'freeze_dried_protein', 2, 'cargo'),
  ('synthetic_pizza', 'water', 1, 'reserve_tank');

UPDATE private.crew_research_node_catalog
SET summary = 'Conocimiento inicial de cocina orbital para elaborar proteína liofilizada y pizza sintética.',
    reward_definition = jsonb_set(
      COALESCE(reward_definition, '{}'::jsonb),
      '{recipes}',
      CASE
        WHEN COALESCE(reward_definition->'recipes', '[]'::jsonb) @> '["synthetic_pizza"]'::jsonb
          THEN COALESCE(reward_definition->'recipes', '[]'::jsonb)
        ELSE COALESCE(reward_definition->'recipes', '[]'::jsonb) || '["synthetic_pizza"]'::jsonb
      END,
      true
    ),
    content_configured = true,
    updated_at = clock_timestamp()
WHERE class_code = 'agriculture' AND rank = 1 AND node_index = 1;

DO $backfill_synthetic_pizza_recipe$
DECLARE v_member record;
BEGIN
  FOR v_member IN
    SELECT progress.crew_member_id, progress.unlocked_at
    FROM private.crew_research_node_progress progress
    WHERE progress.class_code = 'agriculture'
      AND progress.rank = 1 AND progress.node_index = 1
      AND progress.status = 'unlocked'
  LOOP
    PERFORM private.grant_crew_member_node_knowledge(
      v_member.crew_member_id, 'agriculture', 1::smallint, 1::smallint,
      COALESCE(v_member.unlocked_at, clock_timestamp())
    );
  END LOOP;
END;
$backfill_synthetic_pizza_recipe$;

UPDATE public.goods
SET branch = 'science'
WHERE code = 'copper_ore' AND branch = 'mining';

NOTIFY pgrst, 'reload schema';
