DROP INDEX IF EXISTS public.ship_rescue_missions_interplanetary_travel_uidx;

CREATE UNIQUE INDEX ship_rescue_missions_interplanetary_travel_uidx
  ON public.ship_rescue_missions (interplanetary_travel_id);
