CREATE OR REPLACE FUNCTION private.market_ship_is_docked(p_ship_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.ships AS s
    WHERE s.id = p_ship_id
      AND s.space_x IS NULL
      AND s.space_y IS NULL
      AND s.local_zone_trip_id IS NULL
      AND s.local_zone_side IS NULL
      AND s.local_zone_coordinate IS NULL
      AND NOT EXISTS (
        SELECT 1
        FROM public.ship_planetary_travels AS t
        WHERE t.ship_id = s.id
          AND t.completed_at IS NULL
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.ship_interplanetary_travels AS t
        WHERE t.ship_id = s.id
          AND t.completed_at IS NULL
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.interstellar_carrier_reservations AS r
        WHERE r.ship_id = s.id
          AND r.status IN ('boarded', 'in_transit')
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.interstellar_carrier_walkup_queue AS q
        WHERE q.ship_id = s.id
          AND q.status = 'waiting'
      )
  );
$function$;
