DO $$
DECLARE
  v_updated integer;
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM private.crew_research_node_task_requirements
    WHERE class_code='science'
      AND rank=1
      AND node_index=2
      AND good_code='cobrelite_bar'
      AND work_units_per_item=1
  ) THEN
    RAISE EXCEPTION 'EXPECTED_COBRELITE_BAR_RESEARCH_REQUIREMENT_NOT_FOUND';
  END IF;

  UPDATE private.crew_research_node_catalog
  SET work_units_required=500,
      summary='El cobre entra con complejo de mineral y sale convertido en barra. El laboratorio exige 500.',
      updated_at=clock_timestamp()
  WHERE class_code='science'
    AND rank=1
    AND node_index=2;

  GET DIAGNOSTICS v_updated = ROW_COUNT;
  IF v_updated <> 1 THEN
    RAISE EXCEPTION 'EXPECTED_ONE_SCIENCE_NODE_TO_BE_UPDATED, GOT %', v_updated;
  END IF;
END;
$$;
