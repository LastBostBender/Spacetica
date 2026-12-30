UPDATE private.crew_research_node_catalog
SET display_name = CASE class_code
  WHEN 'engineering' THEN 'Con cinta y fe'
  WHEN 'defense' THEN 'Por si acaso, parche'
END,
updated_at = clock_timestamp()
WHERE rank = 1
  AND node_index = 1
  AND class_code IN ('engineering', 'defense');

NOTIFY pgrst, 'reload schema';
