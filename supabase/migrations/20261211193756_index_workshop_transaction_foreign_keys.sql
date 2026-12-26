CREATE INDEX workshop_transactions_good_code_idx
  ON public.workshop_transactions (good_code);

CREATE INDEX workshop_transactions_planet_idx
  ON public.workshop_transactions (system_x, system_y, system_z, planet_number);
