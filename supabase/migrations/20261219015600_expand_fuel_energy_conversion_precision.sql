ALTER TABLE public.goods
  ALTER COLUMN fuel_units_per_unit TYPE numeric(18,8)
  USING fuel_units_per_unit::numeric(18,8);

COMMENT ON COLUMN public.goods.fuel_units_per_unit IS
  'Internal fuel units (UF) contributed by one native quantity unit in goods.quantity_unit; precision supports fractional energy densities.';
