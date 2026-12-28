DO $patch$
DECLARE v_definition text; v_replacement text;
BEGIN
 v_definition:=pg_get_functiondef('private.create_planetary_demand_mission(smallint,smallint,smallint)'::regprocedure);
 v_replacement:=replace(
  v_definition,
  'WHERE g.sales_channel = ''workshop''',
  'WHERE g.functional_type <> ''module_upgrade'' AND (g.sales_channel = ''workshop'''
 );
 IF v_replacement=v_definition THEN RAISE EXCEPTION 'DEMAND_MISSION_UPGRADE_EXCLUSION_START_FAILED'; END IF;
 v_definition:=v_replacement;
 v_replacement:=replace(
  v_definition,
  'AND NOT (g.branch = ANY(v_destination.secondary_vocations))' || chr(10) || '     )',
  'AND NOT (g.branch = ANY(v_destination.secondary_vocations))' || chr(10) || '     )' || chr(10) || '  )'
 );
 IF v_replacement=v_definition THEN RAISE EXCEPTION 'DEMAND_MISSION_UPGRADE_EXCLUSION_END_FAILED'; END IF;
 EXECUTE v_replacement;
END;
$patch$;
