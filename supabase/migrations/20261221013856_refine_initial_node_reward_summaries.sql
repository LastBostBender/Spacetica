-- Keep narrative summaries separate from the structured reward row.
UPDATE private.crew_research_node_catalog
SET summary = CASE class_code
  WHEN 'agriculture' THEN 'La cocina orbital empieza por entender cómo responde la Viscosidad espacial a los procesos de deshidratación.'
  WHEN 'engineering' THEN 'En el vacío, una fuga pequeña puede dejarte sin motor. La ingeniería empieza por anticiparse.'
END,
updated_at = clock_timestamp()
WHERE rank = 1
  AND node_index = 1
  AND class_code IN ('agriculture','engineering');
