-- Expose the authoritative database clock to authenticated clients.
-- The frontend uses it to compensate for device/server clock skew when
-- rendering orbital phases and persistent travel countdowns.

CREATE OR REPLACE FUNCTION public.get_server_time()
RETURNS timestamptz
LANGUAGE sql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT clock_timestamp();
$function$;

REVOKE ALL ON FUNCTION public.get_server_time() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_server_time() TO authenticated;

COMMENT ON FUNCTION public.get_server_time() IS
  'Returns the authoritative PostgreSQL clock for client-side countdown synchronization.';
