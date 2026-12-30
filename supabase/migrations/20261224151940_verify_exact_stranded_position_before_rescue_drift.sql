DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.process_expired_ship_rescue_missions()'::regprocedure);

  v_old := 'AND v_ship.space_x IS NOT NULL AND v_ship.space_y IS NOT NULL';
  v_new := 'AND v_mission.position_x IS NOT NULL AND v_mission.position_y IS NOT NULL' || chr(10)
    || '          AND v_ship.space_x = v_mission.position_x AND v_ship.space_y = v_mission.position_y';
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'PLANETARY_RESCUE_POSITION_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := 'AND v_ship.local_zone_side IS NOT NULL';
  v_new := 'AND v_ship.local_zone_side = v_mission.side';
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'INTERPLANETARY_RESCUE_SIDE_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := 'AND v_ship.local_zone_coordinate IS NOT NULL';
  v_new := 'AND v_ship.local_zone_coordinate = v_mission.coordinate';
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'INTERPLANETARY_RESCUE_COORDINATE_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  EXECUTE v_definition;
END
$migration$;