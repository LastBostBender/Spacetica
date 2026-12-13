CREATE OR REPLACE FUNCTION public.get_ship_rescue_missions_board()
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT private.get_ship_rescue_missions_board();
$function$;

CREATE OR REPLACE FUNCTION public.accept_ship_rescue_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT private.accept_ship_rescue_mission(p_mission_id);
$function$;

REVOKE ALL ON FUNCTION public.get_ship_rescue_missions_board() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.accept_ship_rescue_mission(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.get_ship_rescue_missions_board() TO authenticated;
GRANT EXECUTE ON FUNCTION public.accept_ship_rescue_mission(uuid) TO authenticated;
