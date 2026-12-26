
-- Ensure every generated demand-mission description uses the good's native measurement unit.
DO $mission_units$
DECLARE
  v_definition text;
BEGIN
  v_definition := pg_get_functiondef('private.create_planetary_demand_mission(smallint,smallint,smallint)'::regprocedure);
  v_definition := replace(
    v_definition,
    $$v_quantity || ' unidades de ' ||$$,
    $$v_quantity || ' ' || v_quantity_label || ' de ' ||$$
  );
  EXECUTE v_definition;
END;
$mission_units$;

COMMENT ON COLUMN public.goods.food_units_per_item IS
  'Food-reserve units supplied to the vending module by one native inventory unit of this good.';

COMMENT ON COLUMN public.goods.fuel_units_per_item IS
  'Litres of usable engine fuel supplied by one native inventory unit of this good.';

COMMENT ON COLUMN public.goods.water_units_per_item IS
  'Litres of usable water supplied by one native inventory unit of this good.';

NOTIFY pgrst, 'reload schema';
