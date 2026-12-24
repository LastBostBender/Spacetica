-- Permit manual engine refills from installed liquid tanks during active local flight.
-- Travel fuel is settled before transfer; automatic technical-stop sessions remain exclusive.

DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef(
    'private.transfer_liquid_tank_to_engine(uuid,numeric)'::regprocedure
  );

  v_old := $old$
  v_remaining numeric(14,6);
$old$;
  v_new := $new$
  v_remaining numeric(14,6);
  v_trip_status text;
$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'ENGINE_TRANSFER_DECLARATION_MARKER_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$
  IF v_preparation.travel_type IN ('planetary','interplanetary') THEN
    RETURN jsonb_build_object('error','FUEL_TRANSFER_REQUIRES_REFUELING_STOP');
  END IF;
$old$;
  v_new := $new$
  IF v_preparation.travel_type = 'planetary' THEN
    SELECT t.status
    INTO v_trip_status
    FROM public.ship_planetary_travels AS t
    WHERE t.id = v_preparation.trip_id
      AND t.completed_at IS NULL
    FOR UPDATE;
  ELSIF v_preparation.travel_type = 'interplanetary' THEN
    SELECT t.status
    INTO v_trip_status
    FROM public.ship_interplanetary_travels AS t
    WHERE t.id = v_preparation.trip_id
      AND t.completed_at IS NULL
    FOR UPDATE;
  END IF;

  -- Manual transfers are instantaneous during transit, but cannot interrupt
  -- an automatic 60-second refueling session or operate on a closed trip.
  IF v_preparation.travel_type IN ('planetary','interplanetary')
     AND v_trip_status IS DISTINCT FROM 'in_transit' THEN
    RETURN jsonb_build_object('error','FUEL_TRANSFER_REQUIRES_REFUELING_STOP');
  END IF;
$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'ENGINE_TRANSFER_FLIGHT_GUARD_MARKER_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$
    SET fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at)
    WHERE id = v_preparation.trip_id AND completed_at IS NULL;
$old$;
  v_new := $new$
    SET fuel_accounted_until = GREATEST(fuel_accounted_until, v_preparation.refill_at),
        fuel_warning_at = CASE
          WHEN v_new_fuel > v_ship.max_fuel * 0.10 THEN NULL
          ELSE fuel_warning_at
        END
    WHERE id = v_preparation.trip_id AND completed_at IS NULL;
$new$;
  IF (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old) <> 2 THEN
    RAISE EXCEPTION 'ENGINE_TRANSFER_TRAVEL_UPDATE_MARKER_COUNT_MISMATCH';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  EXECUTE v_definition;
END
$migration$;

COMMENT ON FUNCTION private.transfer_liquid_tank_to_engine(uuid,numeric) IS
  'Transfers compatible reserve-tank fuel to the engine during active local flight or while docked. Settles elapsed travel consumption first, preserves automatic refueling stops, and reschedules the next fuel event.';
