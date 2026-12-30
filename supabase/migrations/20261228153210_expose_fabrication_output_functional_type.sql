DO $patch$
DECLARE v_definition text; v_replacement text;
BEGIN
 v_definition:=pg_get_functiondef('private.get_ship_fabrication()'::regprocedure);
 v_replacement:=replace(
  v_definition,
  '''output_name'', output_good.name,',
  '''output_name'', output_good.name, ''output_functional_type'', output_good.functional_type,'
 );
 IF v_replacement=v_definition THEN RAISE EXCEPTION 'FABRICATION_OUTPUT_FUNCTIONAL_TYPE_PATCH_FAILED'; END IF;
 EXECUTE v_replacement;
END;
$patch$;
