-- Boarded-but-waiting is not transit; block borrowing until the carrier departs.

CREATE OR REPLACE FUNCTION private.bank_context_system(p_ship_id uuid)
 RETURNS TABLE(system_x smallint, system_y smallint, system_z smallint, is_transit_destination boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT COALESCE(r.arrival_x,s.x),COALESCE(r.arrival_y,s.y),COALESCE(r.arrival_z,s.z),
         r.ship_id IS NOT NULL
  FROM public.ships s
  LEFT JOIN LATERAL (
    SELECT x.arrival_x,x.arrival_y,x.arrival_z,x.ship_id
    FROM public.interstellar_carrier_reservations x
    WHERE x.ship_id=s.id AND x.status = 'in_transit'
    ORDER BY x.reserved_at DESC,x.id DESC LIMIT 1
  ) r ON true
  WHERE s.id=p_ship_id;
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
  debt bigint;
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
