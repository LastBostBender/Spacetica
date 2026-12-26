DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition:=pg_get_functiondef('private.begin_ship_refueling(text,uuid,timestamptz)'::regprocedure);
  v_old:='    floor((v_required_uf/v_good.fuel_units_per_unit)*1000000)/1000000';
  v_new:='    ceil((v_required_uf/v_good.fuel_units_per_unit)*1000000)/1000000';
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'REFUEL_NATIVE_QUANTITY_ROUNDING_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END
$migration$;
