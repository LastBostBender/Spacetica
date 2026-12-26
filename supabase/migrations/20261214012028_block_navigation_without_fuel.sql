-- A stranded ship may not begin another route or return flight.
-- Keep this check in the public RPC boundary so direct API calls obey the same rule as the UI.

CREATE OR REPLACE FUNCTION public.start_planetary_travel(p_destination_planet smallint)
RETURNS public.ship_planetary_travels
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  ship_id_value uuid;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  ship_id_value := private.lock_authenticated_player_ship_for_navigation();

  IF NOT EXISTS (
    SELECT 1
    FROM public.ships AS s
    WHERE s.id = ship_id_value
      AND s.fuel > 0
  ) THEN
    RAISE EXCEPTION 'NO_FUEL_TO_MOVE' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_id_value
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_id_value
      AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_planetary_travel(p_destination_planet);
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_interplanetary_travel(p_coordinate text)
RETURNS public.ship_interplanetary_travels
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  ship_id_value uuid;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  ship_id_value := private.lock_authenticated_player_ship_for_navigation();

  IF NOT EXISTS (
    SELECT 1
    FROM public.ships AS s
    WHERE s.id = ship_id_value
      AND s.fuel > 0
  ) THEN
    RAISE EXCEPTION 'NO_FUEL_TO_MOVE' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_id_value
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_id_value
      AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_interplanetary_travel(p_coordinate);
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_interplanetary_return()
RETURNS public.ship_interplanetary_travels
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  ship_id_value uuid;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  ship_id_value := private.lock_authenticated_player_ship_for_navigation();

  IF NOT EXISTS (
    SELECT 1
    FROM public.ships AS s
    WHERE s.id = ship_id_value
      AND s.fuel > 0
  ) THEN
    RAISE EXCEPTION 'NO_FUEL_TO_MOVE' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_id_value
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_id_value
      AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_interplanetary_return();
END;
$function$;
