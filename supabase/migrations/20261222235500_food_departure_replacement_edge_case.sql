CREATE OR REPLACE FUNCTION private.take_ship_food_units(
  p_ship_id uuid,
  p_units numeric,
  p_consumed_at timestamptz
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_remaining numeric(14,8) := GREATEST(0, p_units);
  v_consumed numeric(14,8) := 0;
  v_ship public.ships%ROWTYPE;
  v_units_per_item numeric(14,8);
  v_available numeric(14,8);
  v_take numeric(14,8);
  v_items_after numeric(14,8);
  v_iterations integer := 0;
BEGIN
  WHILE v_remaining > 0.00000001 AND v_iterations < 100 LOOP
    v_iterations := v_iterations + 1;

    SELECT s.* INTO v_ship
    FROM public.ships AS s
    WHERE s.id = p_ship_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
    END IF;

    IF v_ship.food_legacy > 0 THEN
      v_take := LEAST(v_remaining, v_ship.food_legacy);
      UPDATE public.ships
      SET food_legacy = GREATEST(0, food_legacy - v_take),
          food = GREATEST(0, food - v_take)
      WHERE id = p_ship_id;
    ELSE
      IF v_ship.mounted_food_good_code IS NULL OR v_ship.mounted_food_items <= 0 THEN
        IF NOT private.load_next_ship_food(p_ship_id, p_consumed_at) THEN
          EXIT;
        END IF;
        CONTINUE;
      END IF;

      SELECT g.food_units_per_item INTO v_units_per_item
      FROM public.goods AS g
      WHERE g.code = v_ship.mounted_food_good_code;

      IF COALESCE(v_units_per_item, 0) <= 0 THEN
        RAISE EXCEPTION 'MOUNTED_FOOD_PRODUCT_INVALID' USING ERRCODE = '23514';
      END IF;

      v_available := v_ship.mounted_food_items * v_units_per_item;
      v_take := LEAST(v_remaining, v_available);
      v_items_after := GREATEST(0, v_ship.mounted_food_items - v_take / v_units_per_item);

      UPDATE public.ships
      SET mounted_food_good_code = CASE WHEN v_items_after <= 0.00000001 THEN NULL ELSE mounted_food_good_code END,
          mounted_food_items = CASE WHEN v_items_after <= 0.00000001 THEN 0 ELSE v_items_after END,
          food = food_legacy + CASE WHEN v_items_after <= 0.00000001 THEN 0 ELSE v_items_after * v_units_per_item END
      WHERE id = p_ship_id;
    END IF;

    v_consumed := v_consumed + v_take;
    v_remaining := GREATEST(0, v_remaining - v_take);
  END LOOP;

  -- If the departure charge empties the last unit exactly, replace it now,
  -- rather than waiting for the first scheduled travel tick.
  IF v_remaining <= 0.00000001 THEN
    SELECT s.* INTO v_ship
    FROM public.ships AS s
    WHERE s.id = p_ship_id;

    IF v_ship.food_legacy <= 0
       AND (v_ship.mounted_food_good_code IS NULL OR v_ship.mounted_food_items <= 0) THEN
      PERFORM private.load_next_ship_food(p_ship_id, p_consumed_at);
    END IF;
  END IF;

  RETURN v_consumed;
END;
$function$;

NOTIFY pgrst, 'reload schema';
