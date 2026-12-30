COMMENT ON COLUMN public.planetary_travel_config.fuel_per_distance IS
  'Engine energy reserve consumed per normalized route distance unit, in internal fuel units (UF).';

COMMENT ON COLUMN public.ships.fuel_type IS
  'Fuel type currently occupying the engine reserve; null when the reserve is empty. The native unit profile remains on the ship for display.';
