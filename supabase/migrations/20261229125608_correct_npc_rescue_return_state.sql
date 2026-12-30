CREATE OR REPLACE FUNCTION public.get_planetary_demand_board()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_board jsonb;
  v_npc_board jsonb;
  v_rescue_board jsonb;
BEGIN
  v_board := private.get_planetary_demand_board();
  v_npc_board := private.get_planetary_npc_rescue_mission_board();
  v_rescue_board := public.get_ship_rescue_missions_board();

  v_npc_board := jsonb_set(
    v_npc_board,
    '{active_npc_rescue_missions}',
    COALESCE(v_rescue_board -> 'active_npc_rescue_missions', '[]'::jsonb),
    true
  );

  RETURN v_board || v_npc_board || jsonb_build_object(
    'active_missions_count',
    jsonb_array_length(COALESCE(v_board -> 'active_missions', '[]'::jsonb))
      + jsonb_array_length(COALESCE(v_npc_board -> 'active_npc_rescue_missions', '[]'::jsonb))
  );
END;
$function$;
