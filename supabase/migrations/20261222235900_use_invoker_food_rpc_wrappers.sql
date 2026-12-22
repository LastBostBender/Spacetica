CREATE OR REPLACE FUNCTION public.mount_ship_food(p_good_code text)
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path TO ''
AS $function$
  SELECT private.mount_ship_food(p_good_code,NULL);
$function$;

CREATE OR REPLACE FUNCTION public.unmount_ship_food()
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path TO ''
AS $function$
  SELECT private.unmount_ship_food();
$function$;

CREATE OR REPLACE FUNCTION public.reload_ship_food()
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path TO ''
AS $function$
  SELECT private.reload_ship_food();
$function$;

NOTIFY pgrst, 'reload schema';
