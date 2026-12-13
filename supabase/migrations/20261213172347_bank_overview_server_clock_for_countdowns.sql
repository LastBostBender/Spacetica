CREATE OR REPLACE FUNCTION public.get_bank_overview()
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
  SELECT private.get_bank_overview()
    || jsonb_build_object('server_time', pg_catalog.clock_timestamp());
$function$;
