
CREATE OR REPLACE FUNCTION public.stop_planetary_travel()
RETURNS public.ship_planetary_travels
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  -- Execute the private, ownership-checked implementation with its owner
  -- privileges; keep the public entry point restricted to authenticated users.
  RETURN private.stop_planetary_travel();
END;
$function$;

REVOKE ALL ON FUNCTION public.stop_planetary_travel() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.stop_planetary_travel() TO authenticated;
