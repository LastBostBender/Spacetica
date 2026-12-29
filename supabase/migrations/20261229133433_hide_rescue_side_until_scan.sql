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

  SELECT COALESCE(jsonb_agg(m.value || jsonb_build_object('coordinate', NULL, 'side', NULL)), '[]'::jsonb)
  INTO v_available_player_rescue
  FROM jsonb_array_elements(COALESCE(v_board->'available_rescue_missions','[]'::jsonb)) m(value);

  SELECT COALESCE(jsonb_agg(m.value || jsonb_build_object('coordinate', NULL)), '[]'::jsonb)
  INTO v_available_npc
  FROM jsonb_array_elements(COALESCE(v_npc_board->'available_npc_rescue_missions','[]'::jsonb)) m(value);

  SELECT COALESCE(jsonb_agg(
    m.value || jsonb_build_object(
      'coordinate',
      CASE WHEN d.scanned_at IS NOT NULL AND private.has_functional_rescue_probe(v_ship_id)
        THEN d.coordinate ELSE NULL END,
      'side', CASE WHEN d.scanned_at IS NOT NULL AND private.has_functional_rescue_probe(v_ship_id)
        THEN d.side ELSE NULL END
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

CREATE OR REPLACE FUNCTION public.get_ship_rescue_missions_board()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_board jsonb;
  v_available jsonb;
  v_active jsonb;
  v_targets jsonb;
  v_npc_board jsonb;
  v_npc_active jsonb;
  v_ship public.ships%ROWTYPE;
  v_has_probe boolean;
BEGIN
  v_board := private.get_ship_rescue_missions_board();
  v_npc_board := private.get_planetary_npc_rescue_mission_board();

  SELECT s.* INTO v_ship FROM public.ships s WHERE s.player_id = auth.uid();
  v_has_probe := FOUND AND private.has_functional_rescue_probe(v_ship.id);

  SELECT COALESCE(jsonb_agg(m.value || jsonb_build_object(
    'mission_type', 'ship_rescue',
    'coordinate', NULL,
    'side', NULL
  )), '[]'::jsonb)
  INTO v_available
  FROM jsonb_array_elements(COALESCE(v_board->'available_rescue_missions','[]'::jsonb)) m(value);

  SELECT COALESCE(jsonb_agg(
    m.value || jsonb_build_object(
      'mission_type', 'ship_rescue',
      'coordinate', CASE WHEN a.scanned_at IS NOT NULL AND v_has_probe
        THEN r.coordinate ELSE NULL END,
      'side', CASE WHEN a.scanned_at IS NOT NULL AND v_has_probe
        THEN r.side ELSE NULL END,
      'can_scan', (
        a.scanned_at IS NULL AND v_has_probe
        AND v_ship.x = r.system_x AND v_ship.y = r.system_y AND v_ship.z = r.system_z
        AND v_ship.planet_number = r.reference_planet_number
        AND v_ship.local_zone_coordinate IS NULL
        AND v_ship.local_zone_trip_id IS NULL
        AND v_ship.local_zone_planetary_trip_id IS NULL
        AND NOT EXISTS (SELECT 1 FROM public.ship_planetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
        AND NOT EXISTS (SELECT 1 FROM public.ship_interplanetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
      ),
      'returning', (
        COALESCE((m.value->>'towing')::boolean, false)
        AND EXISTS (
          SELECT 1 FROM public.ship_interplanetary_travels active_trip
          WHERE active_trip.ship_id = v_ship.id
            AND active_trip.completed_at IS NULL
        )
      ),
      'can_dock', COALESCE((m.value->>'can_dock')::boolean, false)
        AND a.scanned_at IS NOT NULL AND v_has_probe
    )
    ORDER BY m.ordinality
  ), '[]'::jsonb)
  INTO v_active
  FROM jsonb_array_elements(COALESCE(v_board->'active_rescue_missions','[]'::jsonb))
    WITH ORDINALITY m(value, ordinality)
  JOIN public.ship_rescue_mission_acceptances a
    ON a.mission_id = (m.value->>'id')::uuid AND a.player_id = auth.uid()
  JOIN public.ship_rescue_missions r ON r.id = a.mission_id;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'coordinate', r.coordinate,
    'side', r.side,
    'reference_planet_number', r.reference_planet_number,
    'mission_type', 'ship_rescue'
  ) ORDER BY r.stranded_at, r.id), '[]'::jsonb)
  INTO v_targets
  FROM public.ship_rescue_missions r
  JOIN public.ship_rescue_mission_acceptances a
    ON a.mission_id = r.id AND a.player_id = auth.uid()
  WHERE v_has_probe
    AND a.scanned_at IS NOT NULL
    AND r.status = 'available'
    AND r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
    AND r.stranded_at + interval '3 hours' > clock_timestamp();

  SELECT COALESCE(jsonb_agg(
    m.value || jsonb_build_object(
      'coordinate',
      CASE WHEN d.scanned_at IS NOT NULL AND v_has_probe
        THEN d.coordinate ELSE NULL END,
      'side', CASE WHEN d.scanned_at IS NOT NULL AND v_has_probe
        THEN d.side ELSE NULL END,
      'can_scan', (
        d.target_status = 'available' AND d.scanned_at IS NULL AND v_has_probe
        AND v_ship.x = (m.value->>'system_x')::smallint
        AND v_ship.y = (m.value->>'system_y')::smallint
        AND v_ship.z = (m.value->>'system_z')::smallint
        AND v_ship.planet_number = d.reference_planet_number
        AND v_ship.local_zone_coordinate IS NULL
        AND v_ship.local_zone_trip_id IS NULL
        AND v_ship.local_zone_planetary_trip_id IS NULL
        AND NOT EXISTS (SELECT 1 FROM public.ship_planetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
        AND NOT EXISTS (SELECT 1 FROM public.ship_interplanetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
      ),
      'can_dock', COALESCE((m.value->>'can_dock')::boolean, false)
        AND d.scanned_at IS NOT NULL AND v_has_probe
    )
    ORDER BY m.ordinality
  ), '[]'::jsonb)
  INTO v_npc_active
  FROM jsonb_array_elements(COALESCE(v_npc_board->'active_npc_rescue_missions','[]'::jsonb))
    WITH ORDINALITY m(value, ordinality)
  JOIN public.planetary_npc_rescue_details d
    ON d.mission_id = (m.value->>'id')::uuid;

  SELECT COALESCE(v_targets,'[]'::jsonb) || COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'id', m.id,
      'coordinate', d.coordinate,
      'side', d.side,
      'reference_planet_number', d.reference_planet_number,
      'mission_type', 'npc_rescue'
    ) ORDER BY m.accepted_at, m.id)
    FROM public.planetary_demand_missions m
    JOIN public.planetary_npc_rescue_details d ON d.mission_id = m.id
    WHERE v_has_probe
      AND m.mission_type = 'npc_rescue'
      AND m.status = 'accepted'
      AND m.player_id = auth.uid()
      AND d.target_status = 'available'
      AND d.scanned_at IS NOT NULL
      AND m.system_x = v_ship.x AND m.system_y = v_ship.y AND m.system_z = v_ship.z
  ), '[]'::jsonb)
  INTO v_targets;

  RETURN jsonb_set(
    jsonb_set(
      jsonb_set(
        v_board,
        '{available_rescue_missions}', COALESCE(v_available,'[]'::jsonb), true
      ),
      '{active_rescue_missions}', COALESCE(v_active,'[]'::jsonb), true
    ),
    '{rescue_targets}', COALESCE(v_targets,'[]'::jsonb), true
  ) || jsonb_build_object('active_npc_rescue_missions', COALESCE(v_npc_active,'[]'::jsonb));
END;
$function$
;
