-- Treat each synthetic pizza as one indivisible food unit.
-- Existing inventory quantities represented the former ten-serving package;
-- convert them to individual pizzas without changing the physical stock.
UPDATE public.ship_inventory
SET quantity = quantity * 10,
    updated_at = clock_timestamp()
WHERE good_code = 'synthetic_pizza'
  AND quantity > 0;

-- Price, cargo volume and nutrition are now expressed per individual pizza.
UPDATE public.goods
SET reference_price_credits = 12,
    cargo_volume_m3 = cargo_volume_m3 / 10,
    food_units_per_item = 1
WHERE code = 'synthetic_pizza';

-- One fabrication batch now creates ten individual pizzas.
-- Ingredient quantities remain per batch: 2 kg freeze-dried protein + 1 L water.
-- Each output pizza takes six seconds, so a ten-piece batch takes sixty seconds.
UPDATE private.ship_fabrication_recipe_catalog
SET output_quantity = 10,
    seconds_per_output_unit = 6,
    updated_at = clock_timestamp()
WHERE recipe_code = 'synthetic_pizza';

NOTIFY pgrst, 'reload schema';
