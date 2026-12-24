
CREATE OR REPLACE FUNCTION public.stop_planetary_travel()
RETURNS public.ship_planetary_travels
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  RETURN private.stop_planetary_travel();
END;
$function$;

REVOKE ALL ON FUNCTION private.stop_planetary_travel() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.stop_planetary_travel() TO authenticated;

REVOKE ALL ON FUNCTION public.stop_planetary_travel() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.stop_planetary_travel() TO authenticated;
