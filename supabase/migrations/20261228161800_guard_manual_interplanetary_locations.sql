-- Keep a manually stopped planetary-flight location outside every docked-only
-- workflow, and clear its provenance whenever another system relocates the ship.

DO $patch_location_guards$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
  v_oid regprocedure;
BEGIN
  SELECT p.oid::regprocedure INTO v_oid
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='private' AND p.proname='process_interstellar_carrier_cycles_core'
  LIMIT 1;
  v_definition := pg_get_functiondef(v_oid);
  v_old := 'local_zone_trip_id = NULL';
  v_new := 'local_zone_trip_id = NULL, local_zone_planetary_trip_id = NULL';
  IF position(v_old IN v_definition)=0 THEN RAISE EXCEPTION 'CARRIER_CYCLE_LOCATION_CLEAR_NOT_FOUND'; END IF;
  v_definition := replace(v_definition,v_old,v_new);
  EXECUTE v_definition;

  SELECT p.oid::regprocedure INTO v_oid
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='private' AND p.proname='promote_interstellar_carrier_walkup_queue'
  LIMIT 1;
  v_definition := pg_get_functiondef(v_oid);
  v_old := 'OR s.local_zone_trip_id IS NOT NULL';
  v_new := 'OR s.local_zone_trip_id IS NOT NULL OR s.local_zone_planetary_trip_id IS NOT NULL';
  IF position(v_old IN v_definition)=0 THEN RAISE EXCEPTION 'CARRIER_QUEUE_PROMOTION_GUARD_NOT_FOUND'; END IF;
  EXECUTE replace(v_definition,v_old,v_new);

  SELECT p.oid::regprocedure INTO v_oid
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname='disembark_interstellar_carrier'
  LIMIT 1;
  v_definition := pg_get_functiondef(v_oid);
  v_old := 'OR ship_row.local_zone_trip_id IS NOT NULL THEN';
  v_new := 'OR ship_row.local_zone_trip_id IS NOT NULL OR ship_row.local_zone_planetary_trip_id IS NOT NULL THEN';
  IF position(v_old IN v_definition)=0 THEN RAISE EXCEPTION 'CARRIER_DISEMBARK_GUARD_NOT_FOUND'; END IF;
  EXECUTE replace(v_definition,v_old,v_new);

  SELECT p.oid::regprocedure INTO v_oid
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname='join_interstellar_carrier_walkup_queue'
  LIMIT 1;
  v_definition := pg_get_functiondef(v_oid);
  v_old := 'OR s.local_zone_trip_id IS NOT NULL THEN';
  v_new := 'OR s.local_zone_trip_id IS NOT NULL OR s.local_zone_planetary_trip_id IS NOT NULL THEN';
  IF position(v_old IN v_definition)=0 THEN RAISE EXCEPTION 'CARRIER_WALKUP_JOIN_GUARD_NOT_FOUND'; END IF;
  EXECUTE replace(v_definition,v_old,v_new);

  SELECT p.oid::regprocedure INTO v_oid
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='private' AND p.proname='try_board_interstellar_carrier_ship'
  LIMIT 1;
  v_definition := pg_get_functiondef(v_oid);
  v_old := 'OR ship_row.local_zone_trip_id IS NOT NULL THEN';
  v_new := 'OR ship_row.local_zone_trip_id IS NOT NULL OR ship_row.local_zone_planetary_trip_id IS NOT NULL THEN';
  IF position(v_old IN v_definition)=0 THEN RAISE EXCEPTION 'CARRIER_BOARDING_GUARD_NOT_FOUND'; END IF;
  EXECUTE replace(v_definition,v_old,v_new);

  SELECT p.oid::regprocedure INTO v_oid
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='private' AND p.proname='process_interstellar_carrier_reservation_boarding'
  LIMIT 1;
  v_definition := pg_get_functiondef(v_oid);
  v_old := 'AND ship_row.local_zone_trip_id IS NULL THEN';
  v_new := 'AND ship_row.local_zone_trip_id IS NULL AND ship_row.local_zone_planetary_trip_id IS NULL THEN';
  IF position(v_old IN v_definition)=0 THEN RAISE EXCEPTION 'CARRIER_RESERVATION_BOARDING_GUARD_NOT_FOUND'; END IF;
  EXECUTE replace(v_definition,v_old,v_new);

  SELECT p.oid::regprocedure INTO v_oid
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='private' AND p.proname='complete_ship_rescue_on_arrival'
  LIMIT 1;
  v_definition := pg_get_functiondef(v_oid);
  v_old := 'local_zone_trip_id = NULL';
  v_new := 'local_zone_trip_id = NULL, local_zone_planetary_trip_id = NULL';
  IF position(v_old IN v_definition)=0 THEN RAISE EXCEPTION 'SHIP_RESCUE_LOCATION_CLEAR_NOT_FOUND'; END IF;
  EXECUTE replace(v_definition,v_old,v_new);

  SELECT p.oid::regprocedure INTO v_oid
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='private' AND p.proname='process_expired_ship_rescue_missions'
  LIMIT 1;
  v_definition := pg_get_functiondef(v_oid);
  v_old := 'local_zone_trip_id = NULL,';
  v_new := 'local_zone_trip_id = NULL, local_zone_planetary_trip_id = NULL,';
  IF position(v_old IN v_definition)=0 THEN RAISE EXCEPTION 'EXPIRED_RESCUE_LOCATION_CLEAR_NOT_FOUND'; END IF;
  EXECUTE replace(v_definition,v_old,v_new);
END;
$patch_location_guards$;
