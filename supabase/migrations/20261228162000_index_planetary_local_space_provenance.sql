CREATE INDEX ships_local_zone_planetary_trip_id_idx
  ON public.ships (local_zone_planetary_trip_id)
  WHERE local_zone_planetary_trip_id IS NOT NULL;

CREATE INDEX ship_interplanetary_travels_return_of_planetary_trip_id_idx
  ON public.ship_interplanetary_travels (return_of_planetary_trip_id)
  WHERE return_of_planetary_trip_id IS NOT NULL;
