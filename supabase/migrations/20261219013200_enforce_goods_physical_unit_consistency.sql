
ALTER TABLE public.goods
  ADD CONSTRAINT goods_measurement_state_consistent
  CHECK (
    (quantity_unit = 'kg' AND physical_state = 'solid')
    OR (quantity_unit = 'L' AND physical_state = 'liquid')
    OR (quantity_unit = 'unit' AND physical_state IN ('solid', 'discrete'))
    OR (quantity_unit = 'package' AND physical_state = 'packaged')
  ),
  ADD CONSTRAINT goods_mass_volume_consistent
  CHECK (
    quantity_unit <> 'kg'
    OR abs(cargo_volume_m3 - round((1.0 / bulk_density_kg_m3)::numeric, 9)) <= 0.000000001
  ),
  ADD CONSTRAINT goods_litre_volume_consistent
  CHECK (
    quantity_unit <> 'L'
    OR cargo_volume_m3 = 0.001
  );

COMMENT ON CONSTRAINT goods_measurement_state_consistent ON public.goods IS
  'Keeps each native quantity unit aligned with its physical state.';
COMMENT ON CONSTRAINT goods_mass_volume_consistent ON public.goods IS
  'Ensures one kilogram occupies the reciprocal of the declared bulk density.';
COMMENT ON CONSTRAINT goods_litre_volume_consistent ON public.goods IS
  'Ensures one litre occupies exactly 0.001 cubic metres.';
