-- Record interstellar ticket purchases and refunds in the player's financial history.
ALTER TABLE public.bank_transactions DROP CONSTRAINT bank_transactions_event_type_check;
ALTER TABLE public.bank_transactions
  ADD CONSTRAINT bank_transactions_event_type_check
  CHECK (event_type = ANY (ARRAY[
    'deposit','withdrawal','loan_disbursement','loan_repayment',
    'deposit_interest_accrued','loan_interest_paid','loan_interest_accrued',
    'market_spread_income','market_purchase_from_player','fine_income','mission_reward',
    'carrier_ticket_purchase','carrier_ticket_refund'
  ]::text[]));

CREATE OR REPLACE FUNCTION public.reserve_interstellar_carrier(p_carrier_id uuid)
 RETURNS interstellar_carrier_reservations
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  s public.ships%ROWTYPE;
  c public.interstellar_carriers%ROWTYPE;
  r public.interstellar_carrier_reservations%ROWTYPE;
  dx smallint; dy smallint; dz smallint; ax smallint; ay smallint; az smallint;
  fare bigint; reserved_seats integer; cutoff timestamptz; n timestamptz;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
  SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  UPDATE public.interstellar_carrier_reservations
  SET status='expired',expired_at=reservation_expires_at
  WHERE player_id=uid AND status='reserved' AND reservation_expires_at<=clock_timestamp();
  IF EXISTS(SELECT 1 FROM public.interstellar_carrier_reservations
    WHERE player_id=uid AND status IN ('reserved','boarded','in_transit')) THEN
    RAISE EXCEPTION 'ACTIVE_INTERSTELLAR_RESERVATION_EXISTS' USING ERRCODE='55000';
  END IF;
  IF EXISTS(SELECT 1 FROM public.interstellar_carrier_walkup_queue
    WHERE ship_id=s.id AND status='waiting') THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE='55000';
  END IF;
  IF private.has_active_bank_debt(uid,s.x,s.y,s.z) THEN
    RAISE EXCEPTION 'BANK_ACTIVE_DEBT_BLOCKS_INTERSTELLAR_TRAVEL' USING ERRCODE='55000';
  END IF;
  IF s.space_x IS NOT NULL OR s.space_y IS NOT NULL OR s.local_zone_trip_id IS NOT NULL
    OR EXISTS(SELECT 1 FROM public.ship_planetary_travels WHERE ship_id=s.id AND completed_at IS NULL)
    OR EXISTS(SELECT 1 FROM public.ship_interplanetary_travels WHERE ship_id=s.id AND completed_at IS NULL) THEN
    RAISE EXCEPTION 'SHIP_MUST_BE_DOCKED_AT_A_PLANET' USING ERRCODE='55000';
  END IF;
  SELECT * INTO c FROM public.interstellar_carriers WHERE id=p_carrier_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  n:=clock_timestamp();
  IF c.phase<>'loading' THEN RAISE EXCEPTION 'RESERVATIONS_ONLY_DURING_LOADING' USING ERRCODE='55000'; END IF;
  cutoff:=c.phase_started_at+interval '105 minutes';
  IF n>=cutoff THEN RAISE EXCEPTION 'RESERVATION_WINDOW_CLOSED' USING ERRCODE='55000'; END IF;
  IF c.current_port_side='a' THEN
    dx:=c.a_x;dy:=c.a_y;dz:=c.a_z;ax:=c.b_x;ay:=c.b_y;az:=c.b_z;fare:=c.fare_from_a_credits;
  ELSE
    dx:=c.b_x;dy:=c.b_y;dz:=c.b_z;ax:=c.a_x;ay:=c.a_y;az:=c.a_z;fare:=c.fare_from_b_credits;
  END IF;
  IF s.x<>dx OR s.y<>dy OR s.z<>dz THEN
    RAISE EXCEPTION 'SHIP_NOT_IN_CARRIER_DEPARTURE_SYSTEM' USING ERRCODE='55000';
  END IF;
  IF fare IS NULL THEN RAISE EXCEPTION 'INTERSTELLAR_CARRIER_FARE_NOT_CONFIGURED' USING ERRCODE='55000'; END IF;
  SELECT count(*)::integer INTO reserved_seats FROM public.interstellar_carrier_reservations
  WHERE carrier_id=c.id AND cycle_started_at=c.phase_started_at AND departure_port_side=c.current_port_side
    AND status='reserved' AND reservation_expires_at>n;
  IF c.passenger_count+reserved_seats>=c.seat_capacity THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NO_RESERVED_SEATS_AVAILABLE' USING ERRCODE='55000';
  END IF;
  IF s.credits<fare THEN RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE='22003'; END IF;
  UPDATE public.ships SET credits=credits-fare WHERE id=s.id;
  INSERT INTO public.interstellar_carrier_reservations(
    carrier_id,player_id,ship_id,departure_port_side,departure_x,departure_y,departure_z,
    arrival_x,arrival_y,arrival_z,cycle_started_at,reserved_at,reservation_expires_at,ticket_fare_credits,status
  ) VALUES(c.id,uid,s.id,c.current_port_side,dx,dy,dz,ax,ay,az,c.phase_started_at,n,cutoff,fare,'reserved')
  RETURNING * INTO r;
  IF fare > 0 THEN
    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id,
      event_type, amount_credits, treasury_delta_credits, ship_delta_credits, metadata
    ) VALUES (
      dx, dy, dz, uid, s.id, 'carrier_ticket_purchase', fare, 0, -fare,
      jsonb_build_object('reservation_id', r.id, 'carrier_id', c.id, 'boarding_source', 'reservation')
    );
  END IF;
  RETURN r;
END;
$function$;

CREATE OR REPLACE FUNCTION private.promote_interstellar_carrier_walkup_queue(p_carrier_id uuid, p_as_of timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  tick timestamptz:=COALESCE(p_as_of,clock_timestamp());
  c public.interstellar_carriers%ROWTYPE;
  q public.interstellar_carrier_walkup_queue%ROWTYPE;
  s public.ships%ROWTYPE;
  r public.interstellar_carrier_reservations%ROWTYPE;
  dx smallint;dy smallint;dz smallint;ax smallint;ay smallint;az smallint;
  jump_port smallint;fare bigint;
  boarded integer:=0;
BEGIN
  SELECT * INTO c FROM public.interstellar_carriers WHERE id=p_carrier_id FOR UPDATE;
  IF NOT FOUND OR c.phase<>'last_call' OR tick>=c.phase_started_at+interval '15 minutes' THEN RETURN 0; END IF;
  IF c.current_port_side='a' THEN
    dx:=c.a_x;dy:=c.a_y;dz:=c.a_z;ax:=c.b_x;ay:=c.b_y;az:=c.b_z;fare:=c.fare_from_a_credits;
  ELSE
    dx:=c.b_x;dy:=c.b_y;dz:=c.b_z;ax:=c.a_x;ay:=c.a_y;az:=c.a_z;fare:=c.fare_from_b_credits;
  END IF;
  IF fare IS NULL OR fare<=0 THEN RAISE EXCEPTION 'INTERSTELLAR_CARRIER_FARE_NOT_CONFIGURED' USING ERRCODE='55000'; END IF;

  LOOP
    EXIT WHEN c.phase<>'last_call';
    IF c.passenger_count>=c.seat_capacity THEN
      PERFORM private.depart_interstellar_carrier_if_full(c.id,tick);
      EXIT;
    END IF;
    SELECT * INTO q FROM public.interstellar_carrier_walkup_queue
    WHERE carrier_id=c.id AND cycle_started_at=c.phase_started_at-interval '105 minutes'
      AND departure_port_side=c.current_port_side AND status='waiting'
    ORDER BY queue_number LIMIT 1 FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN EXIT; END IF;

    SELECT * INTO s FROM public.ships WHERE id=q.ship_id AND player_id=q.player_id FOR UPDATE;
    IF NOT FOUND THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='PLAYER_SHIP_NOT_FOUND' WHERE id=q.id;
      CONTINUE;
    END IF;
    IF private.has_active_bank_debt(q.player_id,dx,dy,dz) THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='BANK_ACTIVE_DEBT_BLOCKS_INTERSTELLAR_TRAVEL' WHERE id=q.id;
      CONTINUE;
    END IF;
    IF s.x<>dx OR s.y<>dy OR s.z<>dz OR s.space_x IS NOT NULL OR s.space_y IS NOT NULL
      OR s.local_zone_trip_id IS NOT NULL
      OR EXISTS(SELECT 1 FROM public.ship_planetary_travels WHERE ship_id=s.id AND completed_at IS NULL)
      OR EXISTS(SELECT 1 FROM public.ship_interplanetary_travels WHERE ship_id=s.id AND completed_at IS NULL) THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='SHIP_NOT_AT_DEPARTURE_PORT' WHERE id=q.id;
      CONTINUE;
    END IF;
    SELECT jump_port_planet INTO jump_port FROM public.systems WHERE x=dx AND y=dy AND z=dz;
    IF NOT FOUND OR s.planet_number<>jump_port THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='SHIP_NOT_AT_DEPARTURE_PORT' WHERE id=q.id;
      CONTINUE;
    END IF;
    IF EXISTS(SELECT 1 FROM public.interstellar_carrier_reservations
      WHERE ship_id=s.id AND status IN ('reserved','boarded','in_transit')) THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='ACTIVE_INTERSTELLAR_RESERVATION_EXISTS' WHERE id=q.id;
      CONTINUE;
    END IF;
    UPDATE public.ships SET credits=credits-fare WHERE id=s.id AND credits>=fare RETURNING * INTO s;
    IF NOT FOUND THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='INSUFFICIENT_CREDITS' WHERE id=q.id;
      CONTINUE;
    END IF;
    INSERT INTO public.interstellar_carrier_reservations(
      carrier_id,player_id,ship_id,departure_port_side,departure_x,departure_y,departure_z,
      arrival_x,arrival_y,arrival_z,cycle_started_at,reserved_at,reservation_expires_at,
      ticket_fare_credits,status,boarded_at,boarding_source
    ) VALUES(c.id,q.player_id,q.ship_id,c.current_port_side,dx,dy,dz,ax,ay,az,
      q.cycle_started_at,q.queued_at,q.cycle_started_at+interval '105 minutes',fare,
      'boarded',tick,'walkup') RETURNING * INTO r;
    IF fare > 0 THEN
      INSERT INTO public.bank_transactions (
        system_x, system_y, system_z, player_id, ship_id,
        event_type, amount_credits, treasury_delta_credits, ship_delta_credits, metadata
      ) VALUES (
        dx, dy, dz, q.player_id, s.id, 'carrier_ticket_purchase', fare, 0, -fare,
        jsonb_build_object('reservation_id', r.id, 'carrier_id', c.id, 'boarding_source', 'walkup')
      );
    END IF;
    UPDATE public.interstellar_carriers SET passenger_count=passenger_count+1
    WHERE id=c.id AND phase='last_call' AND current_port_side=q.departure_port_side
      AND passenger_count<seat_capacity RETURNING * INTO c;
    IF NOT FOUND THEN RAISE EXCEPTION 'INTERSTELLAR_CARRIER_WALKUP_BOARDING_RACE' USING ERRCODE='40001'; END IF;
    UPDATE public.interstellar_carrier_walkup_queue SET status='boarded',reservation_id=r.id,
      boarded_at=tick,closed_at=tick WHERE id=q.id AND status='waiting';
    IF NOT FOUND THEN RAISE EXCEPTION 'INTERSTELLAR_WALKUP_QUEUE_PROMOTION_RACE' USING ERRCODE='40001'; END IF;
    boarded:=boarded+1;
    IF c.passenger_count>=c.seat_capacity THEN
      PERFORM private.depart_interstellar_carrier_if_full(c.id,tick);
      EXIT;
    END IF;
  END LOOP;
  RETURN boarded;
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

  IF refund_value > 0 THEN
    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id,
      event_type, amount_credits, treasury_delta_credits, ship_delta_credits, metadata
    ) VALUES (
      reservation_row.departure_x, reservation_row.departure_y, reservation_row.departure_z,
      player_id_value, ship_row.id, 'carrier_ticket_refund', refund_value, 0, refund_value,
      jsonb_build_object('reservation_id', reservation_row.id, 'ticket_fare_credits', reservation_row.ticket_fare_credits)
    );
  END IF;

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

CREATE OR REPLACE FUNCTION private.get_bank_financial_overview(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  ship_row public.ships%ROWTYPE;
  days_value integer:=greatest(7,least(90,coalesce(p_days,30)));
  start_at timestamptz;
  start_day date;
  income_total bigint;
  expense_total bigint;
  cash_delta_total bigint;
  deposits_total bigint;
  liabilities_total bigint;
  history_json jsonb;
  transactions_json jsonb;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;

  SELECT s.* INTO ship_row FROM public.ships AS s WHERE s.player_id=uid LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  start_day:=current_date-(days_value-1);
  start_at:=start_day::timestamptz;

  SELECT COALESCE(sum(d.principal_credits+d.interest_earned_credits),0)
  INTO deposits_total
  FROM public.bank_deposits AS d
  WHERE d.player_id=uid AND d.principal_credits+d.interest_earned_credits>0;

  SELECT COALESCE(sum(l.principal_outstanding_credits+l.interest_outstanding_credits),0)
  INTO liabilities_total
  FROM public.bank_loans AS l
  WHERE l.player_id=uid AND l.status='active';

  WITH activity AS (
    SELECT b.created_at AS occurred_at,
      CASE WHEN b.event_type IN ('mission_reward','deposit_interest_accrued') THEN b.amount_credits ELSE 0 END AS income_credits,
      CASE WHEN b.event_type IN ('loan_interest_paid','loan_interest_accrued','fine_income','carrier_ticket_purchase') THEN b.amount_credits ELSE 0 END AS expense_credits,
      b.ship_delta_credits AS cash_delta_credits
    FROM public.bank_transactions AS b
    WHERE b.player_id=uid AND b.created_at>=start_at
      AND b.event_type NOT IN ('market_spread_income','market_purchase_from_player')
    UNION ALL
    SELECT m.created_at,
      CASE WHEN m.side='sell' THEN m.total_credits ELSE 0 END,
      CASE WHEN m.side='buy' THEN m.total_credits ELSE 0 END,
      CASE WHEN m.side='sell' THEN m.total_credits ELSE -m.total_credits END
    FROM public.market_transactions AS m
    WHERE m.ship_id=ship_row.id AND m.created_at>=start_at
  )
  SELECT COALESCE(sum(income_credits),0),COALESCE(sum(expense_credits),0),
    COALESCE(sum(cash_delta_credits),0)
  INTO income_total,expense_total,cash_delta_total
  FROM activity;

  WITH activity AS (
    SELECT b.created_at AS occurred_at,
      CASE WHEN b.event_type IN ('mission_reward','deposit_interest_accrued') THEN b.amount_credits ELSE 0 END AS income_credits,
      CASE WHEN b.event_type IN ('loan_interest_paid','loan_interest_accrued','fine_income','carrier_ticket_purchase') THEN b.amount_credits ELSE 0 END AS expense_credits,
      b.ship_delta_credits AS cash_delta_credits
    FROM public.bank_transactions AS b
    WHERE b.player_id=uid AND b.created_at>=start_at
      AND b.event_type NOT IN ('market_spread_income','market_purchase_from_player')
    UNION ALL
    SELECT m.created_at,
      CASE WHEN m.side='sell' THEN m.total_credits ELSE 0 END,
      CASE WHEN m.side='buy' THEN m.total_credits ELSE 0 END,
      CASE WHEN m.side='sell' THEN m.total_credits ELSE -m.total_credits END
    FROM public.market_transactions AS m
    WHERE m.ship_id=ship_row.id AND m.created_at>=start_at
  ),
  daily AS (
    SELECT occurred_at::date AS day,
      sum(income_credits)::bigint AS income_credits,
      sum(expense_credits)::bigint AS expense_credits,
      sum(cash_delta_credits)::bigint AS cash_delta_credits
    FROM activity GROUP BY occurred_at::date
  ),
  calendar AS (
    SELECT generated_day::date AS day
    FROM generate_series(start_day::timestamp,current_date::timestamp,interval '1 day') AS generated_day
  ),
  combined AS (
    SELECT c.day,COALESCE(d.income_credits,0)::bigint AS income_credits,
      COALESCE(d.expense_credits,0)::bigint AS expense_credits,
      COALESCE(d.cash_delta_credits,0)::bigint AS cash_delta_credits
    FROM calendar c LEFT JOIN daily d USING(day)
  ),
  plotted AS (
    SELECT day,income_credits,expense_credits,
      (ship_row.credits-cash_delta_total
       +sum(cash_delta_credits) OVER(ORDER BY day ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
      )::bigint AS liquidity_credits
    FROM combined
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'day',day,'income_credits',income_credits,
    'expense_credits',expense_credits,'liquidity_credits',liquidity_credits
  ) ORDER BY day),'[]'::jsonb)
  INTO history_json FROM plotted;

  WITH bank_events AS (
    SELECT b.created_at AS occurred_at,b.event_type,b.amount_credits,
      b.ship_delta_credits AS cash_delta_credits,
      CASE
        WHEN b.event_type='mission_reward' THEN 'Recompensa de misión'
        WHEN b.event_type='deposit_interest_accrued' THEN 'Interés de depósito'
        WHEN b.event_type='loan_interest_paid' THEN 'Interés de préstamo pagado'
        WHEN b.event_type='loan_interest_accrued' THEN 'Interés añadido a deuda'
        WHEN b.event_type='fine_income' THEN 'Multa'
        WHEN b.event_type='carrier_ticket_purchase' THEN 'Billete de porta-naves'
        WHEN b.event_type='carrier_ticket_refund' THEN 'Devolución de billete'
        WHEN b.event_type='deposit' THEN 'Depósito'
        WHEN b.event_type='withdrawal' THEN 'Retirada de depósito'
        WHEN b.event_type='loan_disbursement' THEN 'Préstamo recibido'
        WHEN b.event_type='loan_repayment' THEN 'Amortización de préstamo'
        ELSE b.event_type END AS description,
      CASE
        WHEN b.event_type IN ('mission_reward','deposit_interest_accrued','carrier_ticket_refund') THEN 'income'
        WHEN b.event_type IN ('loan_interest_paid','loan_interest_accrued','fine_income','carrier_ticket_purchase') THEN 'expense'
        ELSE 'transfer' END AS flow_type
    FROM public.bank_transactions b
    WHERE b.player_id=uid AND b.created_at>=start_at
      AND b.event_type NOT IN ('market_spread_income','market_purchase_from_player')
  ),
  market_events AS (
    SELECT m.created_at AS occurred_at,'market_'||m.side AS event_type,
      m.total_credits AS amount_credits,
      CASE WHEN m.side='sell' THEN m.total_credits ELSE -m.total_credits END AS cash_delta_credits,
      CASE WHEN m.side='sell' THEN 'Venta · '||g.name ELSE 'Compra · '||g.name END AS description,
      CASE WHEN m.side='sell' THEN 'income' ELSE 'expense' END AS flow_type
    FROM public.market_transactions m
    JOIN public.goods g ON g.code=m.good_code
    WHERE m.ship_id=ship_row.id AND m.created_at>=start_at
  ),
  events AS (
    SELECT * FROM bank_events
    UNION ALL
    SELECT * FROM market_events
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'occurred_at',occurred_at,'event_type',event_type,'description',description,
    'flow_type',flow_type,'amount_credits',amount_credits,'cash_delta_credits',cash_delta_credits
  ) ORDER BY occurred_at DESC),'[]'::jsonb)
  INTO transactions_json
  FROM (SELECT * FROM events ORDER BY occurred_at DESC LIMIT 100) AS recent_events;

  RETURN jsonb_build_object(
    'period_days',days_value,'period_start',start_day,
    'ship_credits',ship_row.credits,'deposits_credits',deposits_total,
    'assets_credits',ship_row.credits+deposits_total,
    'liabilities_credits',liabilities_total,
    'equity_credits',ship_row.credits+deposits_total-liabilities_total,
    'ship_value_credits',NULL,
    'income_credits',income_total,'expenses_credits',expense_total,
    'history',history_json,'transactions',transactions_json
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.get_bank_financial_overview(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.get_bank_financial_overview(integer) TO authenticated;
NOTIFY pgrst, 'reload schema';
