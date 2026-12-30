-- Keep per-ship drift restoration queries indexed as travel history grows.
CREATE INDEX IF NOT EXISTS ship_planetary_travels_out_of_fuel_lookup_idx
  ON public.ship_planetary_travels (ship_id, completed_at DESC)
  WHERE status = 'out_of_fuel' AND completed_at IS NOT NULL;

CREATE INDEX IF NOT EXISTS ship_interplanetary_travels_latest_completed_lookup_idx
  ON public.ship_interplanetary_travels (ship_id, departed_at DESC)
  INCLUDE (status, completed_at)
  WHERE completed_at IS NOT NULL;
