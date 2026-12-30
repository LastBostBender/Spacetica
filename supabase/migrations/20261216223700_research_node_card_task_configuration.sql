
-- Research node card semantics: the copperlite-bar output is a recipe,
-- and the next science node improves it after 300 genuinely fabricated bars.

DO $recipe_knowledge$
DECLARE
  v_definition text;
  v_original text;
BEGIN
  SELECT pg_get_functiondef(
    'private.grant_crew_member_node_knowledge(uuid,text,smallint,smallint,timestamptz)'::regprocedure
  ) INTO v_definition;

  v_original := v_definition;
  v_definition := replace(
    v_definition,
    'WHEN v_entry.key = ''submodule_families'' THEN ''submodule_family''',
    'WHEN v_entry.key = ''submodule_families'' THEN ''submodule_family''
        WHEN v_entry.key = ''recipes'' THEN ''recipe'''
  );

  IF v_definition = v_original THEN
    RAISE EXCEPTION 'RECIPE_KNOWLEDGE_MAPPING_NOT_FOUND';
  END IF;

  EXECUTE v_definition;
END;
$recipe_knowledge$;

UPDATE private.crew_research_node_catalog
SET summary = 'El cobre deja de ser una piedra con aspiraciones: ya puede convertirse en barras de cobrelita.',
    reward_definition =
      (reward_definition - 'blueprints')
      || jsonb_build_object('recipes', COALESCE(reward_definition -> 'blueprints', '[]'::jsonb)),
    updated_at = clock_timestamp()
WHERE class_code = 'science'
  AND rank = 1
  AND node_index = 1
  AND reward_definition ? 'blueprints'
  AND reward_definition -> 'blueprints' @> '["cobrelite_bar"]'::jsonb;

UPDATE private.crew_member_knowledge
SET knowledge_type = 'recipe',
    knowledge_definition = jsonb_build_object(
      'recipe_code', 'cobrelite_bar',
      'source_node_code', 'science_mineralogy_1'
    )
WHERE source_class_code = 'science'
  AND source_rank = 1
  AND source_node_index = 1
  AND knowledge_type = 'blueprint'
  AND knowledge_code = 'cobrelite_bar';

UPDATE private.crew_research_node_catalog
SET display_name = 'Metalurgia de cobrelita',
    summary = 'El cobre entra con complejo de mineral y sale convertido en barra. El laboratorio exige 300.',
    work_units_required = 300,
    learning_seconds = CASE WHEN learning_seconds > 0 THEN learning_seconds ELSE 600 END,
    goods_requirements = '[]'::jsonb,
    reward_definition = '{"updates":["cobrelite_bar"]}'::jsonb,
    content_configured = true,
    task_requirements_configured = true,
    work_requirements_configured = true,
    goods_requirements_configured = true,
    updated_at = clock_timestamp()
WHERE class_code = 'science'
  AND rank = 1
  AND node_index = 2;

DELETE FROM private.crew_research_node_task_requirements
WHERE class_code = 'science'
  AND rank = 1
  AND node_index = 2;

INSERT INTO private.crew_research_node_task_requirements(
  class_code, rank, node_index, good_code, work_units_per_item
)
VALUES ('science', 1, 2, 'cobrelite_bar', 1);

DO $refresh_science_progress$
DECLARE
  v_member_id uuid;
BEGIN
  FOR v_member_id IN
    SELECT id
    FROM public.crew_members
    WHERE class_code = 'science'
  LOOP
    PERFORM private.refresh_crew_research_progress(v_member_id);
  END LOOP;
END;
$refresh_science_progress$;

NOTIFY pgrst, 'reload schema';
