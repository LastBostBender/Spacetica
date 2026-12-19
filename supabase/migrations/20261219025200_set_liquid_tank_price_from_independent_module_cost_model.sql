
-- The tank price is a module-design value, not a value derived from any
-- particular player balance or historical in-game transactions.
-- 18,000 reference credits -> 19,800 neutral Astillero price (10% spread).
UPDATE public.ship_module_catalog
SET reference_price_credits = 18000
WHERE module_code = 'liquid_tank_basic';

COMMENT ON COLUMN public.ship_module_catalog.reference_price_credits IS
  'Design reference value in credits before the standard market spread and vocation modifier.';
