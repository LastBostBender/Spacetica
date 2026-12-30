
DO $mission_units$
DECLARE
  v_definition text;
BEGIN
  v_definition := pg_get_functiondef('private.create_planetary_demand_mission(smallint,smallint,smallint)'::regprocedure);
  v_definition := replace(
    v_definition,
    $$' unidades de '$$,
    $$' ' || v_quantity_label || ' de '$$
  );
  EXECUTE v_definition;
END;
$mission_units$;

NOTIFY pgrst, 'reload schema';
