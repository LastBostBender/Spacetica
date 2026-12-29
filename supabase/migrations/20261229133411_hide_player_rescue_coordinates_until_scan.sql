CREATE OR REPLACE FUNCTION public.get_planetary_demand_board()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_board jsonb;
  v_npc_board jsonb;
  v_available_npc jsonb;
  v_available_player_rescue jsonb;
  v_active_npc jsonb;
  v_ship_id uuid;
BEGIN
  v_board := private.get_planetary_demand_board();
  v_npc_board := private.get_planetary_npc_rescue_mission_board();

  SELECT s.id INTO v_ship_id
  FROM public.ships s
  WHERE s.player_id = auth.uid();

  SELECT COALESCE(jsonb_agg(m.value || jsonb_build_object('coordinate', NULL)), '[]'::jsonb)
  INTO v_available_player_rescue
  FROM jsonb_array_elements(COALESCE(v_board->'available_rescue_missions','[]'::jsonb)) m(value);

  SELECT COALESCE(jsonb_agg(m.value || jsonb_build_object('coordinate', NULL)), '[]'::jsonb)
  INTO v_available_npc
  FROM jsonb_array_elements(COALESCE(v_npc_board->'available_npc_rescue_missions','[]'::jsonb)) m(value);

  SELECT COALESCE(jsonb_agg(
    m.value || jsonb_build_object(
      'coordinate',
      CASE WHEN d.scanned_at IS NOT NULL AND private.has_functional_rescue_probe(v_ship_id)
        THEN d.coordinate ELSE NULL END
    )
  ), '[]'::jsonb)
  INTO v_active_npc
  FROM jsonb_array_elements(COALESCE(v_npc_board->'active_npc_rescue_missions','[]'::jsonb)) m(value)
  JOIN public.planetary_npc_rescue_details d
    ON d.mission_id = (m.value->>'id')::uuid;

  RETURN v_board || jsonb_build_object(
    'available_rescue_missions', v_available_player_rescue,
    'available_npc_rescue_missions', v_available_npc,
    'active_npc_rescue_missions', v_active_npc,
    'active_missions_count',
      jsonb_array_length(COALESCE(v_board->'active_missions','[]'::jsonb))
      + jsonb_array_length(COALESCE(v_active_npc,'[]'::jsonb))
  );
END;
$function$
;
