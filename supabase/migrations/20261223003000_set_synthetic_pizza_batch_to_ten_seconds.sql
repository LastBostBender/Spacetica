-- A synthetic pizza batch produces ten individual pizzas in ten seconds total.
-- The catalog stores seconds per output unit, so one second per pizza gives a
-- ten-second batch while preserving the existing ingredients and output quantity.
UPDATE private.ship_fabrication_recipe_catalog
SET seconds_per_output_unit = 1,
    updated_at = clock_timestamp()
WHERE recipe_code = 'synthetic_pizza'
  AND output_quantity = 10;
