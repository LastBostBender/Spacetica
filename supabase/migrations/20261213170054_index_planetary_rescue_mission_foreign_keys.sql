CREATE INDEX ship_rescue_missions_reference_planet_idx
  ON public.ship_rescue_missions (system_x, system_y, system_z, reference_planet_number);

CREATE INDEX ship_rescue_missions_rescued_by_player_idx
  ON public.ship_rescue_missions (rescued_by_player_id)
  WHERE rescued_by_player_id IS NOT NULL;

CREATE INDEX ship_rescue_missions_ship_idx
  ON public.ship_rescue_missions (ship_id);

CREATE INDEX ship_rescue_missions_stranded_player_idx
  ON public.ship_rescue_missions (stranded_player_id);
