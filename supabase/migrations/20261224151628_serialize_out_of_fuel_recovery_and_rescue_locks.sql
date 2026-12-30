DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.prepare_ship_supply_refill(uuid)'::regprocedure);
  v_old := '  -- Lock the trip and ship only after settlement so SKIP LOCKED processors' || chr(10)
    || '  -- do not skip the trip currently being prepared for a manual transfer.' || chr(10)
    || '  IF v_travel_type = ''planetary'' THEN' || chr(10)
    || '    SELECT t.completed_at, t.status' || chr(10)
    || '    INTO v_completed_at, v_trip_status' || chr(10)
    || '    FROM public.ship_planetary_travels AS t' || chr(10)
    || '    JOIN public.ships AS s ON s.id = t.ship_id' || chr(10)
    || '    WHERE t.id = v_trip_id' || chr(10)
    || '      AND s.id = v_ship_id' || chr(10)
    || '    FOR UPDATE OF t, s;' || chr(10)
    || '  ELSE' || chr(10)
    || '    SELECT t.completed_at, t.status' || chr(10)
    || '    INTO v_completed_at, v_trip_status' || chr(10)
    || '    FROM public.ship_interplanetary_travels AS t' || chr(10)
    || '    JOIN public.ships AS s ON s.id = t.ship_id' || chr(10)
    || '    WHERE t.id = v_trip_id' || chr(10)
    || '      AND s.id = v_ship_id' || chr(10)
    || '    FOR UPDATE OF t, s;' || chr(10)
    || '  END IF;';
  v_new := '  -- Lock ship first, then its trip, matching rescue-expiry lock order.' || chr(10)
    || '  PERFORM 1 FROM public.ships AS s' || chr(10)
    || '  WHERE s.id = v_ship_id AND s.player_id = p_player_id' || chr(10)
    || '  FOR UPDATE;' || chr(10)
    || '  IF NOT FOUND THEN RAISE EXCEPTION ''SHIP_NOT_FOUND'' USING ERRCODE = ''P0002''; END IF;' || chr(10)
    || '  IF v_travel_type = ''planetary'' THEN' || chr(10)
    || '    SELECT t.completed_at, t.status INTO v_completed_at, v_trip_status' || chr(10)
    || '    FROM public.ship_planetary_travels AS t' || chr(10)
    || '    WHERE t.id = v_trip_id AND t.ship_id = v_ship_id FOR UPDATE;' || chr(10)
    || '  ELSE' || chr(10)
    || '    SELECT t.completed_at, t.status INTO v_completed_at, v_trip_status' || chr(10)
    || '    FROM public.ship_interplanetary_travels AS t' || chr(10)
    || '    WHERE t.id = v_trip_id AND t.ship_id = v_ship_id FOR UPDATE;' || chr(10)
    || '  END IF;';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'SUPPLY_REFILL_LOCK_ORDER_MARKER_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.process_expired_ship_rescue_missions()'::regprocedure);
  v_old := '  v_mission public.ship_rescue_missions%ROWTYPE;' || chr(10)
    || '  v_landed_planet smallint;';
  v_new := '  v_mission public.ship_rescue_missions%ROWTYPE;' || chr(10)
    || '  v_trip_lock uuid;' || chr(10)
    || '  v_landed_planet smallint;';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'RESCUE_EXPIRY_TRIP_LOCK_DECLARATION_MARKER_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := '    SELECT r.id, r.ship_id';
  v_new := '    SELECT r.id, r.ship_id, r.travel_id, r.interplanetary_travel_id';
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'RESCUE_EXPIRY_CANDIDATE_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := '    IF NOT FOUND THEN CONTINUE; END IF;' || chr(10) || chr(10)
    || '    SELECT r.* INTO v_mission';
  v_new := '    IF NOT FOUND THEN CONTINUE; END IF;' || chr(10) || chr(10)
    || '    IF v_candidate.travel_id IS NOT NULL THEN' || chr(10)
    || '      SELECT t.id INTO v_trip_lock FROM public.ship_planetary_travels AS t' || chr(10)
    || '      WHERE t.id = v_candidate.travel_id FOR UPDATE SKIP LOCKED;' || chr(10)
    || '    ELSE' || chr(10)
    || '      SELECT t.id INTO v_trip_lock FROM public.ship_interplanetary_travels AS t' || chr(10)
    || '      WHERE t.id = v_candidate.interplanetary_travel_id FOR UPDATE SKIP LOCKED;' || chr(10)
    || '    END IF;' || chr(10)
    || '    IF NOT FOUND THEN CONTINUE; END IF;' || chr(10) || chr(10)
    || '    SELECT r.* INTO v_mission';
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'RESCUE_EXPIRY_LOCK_ORDER_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END
$migration$;