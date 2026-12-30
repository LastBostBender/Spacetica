-- Calibrate fuel consumption to five units per normalized distance unit.
-- Adjacent planets have a radial separation of one unit; when aligned,
-- that reference journey therefore consumes exactly five fuel units.

UPDATE public.planetary_travel_config
SET fuel_per_distance = 5,
    updated_at = now()
WHERE singleton = true;

COMMENT ON COLUMN public.planetary_travel_config.fuel_per_distance IS
  'Fuel units consumed per normalized distance unit. The reference case of two adjacent aligned planets (distance 1) costs 5 fuel units.';
