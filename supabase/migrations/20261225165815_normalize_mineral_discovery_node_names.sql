-- Keep generated Science discovery node names consistent with the Roman-numeral
-- generation notation already used by configured research nodes.
UPDATE private.crew_research_node_catalog
SET display_name = format(
      'Prospección mineralógica %s-%s',
      CASE rank
        WHEN 1 THEN 'I'
        WHEN 2 THEN 'II'
        WHEN 3 THEN 'III'
        WHEN 4 THEN 'IV'
        WHEN 5 THEN 'V'
        WHEN 6 THEN 'VI'
      END,
      node_index
    ),
    updated_at=clock_timestamp()
WHERE class_code='science'
  AND display_name ~ '^Prospección mineralógica [2-6]-[0-9]+$';
