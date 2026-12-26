-- A 1 kg cobrelite bar requires 10 kg of copper ore and 2 L of Petreoro.
-- The product's 1.5 L/kg cargo volume is defined separately on public.goods.
DO $$
DECLARE
  v_updated_rows integer;
BEGIN
  UPDATE private.ship_fabrication_recipe_ingredients
  SET ingredient_quantity = CASE
    WHEN good_code = 'copper_ore' THEN 10.000
    WHEN good_code = 'petreoro' THEN 2.000
    ELSE ingredient_quantity
  END
  WHERE recipe_code = 'cobrelite_bar'
    AND good_code IN ('copper_ore', 'petreoro');

  GET DIAGNOSTICS v_updated_rows = ROW_COUNT;

  IF v_updated_rows <> 2 THEN
    RAISE EXCEPTION 'Expected to update 2 cobrelite ingredients, updated %', v_updated_rows;
  END IF;
END
$$;
