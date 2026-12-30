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
      AND trunc(tank.quantity_l, 3) >= 0.001
      AND good.functional_type = 'fuel'
      AND good.fuel_type = ANY(COALESCE(engine.accepted_fuel_types, ARRAY[]::text[]))
  );
$function$;

CREATE OR REPLACE FUNCTION private.process_expired_ship_rescue_missions()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $body$
DECLARE
  v_now timestamptz := clock_timestamp();
  v_candidate record;
  v_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
  v_landed_planet smallint;
  v_processed integer := 0;
BEGIN
  FOR v_candidate IN
    SELECT r.id, r.ship_id FROM public.ship_rescue_missions AS r
    WHERE r.status = 'recovery_window' AND r.stranded_at + interval '3 hours' <= v_now
    ORDER BY r.stranded_at, r.id LIMIT 100
  LOOP
    SELECT s.* INTO v_ship FROM public.ships AS s
    WHERE s.id = v_candidate.ship_id FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN CONTINUE; END IF;

    SELECT r.* INTO v_mission FROM public.ship_rescue_missions AS r
    WHERE r.id = v_candidate.id AND r.status = 'recovery_window'
      AND r.stranded_at + interval '3 hours' <= v_now
    FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN CONTINUE; END IF;

    IF v_ship.fuel > 0 THEN
      UPDATE public.ship_rescue_missions SET status = 'recovered', recovered_at = v_now
      WHERE id = v_mission.id;
      CONTINUE;
    END IF;

    IF v_mission.travel_id IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM public.ship_planetary_travels AS t
        WHERE t.id = v_mission.travel_id AND t.status = 'out_of_fuel'
          AND t.completed_at IS NULL AND v_ship.space_x IS NOT NULL AND v_ship.space_y IS NOT NULL
      ) THEN
        UPDATE public.ship_rescue_missions SET status = 'recovered', recovered_at = v_now
        WHERE id = v_mission.id;
        CONTINUE;
      END IF;
      UPDATE public.ship_planetary_travels SET completed_at = v_now
      WHERE id = v_mission.travel_id AND completed_at IS NULL AND status = 'out_of_fuel';
    ELSE
      IF NOT EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels AS t
        WHERE t.id = v_mission.interplanetary_travel_id AND t.status = 'out_of_fuel'
          AND t.completed_at IS NULL AND v_ship.local_zone_trip_id = t.id
          AND v_ship.local_zone_side IS NOT NULL AND v_ship.local_zone_coordinate IS NOT NULL
      ) THEN
        UPDATE public.ship_rescue_missions SET status = 'recovered', recovered_at = v_now
        WHERE id = v_mission.id;
        CONTINUE;
      END IF;
      UPDATE public.ship_interplanetary_travels SET completed_at = v_now
      WHERE id = v_mission.interplanetary_travel_id
        AND completed_at IS NULL AND status = 'out_of_fuel';
    END IF;

    UPDATE public.ship_rescue_missions SET status = 'available', stranded_at = v_now
    WHERE id = v_mission.id AND status = 'recovery_window';
  END LOOP;

  FOR v_candidate IN
    SELECT r.id, r.ship_id FROM public.ship_rescue_missions AS r
    WHERE r.status IN ('available', 'accepted') AND r.stranded_at + interval '3 hours' <= v_now
    ORDER BY r.stranded_at, r.id LIMIT 100
  LOOP
    SELECT s.* INTO v_ship FROM public.ships AS s
    WHERE s.id = v_candidate.ship_id FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN CONTINUE; END IF;

    SELECT r.* INTO v_mission FROM public.ship_rescue_missions AS r
    WHERE r.id = v_candidate.id AND r.status IN ('available', 'accepted')
      AND r.stranded_at + interval '3 hours' <= v_now
    FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN CONTINUE; END IF;

    IF v_ship.fuel > 0 THEN
      UPDATE public.ship_rescue_missions SET status = 'recovered', recovered_at = v_now
      WHERE id = v_mission.id;
      CONTINUE;
    END IF;

    IF v_mission.travel_id IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM public.ship_planetary_travels AS t
        WHERE t.id = v_mission.travel_id AND t.status = 'out_of_fuel'
          AND t.completed_at IS NOT NULL AND v_ship.space_x IS NOT NULL AND v_ship.space_y IS NOT NULL
      ) THEN
        UPDATE public.ship_rescue_missions SET status = 'recovered', recovered_at = v_now
        WHERE id = v_mission.id;
        CONTINUE;
      END IF;
    ELSE
      IF NOT EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels AS t
        WHERE t.id = v_mission.interplanetary_travel_id AND t.status = 'out_of_fuel'
          AND t.completed_at IS NOT NULL AND v_ship.local_zone_trip_id = t.id
          AND v_ship.local_zone_side IS NOT NULL AND v_ship.local_zone_coordinate IS NOT NULL
      ) THEN
        UPDATE public.ship_rescue_missions SET status = 'recovered', recovered_at = v_now
        WHERE id = v_mission.id;
        CONTINUE;
      END IF;
    END IF;

    SELECT p.planet_number INTO v_landed_planet FROM public.planets AS p
    WHERE p.system_x = v_mission.system_x AND p.system_y = v_mission.system_y
      AND p.system_z = v_mission.system_z ORDER BY random() LIMIT 1;
    IF NOT FOUND THEN CONTINUE; END IF;

    UPDATE public.ships AS s SET planet_number = v_landed_planet,
      space_x = NULL, space_y = NULL, local_zone_trip_id = NULL,
      local_zone_side = NULL, local_zone_coordinate = NULL
    WHERE s.id = v_ship.id;

    UPDATE public.ship_rescue_missions AS r SET status = 'drifted',
      drifted_at = v_now, drifted_planet_number = v_landed_planet
    WHERE r.id = v_mission.id;
    v_processed := v_processed + 1;
  END LOOP;
  RETURN v_processed;
END;
$body$;

DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.transfer_liquid_tank_to_engine(uuid,numeric)'::regprocedure);
  v_old := '  v_trip_status text;' || chr(10) || 'BEGIN';
  v_new := '  v_trip_status text;' || chr(10)
    || '  v_rescue_mission_id uuid;' || chr(10)
    || '  v_rescue_deadline timestamptz;' || chr(10) || 'BEGIN';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'ENGINE_TRANSFER_DECLARATION_MARKER_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := '  -- Manual transfers are instantaneous during transit, but cannot interrupt' || chr(10)
    || '  -- an automatic 60-second refueling session or operate on a closed trip.' || chr(10)
    || '  IF v_preparation.travel_type IN (''planetary'',''interplanetary'')' || chr(10)
    || '     AND v_trip_status IS DISTINCT FROM ''in_transit'' THEN' || chr(10)
    || '    RETURN jsonb_build_object(''error'',''FUEL_TRANSFER_REQUIRES_REFUELING_STOP'');' || chr(10)
    || '  END IF;';
  v_new := '  IF v_preparation.travel_type IN (''planetary'',''interplanetary'') AND v_trip_status = ''out_of_fuel'' THEN' || chr(10)
    || '    SELECT r.id, r.stranded_at + interval ''3 hours'' INTO v_rescue_mission_id, v_rescue_deadline' || chr(10)
    || '    FROM public.ship_rescue_missions AS r WHERE r.ship_id = v_preparation.ship_id' || chr(10)
    || '      AND r.status = ''recovery_window''' || chr(10)
    || '      AND (r.travel_id = v_preparation.trip_id OR r.interplanetary_travel_id = v_preparation.trip_id)' || chr(10)
    || '    FOR UPDATE;' || chr(10)
    || '    IF NOT FOUND OR v_rescue_deadline <= v_preparation.refill_at THEN' || chr(10)
    || '      RETURN jsonb_build_object(''error'',''SHIPWRECK_RESCUE_ALREADY_REQUIRED'');' || chr(10)
    || '    END IF;' || chr(10)
    || '  ELSIF v_preparation.travel_type IN (''planetary'',''interplanetary'') AND v_trip_status IS DISTINCT FROM ''in_transit'' THEN' || chr(10)
    || '    RETURN jsonb_build_object(''error'',''FUEL_TRANSFER_REQUIRES_REFUELING_STOP'');' || chr(10)
    || '  END IF;' || chr(10)
    || '  IF v_preparation.travel_type = ''stationary'' AND EXISTS (' || chr(10)
    || '    SELECT 1 FROM public.ship_rescue_missions AS r WHERE r.ship_id = v_preparation.ship_id' || chr(10)
    || '      AND r.stranded_player_id = v_user_id AND r.status IN (''available'',''accepted'')) THEN' || chr(10)
    || '    RETURN jsonb_build_object(''error'',''SHIPWRECK_RESCUE_ALREADY_REQUIRED'');' || chr(10)
    || '  END IF;';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'ENGINE_TRANSFER_GUARD_MARKER_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := '    UPDATE public.ship_planetary_travels' || chr(10)
    || '    SET fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at),' || chr(10)
    || '        fuel_warning_at = CASE' || chr(10)
    || '          WHEN v_new_fuel > v_ship.max_fuel * 0.10 THEN NULL' || chr(10)
    || '          ELSE fuel_warning_at' || chr(10)
    || '        END' || chr(10)
    || '    WHERE id = v_preparation.trip_id AND completed_at IS NULL;';
  v_new := '    UPDATE public.ship_planetary_travels' || chr(10)
    || '    SET arrives_at = CASE WHEN v_trip_status = ''out_of_fuel'' THEN arrives_at + GREATEST(interval ''0'', v_preparation.refill_at - fuel_accounted_until) ELSE arrives_at END,' || chr(10)
    || '        fuel_paused_seconds = CASE WHEN v_trip_status = ''out_of_fuel'' THEN fuel_paused_seconds + GREATEST(0, EXTRACT(EPOCH FROM (v_preparation.refill_at - fuel_accounted_until))::numeric) ELSE fuel_paused_seconds END,' || chr(10)
    || '        fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at),' || chr(10)
    || '        status = CASE WHEN v_trip_status = ''out_of_fuel'' THEN ''in_transit'' ELSE status END,' || chr(10)
    || '        fuel_warning_at = CASE WHEN v_new_fuel > v_ship.max_fuel * 0.10 THEN NULL ELSE fuel_warning_at END' || chr(10)
    || '    WHERE id = v_preparation.trip_id AND completed_at IS NULL;';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'ENGINE_TRANSFER_PLANETARY_UPDATE_MARKER_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := '    UPDATE public.ship_interplanetary_travels' || chr(10)
    || '    SET fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at),' || chr(10)
    || '        fuel_warning_at = CASE' || chr(10)
    || '          WHEN v_new_fuel > v_ship.max_fuel * 0.10 THEN NULL' || chr(10)
    || '          ELSE fuel_warning_at' || chr(10)
    || '        END' || chr(10)
    || '    WHERE id = v_preparation.trip_id AND completed_at IS NULL;';
  v_new := '    UPDATE public.ship_interplanetary_travels' || chr(10)
    || '    SET arrives_at = CASE WHEN v_trip_status = ''out_of_fuel'' THEN arrives_at + GREATEST(interval ''0'', v_preparation.refill_at - fuel_accounted_until) ELSE arrives_at END,' || chr(10)
    || '        fuel_paused_seconds = CASE WHEN v_trip_status = ''out_of_fuel'' THEN fuel_paused_seconds + GREATEST(0, EXTRACT(EPOCH FROM (v_preparation.refill_at - fuel_accounted_until))::numeric) ELSE fuel_paused_seconds END,' || chr(10)
    || '        fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at),' || chr(10)
    || '        status = CASE WHEN v_trip_status = ''out_of_fuel'' THEN ''in_transit'' ELSE status END,' || chr(10)
    || '        fuel_warning_at = CASE WHEN v_new_fuel > v_ship.max_fuel * 0.10 THEN NULL ELSE fuel_warning_at END' || chr(10)
    || '    WHERE id = v_preparation.trip_id AND completed_at IS NULL;';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'ENGINE_TRANSFER_INTERPLANETARY_UPDATE_MARKER_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := '  IF v_preparation.trip_id IS NOT NULL THEN';
  v_new := '  IF v_rescue_mission_id IS NOT NULL THEN' || chr(10)
    || '    UPDATE public.ship_rescue_missions SET status = ''recovered'', recovered_at = v_preparation.refill_at' || chr(10)
    || '    WHERE id = v_rescue_mission_id AND status = ''recovery_window'';' || chr(10)
    || '  END IF;' || chr(10) || chr(10) || v_old;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'ENGINE_TRANSFER_MISSION_MARKER_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END
$migration$;