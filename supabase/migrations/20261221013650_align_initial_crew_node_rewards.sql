-- Align each generation-I node-1 reward with its intended crew contribution.
-- Refresh existing per-crew knowledge so previously unlocked nodes match the corrected catalog.
DO $reward_function$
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
    'WHEN v_entry.key = ''recipes'' THEN ''recipe''',
    'WHEN v_entry.key = ''recipes'' THEN ''recipe''
        WHEN v_entry.key = ''upgrades'' THEN ''upgrade'''
  );

  IF v_definition = v_original THEN
    RAISE EXCEPTION 'UPGRADE_KNOWLEDGE_MAPPING_NOT_FOUND';
  END IF;

  EXECUTE v_definition;
END
$reward_function$;

DO $node_rewards$
DECLARE
  v_updated integer;
  v_member record;
BEGIN
  UPDATE private.crew_research_node_catalog
  SET reward_definition = CASE class_code
    WHEN 'agriculture' THEN '{"recipes":["freeze_dried_protein"]}'::jsonb
    WHEN 'warfare' THEN '{"blueprints":["cobrelite_ammunition"]}'::jsonb
    WHEN 'defense' THEN '{"blueprints":["cobrelite_patch"]}'::jsonb
    WHEN 'science' THEN '{"recipes":["cobrelite_bar"]}'::jsonb
    WHEN 'engineering' THEN '{"upgrades":["engine_leak_patch"]}'::jsonb
  END,
  updated_at = clock_timestamp()
  WHERE rank = 1
    AND node_index = 1
    AND class_code IN ('agriculture','warfare','defense','science','engineering');

  GET DIAGNOSTICS v_updated = ROW_COUNT;
  IF v_updated <> 5 THEN
    RAISE EXCEPTION 'EXPECTED_FIVE_INITIAL_NODE_REWARDS_UPDATED, GOT %', v_updated;
  END IF;

  DELETE FROM private.crew_member_knowledge
  WHERE source_rank = 1
    AND source_node_index = 1
    AND source_class_code IN ('agriculture','warfare','defense','science','engineering');

  FOR v_member IN
    SELECT progress.crew_member_id, progress.class_code,
           progress.rank, progress.node_index, progress.unlocked_at
    FROM private.crew_research_node_progress progress
    WHERE progress.rank = 1
      AND progress.node_index = 1
      AND progress.status = 'unlocked'
  LOOP
    PERFORM private.grant_crew_member_node_knowledge(
      v_member.crew_member_id,
      v_member.class_code,
      v_member.rank,
      v_member.node_index,
      v_member.unlocked_at
    );
  END LOOP;
END
$node_rewards$;

NOTIFY pgrst, 'reload schema';
