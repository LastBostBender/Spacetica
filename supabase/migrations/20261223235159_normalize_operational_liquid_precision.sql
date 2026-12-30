-- Canonical operational threshold: quantities at or below half a millilitre
-- are below the 0.001 L transfer precision and are treated as an empty tank.
CREATE OR REPLACE FUNCTION private.liquid_quantity_is_residual(p_quantity numeric)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
SET search_path = ''
AS $function$
  SELECT COALESCE(p_quantity, 0) <= 0.0005;
$function$;

REVOKE ALL ON FUNCTION private.liquid_quantity_is_residual(numeric) FROM PUBLIC, anon, authenticated;

DO $migration$
DECLARE
  v_def text;
  v_oid regprocedure;
BEGIN
  -- Purchase capacity must regard sub-transfer residues as empty storage.
  v_oid := 'private.ship_good_purchase_capacity(uuid,text)'::regprocedure;
  v_def := pg_get_functiondef(v_oid);
  IF position('contents.good_code IS NULL OR contents.good_code = v_good.code' IN v_def) = 0
     OR position('c.liquid_capacity_l - COALESCE(contents.quantity_l, 0)' IN v_def) = 0 THEN
    RAISE EXCEPTION 'Unexpected ship_good_purchase_capacity definition';
  END IF;
  v_def := replace(v_def,
    'contents.good_code IS NULL OR contents.good_code = v_good.code',
    'contents.good_code IS NULL OR private.liquid_quantity_is_residual(contents.quantity_l) OR contents.good_code = v_good.code');
  v_def := replace(v_def,
    'c.liquid_capacity_l - COALESCE(contents.quantity_l, 0)',
    'c.liquid_capacity_l - CASE WHEN private.liquid_quantity_is_residual(contents.quantity_l) THEN 0 ELSE contents.quantity_l END');
  EXECUTE v_def;

  -- Loadout must present residual-only tanks as genuinely empty.
  v_oid := 'private.get_ship_liquid_tanks(uuid)'::regprocedure;
  v_def := pg_get_functiondef(v_oid);
  IF position('''good_code'',contents.good_code' IN v_def) = 0
     OR position('''quantity_l'',COALESCE(contents.quantity_l,0)' IN v_def) = 0
     OR position('''free_l'',c.liquid_capacity_l-COALESCE(contents.quantity_l,0)' IN v_def) = 0 THEN
    RAISE EXCEPTION 'Unexpected get_ship_liquid_tanks definition';
  END IF;
  v_def := replace(v_def, '''good_code'',contents.good_code',
    '''good_code'',CASE WHEN private.liquid_quantity_is_residual(contents.quantity_l) THEN NULL ELSE contents.good_code END');
  v_def := replace(v_def, '''good_name'',g.name',
    '''good_name'',CASE WHEN private.liquid_quantity_is_residual(contents.quantity_l) THEN NULL ELSE g.name END');
  v_def := replace(v_def, '''functional_type'',g.functional_type',
    '''functional_type'',CASE WHEN private.liquid_quantity_is_residual(contents.quantity_l) THEN NULL ELSE g.functional_type END');
  v_def := replace(v_def, '''fuel_type'',g.fuel_type',
    '''fuel_type'',CASE WHEN private.liquid_quantity_is_residual(contents.quantity_l) THEN NULL ELSE g.fuel_type END');
  v_def := replace(v_def, '''quantity_unit'',g.quantity_unit',
    '''quantity_unit'',CASE WHEN private.liquid_quantity_is_residual(contents.quantity_l) THEN NULL ELSE g.quantity_unit END');
  v_def := replace(v_def, '''quantity_l'',COALESCE(contents.quantity_l,0)',
    '''quantity_l'',CASE WHEN private.liquid_quantity_is_residual(contents.quantity_l) THEN 0 ELSE contents.quantity_l END');
  v_def := replace(v_def, '''free_l'',c.liquid_capacity_l-COALESCE(contents.quantity_l,0)',
    '''free_l'',c.liquid_capacity_l-CASE WHEN private.liquid_quantity_is_residual(contents.quantity_l) THEN 0 ELSE contents.quantity_l END');
  v_def := replace(v_def, 'LEFT JOIN public.goods AS g ON g.code=contents.good_code',
    'LEFT JOIN public.goods AS g ON g.code=contents.good_code AND NOT private.liquid_quantity_is_residual(contents.quantity_l)');
  EXECUTE v_def;

  -- Reusing a tank with a different liquid is allowed only when the old
  -- content is below the operational transfer precision.
  v_oid := 'private.store_ship_liquid_tank(uuid,text,numeric)'::regprocedure;
  v_def := pg_get_functiondef(v_oid);
  IF position('IF FOUND AND v_existing.good_code <> v_good.code THEN' IN v_def) = 0
     OR position('v_new_quantity := COALESCE(v_existing.quantity_l, 0) + p_quantity;' IN v_def) = 0
     OR position('SET quantity_l = EXCLUDED.quantity_l,' IN v_def) = 0 THEN
    RAISE EXCEPTION 'Unexpected store_ship_liquid_tank definition';
  END IF;
  v_def := replace(v_def,
    'IF FOUND AND v_existing.good_code <> v_good.code THEN',
    'IF FOUND AND v_existing.good_code <> v_good.code AND NOT private.liquid_quantity_is_residual(v_existing.quantity_l) THEN');
  v_def := replace(v_def,
    'v_new_quantity := COALESCE(v_existing.quantity_l, 0) + p_quantity;',
    'v_new_quantity := CASE WHEN FOUND AND NOT private.liquid_quantity_is_residual(v_existing.quantity_l) THEN v_existing.quantity_l ELSE 0 END + p_quantity;');
  v_def := replace(v_def,
    'SET quantity_l = EXCLUDED.quantity_l,',
    'SET good_code = EXCLUDED.good_code, quantity_l = EXCLUDED.quantity_l,');
  EXECUTE v_def;

  -- Purchases may reclaim residual tanks, including tanks whose old liquid
  -- differs from the newly purchased liquid.
  v_oid := 'private.route_purchased_liquid(uuid,text,numeric)'::regprocedure;
  v_def := pg_get_functiondef(v_oid);
  IF position('(contents.good_code IS NULL OR contents.good_code = v_good.code)' IN v_def) = 0
     OR position('v_free_tank := GREATEST(0, v_tank.capacity_l - v_tank.quantity_l);' IN v_def) = 0
     OR position('IF v_tank.existing_good_code IS NULL THEN' IN v_def) = 0 THEN
    RAISE EXCEPTION 'Unexpected route_purchased_liquid definition';
  END IF;
  v_def := replace(v_def,
    '(contents.good_code IS NULL OR contents.good_code = v_good.code)',
    '(contents.good_code IS NULL OR private.liquid_quantity_is_residual(contents.quantity_l) OR contents.good_code = v_good.code)');
  v_def := replace(v_def,
    'v_free_tank := GREATEST(0, v_tank.capacity_l - v_tank.quantity_l);',
    'v_free_tank := GREATEST(0, v_tank.capacity_l - CASE WHEN private.liquid_quantity_is_residual(v_tank.quantity_l) THEN 0 ELSE v_tank.quantity_l END);');
  v_def := replace(v_def,
    'IF v_tank.existing_good_code IS NULL THEN',
    'IF v_tank.existing_good_code IS NULL OR private.liquid_quantity_is_residual(v_tank.quantity_l) THEN');
  v_def := replace(v_def,
    'INSERT INTO private.ship_liquid_tank_contents(ship_module_id, good_code, quantity_l)' || E'\n        VALUES (v_tank.module_id, v_good.code, v_to_store);',
    'DELETE FROM private.ship_liquid_tank_contents WHERE ship_module_id = v_tank.module_id;' || E'\n        INSERT INTO private.ship_liquid_tank_contents(ship_module_id, good_code, quantity_l)' || E'\n        VALUES (v_tank.module_id, v_good.code, v_to_store);');
  EXECUTE v_def;

  -- Tank-to-engine and tank-to-water transfers clean residues that cannot
  -- be expressed by their 0.001 L input precision.
  FOREACH v_oid IN ARRAY ARRAY[
    'private.transfer_liquid_tank_to_engine(uuid,numeric)'::regprocedure,
    'private.transfer_liquid_tank_to_water(uuid,numeric)'::regprocedure
  ] LOOP
    v_def := pg_get_functiondef(v_oid);
    IF position('IF v_remaining = 0 THEN' IN v_def) = 0 THEN
      RAISE EXCEPTION 'Unexpected liquid transfer definition: %', v_oid;
    END IF;
    v_def := replace(v_def, 'IF v_remaining = 0 THEN',
      'IF private.liquid_quantity_is_residual(v_remaining) THEN');
    EXECUTE v_def;
  END LOOP;

  -- Sales and other stock removals must not leave untransferable tank tails.
  v_oid := 'private.remove_ship_liquid_stock(uuid,text,numeric)'::regprocedure;
  v_def := pg_get_functiondef(v_oid);
  IF position('EXIT WHEN remaining<=0.0000005;' IN v_def) = 0
     OR position('IF tank.quantity_l-take_quantity<=0.0000005 THEN' IN v_def) = 0 THEN
    RAISE EXCEPTION 'Unexpected remove_ship_liquid_stock definition';
  END IF;
  v_def := replace(v_def, 'EXIT WHEN remaining<=0.0000005;',
    'EXIT WHEN private.liquid_quantity_is_residual(remaining);');
  v_def := replace(v_def, 'IF tank.quantity_l-take_quantity<=0.0000005 THEN',
    'IF private.liquid_quantity_is_residual(tank.quantity_l-take_quantity) THEN');
  EXECUTE v_def;
END;
$migration$;
