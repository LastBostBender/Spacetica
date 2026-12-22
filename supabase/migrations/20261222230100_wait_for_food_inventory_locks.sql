CREATE OR REPLACE FUNCTION private.load_next_ship_food(
  p_ship_id uuid,
  p_loaded_at timestamptz DEFAULT clock_timestamp()
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_good_code text;
BEGIN
  -- Do not skip a locked inventory row: doing so could report starvation
  -- while the highest-priority food is merely being updated concurrently.
  SELECT g.code INTO v_good_code
  FROM public.goods AS g
  JOIN public.ship_inventory AS i
    ON i.good_code=g.code
   AND i.ship_id=p_ship_id
  WHERE g.category='food'
    AND g.food_units_per_item IS NOT NULL
    AND g.food_units_per_item>0
    AND g.food_auto_priority IS NOT NULL
    AND i.quantity>0
  ORDER BY g.food_auto_priority,g.generation,g.code
  LIMIT 1
  FOR UPDATE OF i;

  IF v_good_code IS NULL THEN
    RETURN false;
  END IF;

  RETURN private.load_ship_food_good(p_ship_id,v_good_code,NULL,p_loaded_at)>0;
END;
$function$;

NOTIFY pgrst, 'reload schema';
