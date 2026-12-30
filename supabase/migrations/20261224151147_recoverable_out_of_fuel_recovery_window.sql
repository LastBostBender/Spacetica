ALTER TABLE public.ship_rescue_missions
  ADD COLUMN IF NOT EXISTS recovered_at timestamptz;
ALTER TABLE public.ship_rescue_missions
  DROP CONSTRAINT IF EXISTS ship_rescue_missions_resolution_state;
ALTER TABLE public.ship_rescue_missions
  ADD CONSTRAINT ship_rescue_missions_resolution_state CHECK (
    ((accepted_by_player_id IS NULL AND accepted_at IS NULL)
      OR (accepted_by_player_id IS NOT NULL AND accepted_at IS NOT NULL))
    AND (
      (status = 'available' AND accepted_by_player_id IS NULL AND rescued_at IS NULL
        AND rescued_by_player_id IS NULL AND drifted_at IS NULL AND drifted_planet_number IS NULL AND recovered_at IS NULL)
      OR (status = 'recovery_window' AND accepted_by_player_id IS NULL AND rescued_at IS NULL
        AND rescued_by_player_id IS NULL AND drifted_at IS NULL AND drifted_planet_number IS NULL AND recovered_at IS NULL)
      OR (status = 'accepted' AND accepted_by_player_id IS NOT NULL AND rescued_at IS NULL
        AND rescued_by_player_id IS NULL AND drifted_at IS NULL AND drifted_planet_number IS NULL AND recovered_at IS NULL)
      OR (status = 'rescued' AND accepted_by_player_id IS NOT NULL AND rescued_at IS NOT NULL
        AND rescued_by_player_id IS NOT NULL AND drifted_at IS NULL AND drifted_planet_number IS NULL AND recovered_at IS NULL)
      OR (status = 'drifted' AND rescued_at IS NULL AND rescued_by_player_id IS NULL
        AND drifted_at IS NOT NULL AND drifted_planet_number IS NOT NULL AND recovered_at IS NULL)
      OR (status = 'recovered' AND rescued_at IS NULL AND rescued_by_player_id IS NULL
        AND drifted_at IS NULL AND drifted_planet_number IS NULL AND recovered_at IS NOT NULL)
    )
  );

CREATE OR REPLACE FUNCTION private.ship_has_compatible_fuel_in_tanks(p_ship_id uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.ships AS s
    JOIN public.ship_modules AS engine_module ON engine_module.ship_id = s.id
    JOIN public.ship_module_catalog AS engine
      ON engine.module_code = engine_module.module_code AND engine.family = 'engine'
    JOIN public.ship_modules AS tank_module ON tank_module.ship_id = s.id
    JOIN public.ship_module_catalog AS tank_catalog
      ON tank_catalog.module_code = tank_module.module_code AND tank_catalog.family = 'liquid_tank'
    JOIN private.ship_liquid_tank_contents AS tank ON tank.ship_module_id = tank_module.id
    JOIN public.goods AS good ON good.code = tank.good_code
    WHERE s.id = p_ship_id AND s.fuel < s.max_fuel
      AND tank.quantity_l > 0.0005 AND good.functional_type = 'fuel'
      AND good.fuel_type = ANY(COALESCE(engine.accepted_fuel_types, ARRAY[]::text[]))
  );
$function$;
REVOKE ALL ON FUNCTION private.ship_has_compatible_fuel_in_tanks(uuid) FROM PUBLIC, anon, authenticated;

DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
  v_function_name text;
BEGIN
  FOREACH v_function_name IN ARRAY ARRAY[
    'private.process_planetary_travel_ticks(uuid)',
    'private.process_interplanetary_travel_ticks(uuid)'
  ]
  LOOP
    v_definition := pg_get_functiondef(v_function_name::regprocedure);
    IF v_function_name = 'private.process_planetary_travel_ticks(uuid)' THEN
      v_old := '  rescue_coordinate text;' || chr(10) || '  completed_count integer := 0;';
      v_new := '  rescue_coordinate text;' || chr(10)
        || '  v_has_compatible_fuel boolean;' || chr(10)
        || '  completed_count integer := 0;';
    ELSE
      v_old := '  rescue_coordinate text;' || chr(10)
        || '  origin_coordinate text;' || chr(10)
        || '  destination_coordinate text;' || chr(10)
        || '  completed_count integer := 0;';
      v_new := '  rescue_coordinate text;' || chr(10)
        || '  origin_coordinate text;' || chr(10)
        || '  destination_coordinate text;' || chr(10)
        || '  v_has_compatible_fuel boolean;' || chr(10)
        || '  completed_count integer := 0;';
    END IF;
    IF position(v_old IN v_definition) = 0 THEN
      RAISE EXCEPTION 'TRAVEL_TICK_DECLARATION_MARKER_NOT_FOUND: %',v_function_name;
    END IF;
    v_definition := replace(v_definition, v_old, v_new);

    v_old := '    WHERE t.completed_at IS NULL' || chr(10)
      || '      AND (p_player_id IS NULL OR s.player_id = p_player_id)';
    v_new := '    WHERE t.completed_at IS NULL' || chr(10)
      || '      AND t.status <> ''out_of_fuel''' || chr(10)
      || '      AND (p_player_id IS NULL OR s.player_id = p_player_id)';
    IF position(v_old IN v_definition) = 0 THEN
      RAISE EXCEPTION 'TRAVEL_TICK_FILTER_MARKER_NOT_FOUND: %',v_function_name;
    END IF;
    v_definition := replace(v_definition, v_old, v_new);

    v_old := '      UPDATE public.ships' || chr(10)
      || '      SET fuel = 0,' || chr(10)
      || '          fuel_type = NULL,';
    v_new := '      v_has_compatible_fuel :=' || chr(10)
      || '        private.ship_has_compatible_fuel_in_tanks(active_trip.ship_id);' || chr(10) || chr(10)
      || v_old;
    IF position(v_old IN v_definition) = 0 THEN
      RAISE EXCEPTION 'TRAVEL_TICK_STOP_MARKER_NOT_FOUND: %',v_function_name;
    END IF;
    v_definition := replace(v_definition, v_old, v_new);

    v_old := 'completed_at = stopped_at,';
    v_new := 'completed_at = CASE WHEN v_has_compatible_fuel THEN NULL ELSE stopped_at END,';
    IF position(v_old IN v_definition) = 0 THEN
      RAISE EXCEPTION 'TRAVEL_TICK_COMPLETION_MARKER_NOT_FOUND: %',v_function_name;
    END IF;
    v_definition := replace(v_definition, v_old, v_new);

    v_old := '        stranded_at' || chr(10) || '      )' || chr(10) || '      VALUES (';
    v_new := '        stranded_at,' || chr(10) || '        status' || chr(10)
      || '      )' || chr(10) || '      VALUES (';
    IF position(v_old IN v_definition) = 0 THEN
      RAISE EXCEPTION 'TRAVEL_TICK_RESCUE_COLUMNS_MARKER_NOT_FOUND: %',v_function_name;
    END IF;
    v_definition := replace(v_definition, v_old, v_new);

    v_old := '        stopped_at' || chr(10) || '      )' || chr(10) || '      ON CONFLICT';
    v_new := '        stopped_at,' || chr(10)
      || '        CASE WHEN v_has_compatible_fuel THEN ''recovery_window'' ELSE ''available'' END'
      || chr(10) || '      )' || chr(10) || '      ON CONFLICT';
    IF position(v_old IN v_definition) = 0 THEN
      RAISE EXCEPTION 'TRAVEL_TICK_RESCUE_VALUES_MARKER_NOT_FOUND: %',v_function_name;
    END IF;
    v_definition := replace(v_definition, v_old, v_new);
    EXECUTE v_definition;
  END LOOP;

  v_definition := pg_get_functiondef('private.process_food_consumption_ticks(uuid)'::regprocedure);
  v_old := 't.food_accounted_until,t.completed_at,t.arrives_at,';
  v_new := 't.food_accounted_until,t.completed_at,t.arrives_at,t.status,';
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'FOOD_TICK_SELECT_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := 'WHERE t.food_accounted_until < LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)';
  v_new := 'WHERE t.food_accounted_until < CASE WHEN t.status = ''out_of_fuel'' AND t.completed_at IS NULL THEN v_tick_time ELSE LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at) END';
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'FOOD_TICK_FILTER_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := 'v_effective_until := LEAST(' || chr(10)
    || '      v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at' || chr(10)
    || '    );';
  v_new := 'v_effective_until := CASE' || chr(10)
    || '      WHEN v_trip.status = ''out_of_fuel'' AND v_trip.completed_at IS NULL THEN v_tick_time' || chr(10)
    || '      ELSE LEAST(v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at)' || chr(10)
    || '    END;';
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'FOOD_TICK_EFFECTIVE_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.process_water_consumption_ticks(uuid)'::regprocedure);
  v_old := 't.water_accounted_until,t.completed_at,t.arrives_at,';
  v_new := 't.water_accounted_until,t.completed_at,t.arrives_at,t.status,';
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'WATER_TICK_SELECT_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := 'WHERE t.water_accounted_until < LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)';
  v_new := 'WHERE t.water_accounted_until < CASE WHEN t.status = ''out_of_fuel'' AND t.completed_at IS NULL THEN v_tick_time ELSE LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at) END';
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'WATER_TICK_FILTER_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := 'v_effective_until := LEAST(' || chr(10)
    || '      v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at' || chr(10)
    || '    );';
  v_new := 'v_effective_until := CASE' || chr(10)
    || '      WHEN v_trip.status = ''out_of_fuel'' AND v_trip.completed_at IS NULL THEN v_tick_time' || chr(10)
    || '      ELSE LEAST(v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at)' || chr(10)
    || '    END;';
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'WATER_TICK_EFFECTIVE_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.get_ship_rescue_missions_board()'::regprocedure);
  v_old := '      AND r.status = ''available''' || chr(10)
    || '      AND r.rescued_at IS NULL' || chr(10)
    || '      AND r.drifted_at IS NULL' || chr(10)
    || '      AND r.stranded_at + interval ''3 hours'' > clock_timestamp()';
  v_new := '      AND r.status IN (''available'', ''accepted'', ''recovery_window'')' || chr(10)
    || '      AND r.rescued_at IS NULL' || chr(10)
    || '      AND r.drifted_at IS NULL' || chr(10)
    || '      AND r.recovered_at IS NULL' || chr(10)
    || '      AND r.stranded_at + interval ''3 hours'' > clock_timestamp()';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'RESCUE_BOARD_OWNER_POSITION_MARKER_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END
$migration$;