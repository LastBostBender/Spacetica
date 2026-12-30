-- Remove the storage ceiling from loan balances and monetary ledger amounts.


ALTER TABLE public.bank_loans
 ALTER COLUMN original_principal_credits TYPE numeric USING original_principal_credits::numeric,
 ALTER COLUMN principal_outstanding_credits TYPE numeric USING principal_outstanding_credits::numeric,
 ALTER COLUMN interest_outstanding_credits TYPE numeric USING interest_outstanding_credits::numeric;
ALTER TABLE public.bank_transactions
 ALTER COLUMN amount_credits TYPE numeric USING amount_credits::numeric,
 ALTER COLUMN treasury_delta_credits TYPE numeric USING treasury_delta_credits::numeric,
 ALTER COLUMN ship_delta_credits TYPE numeric USING ship_delta_credits::numeric;

CREATE OR REPLACE FUNCTION private.get_bank_overview()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_row public.ships%ROWTYPE;
  ctx record;
  treasury_row public.bank_treasuries%ROWTYPE;
  cfg private.bank_configuration%ROWTYPE;
  max_loan bigint;
  debt_here numeric;
  deposits_total bigint;
  debt_total numeric;
  deposits_json jsonb;
  loans_json jsonb;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
  SELECT * INTO ship_row FROM public.ships WHERE player_id=uid LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO ctx FROM private.bank_context_system(ship_row.id);
  SELECT * INTO treasury_row FROM public.bank_treasuries t
    WHERE t.system_x=ctx.system_x AND t.system_y=ctx.system_y AND t.system_z=ctx.system_z;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO cfg FROM private.bank_configuration WHERE singleton=true;

  max_loan := round(cfg.base_max_loan_credits * (
    1 + (abs(ctx.system_x)::numeric+abs(ctx.system_y)::numeric+abs(ctx.system_z)::numeric)
      * cfg.loan_distance_factor
  ))::bigint;

  SELECT COALESCE(sum(l.principal_outstanding_credits+l.interest_outstanding_credits),0)
    INTO debt_here FROM public.bank_loans l
    WHERE l.player_id=uid AND l.system_x=ctx.system_x AND l.system_y=ctx.system_y
      AND l.system_z=ctx.system_z AND l.status='active';

  SELECT COALESCE(sum(d.principal_credits+d.interest_earned_credits),0)
    INTO deposits_total FROM public.bank_deposits d
    WHERE d.player_id=uid AND d.principal_credits+d.interest_earned_credits>0;

  SELECT COALESCE(sum(l.principal_outstanding_credits+l.interest_outstanding_credits),0)
    INTO debt_total FROM public.bank_loans l
    WHERE l.player_id=uid AND l.status='active';

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id',d.id,'system_x',d.system_x,'system_y',d.system_y,'system_z',d.system_z,
    'system_name',sys.name,'principal_credits',d.principal_credits,
    'interest_earned_credits',d.interest_earned_credits,
    'total_credits',d.principal_credits+d.interest_earned_credits,
    'next_interest_at',d.next_interest_at,'created_at',d.created_at
  ) ORDER BY d.created_at),'[]'::jsonb)
  INTO deposits_json
  FROM public.bank_deposits d JOIN public.systems sys
    ON sys.x=d.system_x AND sys.y=d.system_y AND sys.z=d.system_z
  WHERE d.player_id=uid AND d.principal_credits+d.interest_earned_credits>0;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id',l.id,'system_x',l.system_x,'system_y',l.system_y,'system_z',l.system_z,
    'system_name',sys.name,'original_principal_credits',l.original_principal_credits,
    'principal_outstanding_credits',l.principal_outstanding_credits,
    'interest_outstanding_credits',l.interest_outstanding_credits,
    'total_outstanding_credits',l.principal_outstanding_credits+l.interest_outstanding_credits,
    'next_interest_at',l.next_interest_at
  ) ORDER BY l.created_at),'[]'::jsonb)
  INTO loans_json
  FROM public.bank_loans l JOIN public.systems sys
    ON sys.x=l.system_x AND sys.y=l.system_y AND sys.z=l.system_z
  WHERE l.player_id=uid AND l.status='active';

  RETURN jsonb_build_object(
    'ship_credits',ship_row.credits,
    'current_bank',jsonb_build_object(
      'system_x',ctx.system_x,'system_y',ctx.system_y,'system_z',ctx.system_z,
      'system_name',(SELECT s.name FROM public.systems s
        WHERE s.x=ctx.system_x AND s.y=ctx.system_y AND s.z=ctx.system_z),
      'is_transit_destination',ctx.is_transit_destination,
      'treasury_credits',treasury_row.treasury_credits,
      'deposit_interest_rate_percent',treasury_row.deposit_interest_rate_percent,
      'loan_interest_rate_percent',treasury_row.loan_interest_rate_percent,
      'weekly_comparison_ready',treasury_row.weekly_comparison_ready,
      'last_weekly_ratio',treasury_row.last_weekly_ratio,
      'last_weekly_direction',treasury_row.last_weekly_direction,
      'max_loan_credits',max_loan,'current_debt_credits',debt_here,
      'available_loan_credits',greatest(0,max_loan-debt_here)
    ),
    'total_deposits_credits',deposits_total,'total_debt_credits',debt_total,
    'deposits',deposits_json,'loans',loans_json
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.process_bank_loan_interest(p_as_of timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  tick timestamptz := COALESCE(p_as_of,clock_timestamp());
  cfg private.bank_configuration%ROWTYPE;
  ref record;
  loan_row public.bank_loans%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  charge numeric;
  events integer := 0;
  period_at timestamptz;
BEGIN
  SELECT * INTO cfg FROM private.bank_configuration WHERE singleton=true;
  FOR ref IN
    SELECT l.id,l.ship_id,l.system_x,l.system_y,l.system_z
    FROM public.bank_loans l
    WHERE l.status='active' AND l.next_interest_at<=tick
    ORDER BY l.next_interest_at,l.id LIMIT 500
  LOOP
    SELECT * INTO t FROM public.bank_treasuries
      WHERE system_x=ref.system_x AND system_y=ref.system_y AND system_z=ref.system_z
      FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    SELECT * INTO ship_row FROM public.ships WHERE id=ref.ship_id FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    SELECT * INTO loan_row FROM public.bank_loans
      WHERE id=ref.id AND status='active' FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    WHILE loan_row.next_interest_at<=tick LOOP
      charge := greatest(1,round(
        (loan_row.principal_outstanding_credits+loan_row.interest_outstanding_credits)
        *t.loan_interest_rate_percent/100
      ));
      period_at := loan_row.next_interest_at;
      IF ship_row.credits::numeric>=charge THEN
        ship_row.credits := ship_row.credits-charge::bigint;
        t.treasury_credits := t.treasury_credits+charge::bigint;
        INSERT INTO public.bank_transactions(
          system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
          treasury_delta_credits,ship_delta_credits,loan_id,metadata
        ) VALUES(ref.system_x,ref.system_y,ref.system_z,loan_row.player_id,ship_row.id,
          'loan_interest_paid',charge,charge,-charge,loan_row.id,jsonb_build_object('period_at',period_at));
      ELSE
        loan_row.interest_outstanding_credits := loan_row.interest_outstanding_credits+charge;
        INSERT INTO public.bank_transactions(
          system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
          treasury_delta_credits,ship_delta_credits,loan_id,metadata
        ) VALUES(ref.system_x,ref.system_y,ref.system_z,loan_row.player_id,ship_row.id,
          'loan_interest_accrued',charge,0,0,loan_row.id,jsonb_build_object('period_at',period_at));
      END IF;
      loan_row.next_interest_at := loan_row.next_interest_at+make_interval(hours=>cfg.interest_period_hours);
      events := events+1;
    END LOOP;

    UPDATE public.ships SET credits=ship_row.credits WHERE id=ship_row.id;
    UPDATE public.bank_treasuries SET treasury_credits=t.treasury_credits,updated_at=tick
      WHERE system_x=t.system_x AND system_y=t.system_y AND system_z=t.system_z;
    UPDATE public.bank_loans SET interest_outstanding_credits=loan_row.interest_outstanding_credits,
      next_interest_at=loan_row.next_interest_at WHERE id=loan_row.id;
  END LOOP;
  RETURN events;
END;
$function$;

CREATE OR REPLACE FUNCTION private.repay_bank_loan(p_loan_id uuid, p_amount bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  loan_ref public.bank_loans%ROWTYPE;
  loan_row public.bank_loans%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  outstanding numeric;
  interest_paid bigint;
  principal_paid bigint;
  n timestamptz := clock_timestamp();
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
  IF p_loan_id IS NULL OR p_amount IS NULL OR p_amount<=0 OR p_amount>1000000000000 THEN
    RAISE EXCEPTION 'INVALID_AMOUNT' USING ERRCODE='22023';
  END IF;
  SELECT * INTO loan_ref FROM public.bank_loans
    WHERE id=p_loan_id AND player_id=uid AND status='active';
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_LOAN_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT * INTO t FROM public.bank_treasuries
    WHERE system_x=loan_ref.system_x AND system_y=loan_ref.system_y AND system_z=loan_ref.system_z
    FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO ship_row FROM public.ships WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO loan_row FROM public.bank_loans
    WHERE id=p_loan_id AND player_id=uid AND status='active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_LOAN_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  IF ship_row.credits<p_amount THEN RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE='23514'; END IF;

  outstanding := loan_row.principal_outstanding_credits+loan_row.interest_outstanding_credits;
  IF p_amount>outstanding THEN RAISE EXCEPTION 'REPAYMENT_EXCEEDS_DEBT' USING ERRCODE='23514'; END IF;
  interest_paid := least(p_amount,loan_row.interest_outstanding_credits);
  principal_paid := p_amount-interest_paid;

  UPDATE public.bank_loans SET
    interest_outstanding_credits=interest_outstanding_credits-interest_paid,
    principal_outstanding_credits=principal_outstanding_credits-principal_paid,
    status=CASE WHEN principal_outstanding_credits-principal_paid=0
      AND interest_outstanding_credits-interest_paid=0 THEN 'paid' ELSE 'active' END,
    paid_at=CASE WHEN principal_outstanding_credits-principal_paid=0
      AND interest_outstanding_credits-interest_paid=0 THEN n ELSE NULL END
  WHERE id=loan_row.id;
  UPDATE public.ships SET credits=credits-p_amount WHERE id=ship_row.id;
  UPDATE public.bank_treasuries SET treasury_credits=treasury_credits+p_amount,updated_at=n
    WHERE system_x=loan_row.system_x AND system_y=loan_row.system_y AND system_z=loan_row.system_z;
  INSERT INTO public.bank_transactions(
    system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
    treasury_delta_credits,ship_delta_credits,loan_id
  ) VALUES(loan_row.system_x,loan_row.system_y,loan_row.system_z,uid,ship_row.id,
    'loan_repayment',p_amount,p_amount,-p_amount,loan_row.id);

  RETURN jsonb_build_object('amount_credits',p_amount,'treasury_credits',t.treasury_credits+p_amount,
    'ship_credits',ship_row.credits-p_amount,'remaining_debt_credits',outstanding-p_amount);
END;
$function$;

CREATE OR REPLACE FUNCTION private.request_bank_loan(p_amount bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_id_value uuid;
  ship_row public.ships%ROWTYPE;
  ctx record;
  ctx_locked record;
  t public.bank_treasuries%ROWTYPE;
  cfg private.bank_configuration%ROWTYPE;
  debt numeric;
  limit_value bigint;
  loan_id_value uuid;
  n timestamptz := clock_timestamp();
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
  IF p_amount IS NULL OR p_amount<=0 OR p_amount>1000000000000 THEN
    RAISE EXCEPTION 'INVALID_AMOUNT' USING ERRCODE='22023';
  END IF;

  SELECT id INTO ship_id_value FROM public.ships WHERE player_id=uid;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO ctx FROM private.bank_context_system(ship_id_value);

  SELECT * INTO t FROM public.bank_treasuries
    WHERE system_x=ctx.system_x AND system_y=ctx.system_y AND system_z=ctx.system_z
    FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT * INTO ship_row FROM public.ships WHERE id=ship_id_value FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO ctx_locked FROM private.bank_context_system(ship_row.id);
  IF ctx_locked.system_x<>ctx.system_x OR ctx_locked.system_y<>ctx.system_y OR ctx_locked.system_z<>ctx.system_z THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE='40001';
  END IF;

  IF EXISTS(SELECT 1 FROM public.interstellar_carrier_reservations r
    WHERE r.ship_id=ship_row.id AND r.status IN ('reserved','boarded') AND r.reservation_expires_at>n)
    OR EXISTS(SELECT 1 FROM public.interstellar_carrier_walkup_queue q
      WHERE q.ship_id=ship_row.id AND q.status='waiting') THEN
    RAISE EXCEPTION 'ACTIVE_CARRIER_BOOKING_PREVENTS_LOAN' USING ERRCODE='55000';
  END IF;

  SELECT * INTO cfg FROM private.bank_configuration WHERE singleton=true;
  limit_value := round(cfg.base_max_loan_credits * (
    1+(abs(ctx.system_x)::numeric+abs(ctx.system_y)::numeric+abs(ctx.system_z)::numeric)
    *cfg.loan_distance_factor
  ))::bigint;
  SELECT COALESCE(sum(l.principal_outstanding_credits+l.interest_outstanding_credits),0)
    INTO debt FROM public.bank_loans l
    WHERE l.player_id=uid AND l.system_x=ctx.system_x AND l.system_y=ctx.system_y
      AND l.system_z=ctx.system_z AND l.status='active';
  IF debt+p_amount>limit_value THEN RAISE EXCEPTION 'BANK_LOAN_LIMIT_EXCEEDED' USING ERRCODE='23514'; END IF;
  IF t.treasury_credits<p_amount THEN RAISE EXCEPTION 'INSUFFICIENT_TREASURY_LIQUIDITY' USING ERRCODE='23514'; END IF;

  UPDATE public.bank_treasuries SET treasury_credits=treasury_credits-p_amount,updated_at=n
    WHERE system_x=ctx.system_x AND system_y=ctx.system_y AND system_z=ctx.system_z;
  UPDATE public.ships SET credits=credits+p_amount WHERE id=ship_row.id;
  INSERT INTO public.bank_loans(
    player_id,ship_id,system_x,system_y,system_z,original_principal_credits,
    principal_outstanding_credits,interest_outstanding_credits,next_interest_at,status
  ) VALUES(uid,ship_row.id,ctx.system_x,ctx.system_y,ctx.system_z,p_amount,p_amount,0,
    n+make_interval(hours=>cfg.interest_period_hours),'active') RETURNING id INTO loan_id_value;
  INSERT INTO public.bank_transactions(
    system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
    treasury_delta_credits,ship_delta_credits,loan_id
  ) VALUES(ctx.system_x,ctx.system_y,ctx.system_z,uid,ship_row.id,'loan_disbursement',p_amount,-p_amount,p_amount,loan_id_value);

  RETURN jsonb_build_object('loan_id',loan_id_value,'amount_credits',p_amount,
    'treasury_credits',t.treasury_credits-p_amount,'ship_credits',ship_row.credits+p_amount,
    'max_loan_credits',limit_value,'current_debt_credits',debt+p_amount);
END;
$function$;
