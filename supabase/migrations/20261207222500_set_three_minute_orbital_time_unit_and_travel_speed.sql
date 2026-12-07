-- A radius-1 orbit is one normalized orbital time unit.
-- One normalized distance unit takes three minutes at the reference ship speed.
-- Fuel consumption remains unset until its balance is specified.

UPDATE public.planetary_travel_config
SET orbital_time_unit_seconds = 180,
    ship_speed = 1,
    updated_at = now()
WHERE singleton = true;
