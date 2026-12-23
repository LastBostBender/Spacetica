DO $migration$
DECLARE
  v_def text;
  v_oid regprocedure := 'private.route_purchased_liquid(uuid,text,numeric)'::regprocedure;
  v_old text := 'INSERT INTO private.ship_liquid_tank_contents(ship_module_id, good_code, quantity_l)' || E'\n          VALUES (v_tank.module_id, v_good.code, v_to_store);';
  v_new text := 'INSERT INTO private.ship_liquid_tank_contents(ship_module_id, good_code, quantity_l)' || E'\n          VALUES (v_tank.module_id, v_good.code, v_to_store)' || E'\n          ON CONFLICT (ship_module_id) DO UPDATE' || E'\n          SET good_code = EXCLUDED.good_code,' || E'\n              quantity_l = EXCLUDED.quantity_l,' || E'\n              updated_at = clock_timestamp();';
BEGIN
  v_def := pg_get_functiondef(v_oid);
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'Expected residual-tank insertion branch was not found';
  END IF;
  v_def := replace(v_def, v_old, v_new);
  EXECUTE v_def;
END;
$migration$;