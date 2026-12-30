-- Route existing mission and carrier reservation cancellation penalties into system treasuries.

CREATE OR REPLACE FUNCTION private.cancel_planetary_demand_mission(p_mission_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship_reference public.ships%ROWTYPE;
  v_ship public.ships%ROWTYPE;
  v_mission_reference public.planetary_demand_missions%ROWTYPE;
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_treasury public.bank_treasuries%ROWTYPE;
  v_cancellation_fee bigint;
  v_new_credits bigint;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT m.*
  INTO v_mission_reference
  FROM public.planetary_demand_missions AS m
  WHERE m.id = p_mission_id
    AND m.player_id = v_user_id
    AND m.status = 'accepted';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_NOT_FOUND_OR_NOT_OWNED' USING ERRCODE = 'P0002';
  END IF;

  SELECT t.*
  INTO v_treasury
  FROM public.bank_treasuries AS t
  WHERE t.system_x = v_mission_reference.system_x
    AND t.system_y = v_mission_reference.system_y
    AND t.system_z = v_mission_reference.system_z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT m.*
  INTO v_mission
  FROM public.planetary_demand_missions AS m
  WHERE m.id = p_mission_id
    AND m.player_id = v_user_id
    AND m.status = 'accepted'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_NOT_FOUND_OR_NOT_OWNED' USING ERRCODE = 'P0002';
  END IF;

  v_cancellation_fee := ceil(v_mission.reward_credits::numeric * 0.20)::bigint;

  IF v_ship.credits < v_cancellation_fee THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS_FOR_CANCELLATION' USING ERRCODE = '23514';
  END IF;

  UPDATE public.ships AS s
  SET credits = s.credits - v_cancellation_fee
  WHERE s.id = v_ship.id
  RETURNING s.credits INTO v_new_credits;

  IF v_cancellation_fee > 0 THEN
    UPDATE public.bank_treasuries AS t
    SET treasury_credits = t.treasury_credits + v_cancellation_fee,
        updated_at = clock_timestamp()
    WHERE t.system_x = v_mission.system_x
      AND t.system_y = v_mission.system_y
      AND t.system_z = v_mission.system_z;

    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id,
      event_type, amount_credits, treasury_delta_credits, ship_delta_credits,
      metadata
    )
    VALUES (
      v_mission.system_x, v_mission.system_y, v_mission.system_z,
      v_user_id, v_ship.id, 'fine_income', v_cancellation_fee,
      v_cancellation_fee, -v_cancellation_fee,
      jsonb_build_object(
        'source', 'planetary_mission_cancellation',
        'mission_id', v_mission.id,
        'mission_reward_credits', v_mission.reward_credits
      )
    );
  END IF;

  DELETE FROM public.planetary_demand_missions AS m
  WHERE m.id = v_mission.id;

  RETURN jsonb_build_object(
    'mission_id', v_mission.id,
    'mission_name', v_mission.mission_name,
    'fee_credits', v_cancellation_fee,
    'credits', v_new_credits
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_interstellar_carrier_reservation(p_reservation_id uuid)
 RETURNS interstellar_carrier_reservations
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  player_id_value uuid := auth.uid();
  initial_reservation public.interstellar_carrier_reservations%ROWTYPE;
  reservation_row public.interstellar_carrier_reservations%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  carrier_row public.interstellar_carriers%ROWTYPE;
  treasury_row public.bank_treasuries%ROWTYPE;
  refund_percent_value smallint;
  refund_value bigint;
  cancellation_fee_value bigint;
  now_value timestamptz;
BEGIN
  IF player_id_value IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT r.*
  INTO initial_reservation
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = p_reservation_id
    AND r.player_id = player_id_value;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  SELECT t.*
  INTO treasury_row
  FROM public.bank_treasuries AS t
  WHERE t.system_x = initial_reservation.departure_x
    AND t.system_y = initial_reservation.departure_y
    AND t.system_z = initial_reservation.departure_z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  -- Keep the carrier state machine's carrier-before-ship lock order.
  SELECT c.*
  INTO carrier_row
  FROM public.interstellar_carriers AS c
  WHERE c.id = initial_reservation.carrier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  SELECT s.*
  INTO ship_row
  FROM public.ships AS s
  WHERE s.id = initial_reservation.ship_id
    AND s.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT r.*
  INTO reservation_row
  FROM public.interstellar_carrier_reservations AS r
  WHERE r.id = p_reservation_id
    AND r.player_id = player_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  IF reservation_row.departure_x <> initial_reservation.departure_x
     OR reservation_row.departure_y <> initial_reservation.departure_y
     OR reservation_row.departure_z <> initial_reservation.departure_z THEN
    RAISE EXCEPTION 'CARRIER_RESERVATION_CHANGED_RETRY'
      USING ERRCODE = '40001';
  END IF;

  IF reservation_row.status IN ('cancelled', 'expired', 'disembarked', 'completed') THEN
    RETURN reservation_row;
  ELSIF reservation_row.status IN ('boarded', 'in_transit') THEN
    RAISE EXCEPTION 'CARRIER_TICKET_ALREADY_USED'
      USING ERRCODE = '55000';
  END IF;

  now_value := clock_timestamp();

  IF now_value >= reservation_row.reservation_expires_at
     OR carrier_row.phase <> 'loading'
     OR carrier_row.phase_started_at <> reservation_row.cycle_started_at
     OR carrier_row.current_port_side <> reservation_row.departure_port_side THEN
    UPDATE public.interstellar_carrier_reservations AS r
    SET status = 'expired',
        expired_at = reservation_row.reservation_expires_at
    WHERE r.id = reservation_row.id
    RETURNING r.* INTO reservation_row;

    RETURN reservation_row;
  END IF;

  SELECT p.cancellation_refund_percent
  INTO refund_percent_value
  FROM private.interstellar_carrier_reservation_policy AS p
  WHERE p.singleton = true;

  IF refund_percent_value IS NULL THEN
    RAISE EXCEPTION 'CANCELLATION_REFUND_POLICY_NOT_CONFIGURED'
      USING ERRCODE = '55000';
  END IF;

  refund_value := floor(
    reservation_row.ticket_fare_credits::numeric
    * refund_percent_value::numeric
    / 100
  )::bigint;
  cancellation_fee_value := reservation_row.ticket_fare_credits - refund_value;

  IF refund_value > 0
     AND ship_row.credits > 9223372036854775807::bigint - refund_value THEN
    RAISE EXCEPTION 'CREDIT_BALANCE_OVERFLOW' USING ERRCODE = '22003';
  END IF;

  UPDATE public.ships AS s
  SET credits = s.credits + refund_value
  WHERE s.id = ship_row.id;

  UPDATE public.interstellar_carrier_reservations AS r
  SET status = 'cancelled',
      cancelled_at = now_value,
      refunded_credits = refund_value
  WHERE r.id = reservation_row.id
  RETURNING r.* INTO reservation_row;

  IF cancellation_fee_value > 0 THEN
    UPDATE public.bank_treasuries AS t
    SET treasury_credits = t.treasury_credits + cancellation_fee_value,
        updated_at = now_value
    WHERE t.system_x = reservation_row.departure_x
      AND t.system_y = reservation_row.departure_y
      AND t.system_z = reservation_row.departure_z;

    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id,
      event_type, amount_credits, treasury_delta_credits, ship_delta_credits,
      metadata
    )
    VALUES (
      reservation_row.departure_x, reservation_row.departure_y, reservation_row.departure_z,
      player_id_value, ship_row.id, 'fine_income', cancellation_fee_value,
      cancellation_fee_value, 0,
      jsonb_build_object(
        'source', 'interstellar_carrier_cancellation',
        'reservation_id', reservation_row.id,
        'ticket_fare_credits', reservation_row.ticket_fare_credits,
        'refunded_credits', refund_value
      )
    );
  END IF;

  RETURN reservation_row;
END;
$function$;
