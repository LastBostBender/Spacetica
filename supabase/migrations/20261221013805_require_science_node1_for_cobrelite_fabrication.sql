-- Restrict cobrelite-bar recipe knowledge to the scientist's generation-I node 1.
-- Apply the same source requirement to workshop availability, specialist selection,
-- and the authoritative fabrication RPC.
DO $enforce_science_reward$
DECLARE
  v_definition text;
  v_original text;
BEGIN
  SELECT pg_get_functiondef(
    'private.ship_has_active_crew_knowledge(uuid,text,text)'::regprocedure
  ) INTO v_definition;
  v_original := v_definition;
  v_definition := replace(
    v_definition,
    E'      AND k.knowledge_type = p_knowledge_type\n      AND k.knowledge_code = p_knowledge_code',
    E'      AND k.knowledge_type = p_knowledge_type\n      AND k.knowledge_code = p_knowledge_code\n      AND (\n        p_knowledge_type <> ''recipe''\n        OR p_knowledge_code <> ''cobrelite_bar''\n        OR (\n          m.class_code = ''science''\n          AND k.source_class_code = ''science''\n          AND k.source_rank = 1\n          AND k.source_node_index = 1\n        )\n      )'
  );
  IF v_definition = v_original THEN
    RAISE EXCEPTION 'SCIENCE_RECIPE_ACCESS_GUARD_NOT_PATCHED';
  END IF;
  EXECUTE v_definition;

  SELECT pg_get_functiondef(
    'private.fabricate_ship_good(text,integer)'::regprocedure
  ) INTO v_definition;
  v_original := v_definition;
  v_definition := replace(
    v_definition,
    E'    AND knowledge.knowledge_type=''recipe''\n    AND knowledge.knowledge_code=v_recipe.recipe_code',
    E'    AND knowledge.knowledge_type=''recipe''\n    AND knowledge.knowledge_code=v_recipe.recipe_code\n    AND (\n      v_recipe.recipe_code <> ''cobrelite_bar''\n      OR (\n        member.class_code = ''science''\n        AND knowledge.source_class_code = ''science''\n        AND knowledge.source_rank = 1\n        AND knowledge.source_node_index = 1\n      )\n    )'
  );
  IF v_definition = v_original THEN
    RAISE EXCEPTION 'SCIENCE_FABRICATION_SPECIALIST_GUARD_NOT_PATCHED';
  END IF;
  EXECUTE v_definition;

  SELECT pg_get_functiondef(
    'private.get_ship_fabrication()'::regprocedure
  ) INTO v_definition;
  v_original := v_definition;
  v_definition := replace(
    v_definition,
    E'        WHERE member.owner_player_id=v_uid AND member.assigned_ship_id=v_ship.id\n          AND member.status=''onboard'' AND knowledge.knowledge_type=''recipe''\n          AND knowledge.knowledge_code=r.recipe_code\n        ORDER BY member.hired_at,member.id LIMIT 1',
    E'        WHERE member.owner_player_id=v_uid AND member.assigned_ship_id=v_ship.id\n          AND member.status=''onboard'' AND knowledge.knowledge_type=''recipe''\n          AND knowledge.knowledge_code=r.recipe_code\n          AND (\n            r.recipe_code <> ''cobrelite_bar''\n            OR (\n              member.class_code = ''science''\n              AND knowledge.source_class_code = ''science''\n              AND knowledge.source_rank = 1\n              AND knowledge.source_node_index = 1\n            )\n          )\n        ORDER BY member.hired_at,member.id LIMIT 1'
  );
  IF v_definition = v_original THEN
    RAISE EXCEPTION 'SCIENCE_FABRICATION_SPECIALIST_DISPLAY_GUARD_NOT_PATCHED';
  END IF;
  EXECUTE v_definition;
END
$enforce_science_reward$;

NOTIFY pgrst, 'reload schema';
