
DO $migration$
DECLARE
  v_definition text;
  v_original text;
BEGIN
  v_original := 'PERFORM private.process_planetary_travel_ticks(current_player_id);';
  v_definition := pg_get_functiondef('private.start_planetary_travel(smallint)'::regprocedure);
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'PLANETARY_TRAVEL_SYNC_ANCHOR_NOT_FOUND';
  END IF;
  v_definition := replace(
    v_definition,
    v_original,
    v_original || E'\n\n  PERFORM private.process_food_consumption_ticks(current_player_id);'
  );
  EXECUTE v_definition;

  v_original := 'PERFORM private.process_interplanetary_travel_ticks(current_player_id);';
  v_definition := pg_get_functiondef('private.start_interplanetary_travel(text)'::regprocedure);
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'INTERPLANETARY_TRAVEL_SYNC_ANCHOR_NOT_FOUND';
  END IF;
  v_definition := replace(
    v_definition,
    v_original,
    v_original || E'\n\n  PERFORM private.process_food_consumption_ticks(current_player_id);'
  );
  EXECUTE v_definition;
END;
$migration$;
