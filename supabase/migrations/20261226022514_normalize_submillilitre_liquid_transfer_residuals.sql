DO $migration$
DECLARE
  v_definition text;
BEGIN
  SELECT pg_get_functiondef('private.transfer_liquid_tank_to_engine(uuid,numeric)'::regprocedure)
  INTO v_definition;
  v_definition := replace(v_definition, 'v_new_fuel numeric(14,8);', 'v_new_fuel numeric;');
  v_definition := replace(v_definition, 'v_fuel_added numeric(14,8);', 'v_fuel_added numeric;');
  v_definition := replace(v_definition, 'v_remaining numeric(14,6);', 'v_remaining numeric;');
  EXECUTE v_definition;

  SELECT pg_get_functiondef('private.transfer_liquid_tank_to_water(uuid,numeric)'::regprocedure)
  INTO v_definition;
  v_definition := replace(v_definition, 'v_water_added numeric(14,8);', 'v_water_added numeric;');
  v_definition := replace(v_definition, 'v_new_water numeric(14,8);', 'v_new_water numeric;');
  v_definition := replace(v_definition, 'v_remaining numeric(14,6);', 'v_remaining numeric;');
  EXECUTE v_definition;
END;
$migration$;

CREATE OR REPLACE FUNCTION private.liquid_quantity_is_residual(p_quantity numeric)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
SET search_path TO ''
AS $function$
  SELECT COALESCE(p_quantity, 0) < 0.001;
$function$;
