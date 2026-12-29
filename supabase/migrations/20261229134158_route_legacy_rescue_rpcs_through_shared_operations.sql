CREATE OR REPLACE FUNCTION public.dock_planetary_npc_rescue_mission(p_mission_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT private.dock_planetary_npc_rescue_mission(p_mission_id);
$function$
;

CREATE OR REPLACE FUNCTION public.dock_ship_rescue_mission(p_mission_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT private.dock_ship_rescue_mission(p_mission_id);
$function$
;

CREATE OR REPLACE FUNCTION public.start_planetary_npc_rescue_return(p_mission_id uuid)
 RETURNS ship_interplanetary_travels
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT private.start_planetary_npc_rescue_return(p_mission_id);
$function$
;

CREATE OR REPLACE FUNCTION public.start_ship_rescue_return(p_mission_id uuid)
 RETURNS ship_interplanetary_travels
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT private.start_ship_rescue_return(p_mission_id);
$function$
;
