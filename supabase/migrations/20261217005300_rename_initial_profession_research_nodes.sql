
UPDATE private.crew_research_node_catalog
SET display_name = CASE class_code
  WHEN 'science' THEN 'Rocólogo I'
  WHEN 'agriculture' THEN 'Ayudante de cocina'
  WHEN 'warfare' THEN '"Disparar, después preguntar"'
END,
updated_at = clock_timestamp()
WHERE rank = 1
  AND node_index = 1
  AND class_code IN ('science', 'agriculture', 'warfare');

NOTIFY pgrst, 'reload schema';
