CREATE OR REPLACE FUNCTION public.get_ship_rescue_missions_board()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_board jsonb;
  v_npc_board jsonb;
  v_active_npc_missions jsonb;
BEGIN
  v_board := private.get_ship_rescue_missions_board();
  v_npc_board := private.get_planetary_npc_rescue_mission_board();

  SELECT COALESCE(
    jsonb_agg(
      mission.value || jsonb_build_object(
        'returning',
        EXISTS (
          SELECT 1
          FROM public.ship_interplanetary_travels AS travel
          WHERE travel.npc_rescue_mission_id = (mission.value ->> 'id')::uuid
            AND travel.direction = 'returning'
            AND travel.completed_at IS NULL
        )
      )
      ORDER BY mission.ordinality
    ),
    '[]'::jsonb
  )
  INTO v_active_npc_missions
  FROM jsonb_array_elements(
    COALESCE(v_npc_board -> 'active_npc_rescue_missions', '[]'::jsonb)
  ) WITH ORDINALITY AS mission(value, ordinality);

  RETURN jsonb_set(
    jsonb_set(
      v_board,
      '{rescue_targets}',
      COALESCE(v_board -> 'rescue_targets', '[]'::jsonb)
        || private.get_planetary_npc_rescue_targets(),
      true
    ),
    '{active_npc_rescue_missions}',
    v_active_npc_missions,
    true
  );
END;
$function$;
