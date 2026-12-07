-- Resolve overdue planetary trips independently of connected clients.
-- Supabase Cron supports sub-minute schedules; this worker runs every five seconds.

CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog;
GRANT USAGE ON SCHEMA cron TO postgres;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA cron TO postgres;

CREATE OR REPLACE FUNCTION private.resolve_all_due_planetary_travels()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  due_trip record;
  resolved_count integer := 0;
BEGIN
  FOR due_trip IN
    SELECT t.id, t.ship_id, t.system_x, t.system_y, t.system_z, t.destination_planet
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.completed_at IS NULL
      AND t.arrives_at <= clock_timestamp()
    ORDER BY t.arrives_at
    FOR UPDATE OF t, s SKIP LOCKED
  LOOP
    UPDATE public.ships
    SET x = due_trip.system_x,
        y = due_trip.system_y,
        z = due_trip.system_z,
        planet_number = due_trip.destination_planet
    WHERE id = due_trip.ship_id;

    UPDATE public.ship_planetary_travels
    SET completed_at = clock_timestamp()
    WHERE id = due_trip.id
      AND completed_at IS NULL;

    resolved_count := resolved_count + 1;
  END LOOP;

  RETURN resolved_count;
END;
$function$;

REVOKE ALL ON FUNCTION private.resolve_all_due_planetary_travels()
  FROM PUBLIC, anon, authenticated;

SELECT cron.schedule(
  'spacetica-resolve-planetary-travels',
  '5 seconds',
  $$SELECT private.resolve_all_due_planetary_travels();$$
);
