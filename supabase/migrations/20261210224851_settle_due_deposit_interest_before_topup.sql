CREATE OR REPLACE FUNCTION private.deposit_bank_credits(p_amount bigint)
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
  treasury_row public.bank_treasuries%ROWTYPE;
  cfg private.bank_configuration%ROWTYPE;
  deposit_row public.bank_deposits%ROWTYPE;
  deposit_id_value uuid;
  amount bigint;
  added bigint := 0;
  next_at timestamptz;
  period_at timestamptz;
  n timestamptz := clock_timestamp();
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount > 1000000000000 THEN
    RAISE EXCEPTION 'INVALID_AMOUNT' USING ERRCODE='22023';
  END IF;

  SELECT id INTO ship_id_value
  FROM public.ships
  WHERE player_id = uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT * INTO ctx
  FROM private.bank_context_system(ship_id_value);

  SELECT * INTO treasury_row
  FROM public.bank_treasuries
  WHERE system_x = ctx.system_x
    AND system_y = ctx.system_y
    AND system_z = ctx.system_z
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT * INTO ship_row
  FROM public.ships
  WHERE id = ship_id_value
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT * INTO ctx_locked
  FROM private.bank_context_system(ship_row.id);
  IF ctx_locked.system_x <> ctx.system_x
     OR ctx_locked.system_y <> ctx.system_y
     OR ctx_locked.system_z <> ctx.system_z THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE='40001';
  END IF;

  IF ship_row.credits < p_amount THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE='23514';
  END IF;

  SELECT * INTO deposit_row
  FROM public.bank_deposits
  WHERE player_id = uid
    AND system_x = ctx.system_x
    AND system_y = ctx.system_y
    AND system_z = ctx.system_z
    AND closed_at IS NULL
    AND (principal_credits > 0 OR interest_earned_credits > 0)
  ORDER BY created_at, id
  LIMIT 1
  FOR UPDATE;

  UPDATE public.ships
  SET credits = credits - p_amount
  WHERE id = ship_row.id;

  UPDATE public.bank_treasuries
  SET treasury_credits = treasury_credits + p_amount,
      updated_at = n
  WHERE system_x = ctx.system_x
    AND system_y = ctx.system_y
    AND system_z = ctx.system_z;

  IF deposit_row.id IS NOT NULL THEN
    SELECT * INTO cfg
    FROM private.bank_configuration
    WHERE singleton = true;

    next_at := deposit_row.next_interest_at;
    WHILE next_at <= n LOOP
      amount := greatest(
        1,
        round(deposit_row.principal_credits * treasury_row.deposit_interest_rate_percent / 100)::bigint
      );
      period_at := next_at;
      added := added + amount;

      INSERT INTO public.bank_transactions (
        system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
        treasury_delta_credits,ship_delta_credits,deposit_id,metadata
      )
      VALUES (
        deposit_row.system_x,deposit_row.system_y,deposit_row.system_z,
        uid,deposit_row.ship_id,'deposit_interest_accrued',amount,0,0,
        deposit_row.id,jsonb_build_object('period_at',period_at)
      );

      next_at := next_at + make_interval(hours => cfg.interest_period_hours);
    END LOOP;

    UPDATE public.bank_deposits
    SET principal_credits = principal_credits + p_amount,
        interest_earned_credits = interest_earned_credits + added,
        next_interest_at = next_at
    WHERE id = deposit_row.id
    RETURNING * INTO deposit_row;

    deposit_id_value := deposit_row.id;
  ELSE
    SELECT * INTO cfg
    FROM private.bank_configuration
    WHERE singleton = true;

    INSERT INTO public.bank_deposits (
      player_id,ship_id,system_x,system_y,system_z,
      principal_credits,interest_earned_credits,next_interest_at
    )
    VALUES (
      uid,ship_row.id,ctx.system_x,ctx.system_y,ctx.system_z,
      p_amount,0,n+make_interval(hours => cfg.interest_period_hours)
    )
    RETURNING * INTO deposit_row;

    deposit_id_value := deposit_row.id;
  END IF;

  INSERT INTO public.bank_transactions (
    system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
    treasury_delta_credits,ship_delta_credits,deposit_id
  )
  VALUES (
    ctx.system_x,ctx.system_y,ctx.system_z,uid,ship_row.id,'deposit',
    p_amount,p_amount,-p_amount,deposit_id_value
  );

  RETURN jsonb_build_object(
    'deposit_id',deposit_id_value,
    'amount_credits',p_amount,
    'principal_credits',deposit_row.principal_credits,
    'interest_earned_credits',deposit_row.interest_earned_credits,
    'total_credits',deposit_row.principal_credits+deposit_row.interest_earned_credits,
    'next_interest_at',deposit_row.next_interest_at,
    'treasury_credits',treasury_row.treasury_credits+p_amount,
    'ship_credits',ship_row.credits-p_amount
  );
END;
$function$;
