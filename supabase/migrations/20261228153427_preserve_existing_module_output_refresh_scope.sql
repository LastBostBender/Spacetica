CREATE OR REPLACE FUNCTION private.refresh_ship_module_outputs_for_ship(p_ship_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_cargo_capacity numeric(8,2);
  v_fuel_capacity integer;
  v_food_capacity integer;
BEGIN
  SELECT
    COALESCE(SUM(c.cargo_capacity_m3), 0),
    GREATEST(1, private.ship_effective_fuel_capacity(p_ship_id)),
    GREATEST(1, COALESCE(SUM(c.food_capacity), 0))::integer
  INTO v_cargo_capacity, v_fuel_capacity, v_food_capacity
  FROM public.ship_modules m
  JOIN public.ship_module_catalog c ON c.module_code = m.module_code
  WHERE m.ship_id = p_ship_id;

  UPDATE public.ships s
  SET cargo_capacity_m3 = v_cargo_capacity,
      max_fuel = v_fuel_capacity::smallint,
      fuel = LEAST(s.fuel, v_fuel_capacity),
      max_food = v_food_capacity::smallint,
      food = LEAST(s.food, v_food_capacity)
  WHERE s.id = p_ship_id;
END;
$function$;
