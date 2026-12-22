CREATE OR REPLACE FUNCTION private.unmount_ship_food()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_good_code text;
  v_returned numeric(14,8);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);
  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error',v_preparation.error_code);
  END IF;
  PERFORM private.process_crew_payroll_ticks(v_user_id);

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id=v_preparation.ship_id
  FOR UPDATE;

  v_good_code := v_ship.mounted_food_good_code;
  v_returned := private.return_mounted_ship_food(v_ship.id);

  IF v_preparation.trip_id IS NOT NULL THEN
    IF v_ship.food_legacy<=0 THEN
      INSERT INTO private.ship_food_starvation_periods(
        ship_id,travel_type,travel_id,started_at
      )
      SELECT v_ship.id,v_preparation.travel_type,v_preparation.trip_id,clock_timestamp()
      WHERE NOT EXISTS (
        SELECT 1 FROM private.ship_food_starvation_periods AS p
        WHERE p.ship_id=v_ship.id
          AND p.travel_type=v_preparation.travel_type
          AND p.travel_id=v_preparation.trip_id
          AND p.ended_at IS NULL
      );
    END IF;

    -- The mounted quantity may have changed the next depletion boundary.
    PERFORM private.schedule_local_consumables_event(
      v_preparation.trip_id,v_preparation.travel_type
    );
  END IF;

  RETURN jsonb_build_object(
    'good_code',v_good_code,
    'quantity_returned',v_returned,
    'food',v_ship.food_legacy,
    'max_food',v_ship.max_food
  );
END;
$function$;

NOTIFY pgrst, 'reload schema';
