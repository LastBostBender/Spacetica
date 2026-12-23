-- Gate specialized probe discoveries by the unlocked node knowledge of onboard crew.
-- The probe cycle probability, resource weights, quantities and ring profiles remain unchanged.

UPDATE private.crew_research_node_catalog
SET reward_definition = CASE node_code
  WHEN 'science_mineralogy_1' THEN
    jsonb_set(
      reward_definition,
      '{resource_discovery}',
      '["copper_ore","petreoro"]'::jsonb,
      true
    )
  WHEN 'agriculture_culinary_1' THEN
    jsonb_set(
      reward_definition,
      '{resource_discovery}',
      '["spatial_viscosity"]'::jsonb,
      true
    )
END,
updated_at = clock_timestamp()
WHERE node_code IN ('science_mineralogy_1','agriculture_culinary_1');

DO $refresh_unlocked_knowledge$
DECLARE
  v_member record;
  v_updated integer;
BEGIN
  SELECT count(*)::integer INTO v_updated
  FROM private.crew_research_node_catalog
  WHERE node_code IN ('science_mineralogy_1','agriculture_culinary_1')
    AND reward_definition ? 'resource_discovery';
  IF v_updated <> 2 THEN
    RAISE EXCEPTION 'EXPECTED_TWO_PROBE_DISCOVERY_NODE_REWARDS, GOT %', v_updated;
  END IF;

  DELETE FROM private.crew_member_knowledge
  WHERE source_class_code IN ('science','agriculture')
    AND source_rank = 1
    AND source_node_index = 1;

  FOR v_member IN
    SELECT progress.crew_member_id, progress.class_code,
           progress.rank, progress.node_index, progress.unlocked_at
    FROM private.crew_research_node_progress progress
    WHERE progress.class_code IN ('science','agriculture')
      AND progress.rank = 1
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
$refresh_unlocked_knowledge$;

-- Patch the existing weighted draw in place: only specialized goods require
-- the corresponding onboard node knowledge. Water and other general goods
-- remain eligible under their existing ring profiles.
DO $patch_probe_sampling$
DECLARE
  v_definition text;
  v_original text;
  v_predicate text := $predicate$
    AND (
      profile.good_code NOT IN ('copper_ore','petreoro','spatial_viscosity')
      OR EXISTS (
        SELECT 1
        FROM private.crew_member_knowledge knowledge
        JOIN public.crew_members member
          ON member.id = knowledge.crew_member_id
        WHERE member.owner_player_id = uid
          AND member.assigned_ship_id = p_ship_id
          AND member.status = 'onboard'
          AND knowledge.knowledge_type = 'resource_discovery'
          AND knowledge.knowledge_code = profile.good_code
          AND knowledge.source_rank = 1
          AND knowledge.source_node_index = 1
          AND knowledge.source_class_code = CASE profile.good_code
            WHEN 'spatial_viscosity' THEN 'agriculture'
            ELSE 'science'
          END
      )
    )
  $predicate$;
  v_occurrences integer;
BEGIN
  SELECT pg_get_functiondef(
    'private.process_probe_sampling_cycles(uuid)'::regprocedure
  ) INTO v_definition;

  v_original := v_definition;
  v_occurrences := (
    length(v_definition)
    - length(replace(
        v_definition,
        'WHERE profile.ring_index=probe.deployed_ring_index',
        ''
      ))
  ) / length('WHERE profile.ring_index=probe.deployed_ring_index');

  IF v_occurrences <> 2 THEN
    RAISE EXCEPTION 'UNEXPECTED_PROBE_WEIGHTED_DRAW_SHAPE, OCCURRENCES=%',
      v_occurrences;
  END IF;

  v_definition := replace(
    v_definition,
    'WHERE profile.ring_index=probe.deployed_ring_index',
    'WHERE profile.ring_index=probe.deployed_ring_index' || v_predicate
  );

  IF v_definition = v_original THEN
    RAISE EXCEPTION 'PROBE_DISCOVERY_ELIGIBILITY_PATCH_NOT_APPLIED';
  END IF;

  EXECUTE v_definition;
END
$patch_probe_sampling$;

NOTIFY pgrst, 'reload schema';
