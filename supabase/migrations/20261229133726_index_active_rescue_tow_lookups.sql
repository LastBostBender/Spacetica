CREATE INDEX IF NOT EXISTS ship_rescue_missions_active_rescuer_ship_idx
  ON public.ship_rescue_missions (rescuer_ship_id)
  WHERE status = 'accepted' AND rescuer_ship_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS planetary_npc_rescue_details_active_tow_ship_idx
  ON public.planetary_npc_rescue_details (towed_by_ship_id)
  WHERE target_status = 'towed' AND towed_by_ship_id IS NOT NULL;
