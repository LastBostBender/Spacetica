CREATE OR REPLACE FUNCTION private.enforce_ship_inventory_quantity_unit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_quantity_unit text;
  v_is_divisible_consumable_food boolean;
BEGIN
  SELECT g.quantity_unit,
         g.category='food'
           AND g.food_units_per_item IS NOT NULL
           AND g.food_units_per_item>0
  INTO v_quantity_unit,v_is_divisible_consumable_food
  FROM public.goods AS g
  WHERE g.code=NEW.good_code;

  IF v_quantity_unit IS NULL THEN
    RAISE EXCEPTION 'GOOD_MEASUREMENT_UNIT_NOT_CONFIGURED' USING ERRCODE='23514';
  END IF;

  IF v_quantity_unit<>'L'
     AND NEW.quantity<>trunc(NEW.quantity)
     AND NOT COALESCE(v_is_divisible_consumable_food,false) THEN
    RAISE EXCEPTION 'WHOLE_QUANTITY_REQUIRED' USING ERRCODE='22023';
  END IF;

  RETURN NEW;
END;
$function$;

NOTIFY pgrst, 'reload schema';
