DO $patch$
DECLARE v_definition text; v_replacement text;
BEGIN
 v_definition:=pg_get_functiondef('private.get_p2p_market()'::regprocedure);
 v_replacement:=replace(
  v_definition,
  '''category'', g.category, ''generation'',',
  '''category'', g.category, ''functional_type'', g.functional_type, ''generation'','
 );
 IF v_replacement=v_definition THEN RAISE EXCEPTION 'P2P_GOOD_FUNCTIONAL_TYPE_PATCH_FAILED'; END IF;
 EXECUTE v_replacement;
END;
$patch$;
