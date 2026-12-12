CREATE OR REPLACE FUNCTION private.lock_authenticated_player_ship_for_navigation()
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  ship_id_value uuid;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  SELECT s.id
  INTO ship_id_value
  FROM public.ships AS s
  WHERE s.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  RETURN ship_id_value;
END;
$function$;

REVOKE ALL ON FUNCTION private.lock_authenticated_player_ship_for_navigation() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION private.lock_authenticated_player_ship_for_navigation() TO authenticated;

CREATE OR REPLACE FUNCTION public.start_planetary_travel(p_destination_planet smallint)
 RETURNS ship_planetary_travels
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

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_id_value
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_id_value AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_planetary_travel(p_destination_planet);
END;
$function$;

CREATE OR REPLACE FUNCTION public.stop_planetary_travel()
 RETURNS ship_planetary_travels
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

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_id_value
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_id_value AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  RETURN private.stop_planetary_travel();
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_interplanetary_travel(p_coordinate text)
 RETURNS ship_interplanetary_travels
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

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_id_value
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_id_value AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_interplanetary_travel(p_coordinate);
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_interplanetary_return()
 RETURNS ship_interplanetary_travels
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

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = ship_id_value
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_walkup_queue AS q
    WHERE q.ship_id = ship_id_value AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE = '55000';
  END IF;

  RETURN private.start_interplanetary_return();
END;
$function$;
