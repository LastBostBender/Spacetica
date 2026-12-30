CREATE OR REPLACE FUNCTION private.return_mounted_ship_food(p_ship_id uuid)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_returned numeric(14,8);
  v_return_volume numeric(16,9);
  v_used_volume numeric(16,9);
BEGIN
  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id=p_ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  v_returned := GREATEST(0,v_ship.mounted_food_items);

  IF v_ship.mounted_food_good_code IS NOT NULL AND v_returned>0 THEN
    SELECT g.* INTO v_good
    FROM public.goods AS g
    WHERE g.code=v_ship.mounted_food_good_code;

    v_return_volume := v_returned*v_good.cargo_volume_m3;
    v_used_volume := private.ship_used_cargo_volume(p_ship_id);

    IF v_used_volume+v_return_volume>v_ship.cargo_capacity_m3+0.000001 THEN
      RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE='23514';
    END IF;

    INSERT INTO public.ship_inventory(ship_id,good_code,quantity,updated_at)
    VALUES(p_ship_id,v_ship.mounted_food_good_code,v_returned,clock_timestamp())
    ON CONFLICT(ship_id,good_code)
    DO UPDATE SET
      quantity=public.ship_inventory.quantity+EXCLUDED.quantity,
      updated_at=EXCLUDED.updated_at;
  END IF;

  UPDATE public.ships
  SET mounted_food_good_code=NULL,
      mounted_food_items=0,
      food=food_legacy
  WHERE id=p_ship_id;

  RETURN v_returned;
END;
$function$;

NOTIFY pgrst, 'reload schema';
