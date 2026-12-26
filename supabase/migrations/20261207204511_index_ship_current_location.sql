CREATE INDEX ships_current_location_idx
  ON public.ships (system_x, system_y, system_z, planet_number);
