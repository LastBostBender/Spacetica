LOCK TABLE public.bank_deposits IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.bank_transactions IN SHARE ROW EXCLUSIVE MODE;

DO $migration$
DECLARE
  duplicate_group record;
  canonical_id uuid;
BEGIN
  FOR duplicate_group IN
    SELECT
      player_id,
      system_x,
      system_y,
      system_z,
      sum(principal_credits)::bigint AS total_principal,
      sum(interest_earned_credits)::bigint AS total_interest
    FROM public.bank_deposits
    WHERE closed_at IS NULL
      AND (principal_credits > 0 OR interest_earned_credits > 0)
    GROUP BY player_id, system_x, system_y, system_z
    HAVING count(*) > 1
  LOOP
    SELECT d.id
    INTO canonical_id
    FROM public.bank_deposits AS d
    WHERE d.player_id = duplicate_group.player_id
      AND d.system_x = duplicate_group.system_x
      AND d.system_y = duplicate_group.system_y
      AND d.system_z = duplicate_group.system_z
      AND d.closed_at IS NULL
      AND (d.principal_credits > 0 OR d.interest_earned_credits > 0)
    ORDER BY d.created_at, d.id
    LIMIT 1
    FOR UPDATE;

    UPDATE public.bank_transactions AS bt
    SET deposit_id = canonical_id
    WHERE bt.deposit_id IN (
      SELECT d.id
      FROM public.bank_deposits AS d
      WHERE d.player_id = duplicate_group.player_id
        AND d.system_x = duplicate_group.system_x
        AND d.system_y = duplicate_group.system_y
        AND d.system_z = duplicate_group.system_z
        AND d.closed_at IS NULL
        AND (d.principal_credits > 0 OR d.interest_earned_credits > 0)
        AND d.id <> canonical_id
    );

    UPDATE public.bank_deposits
    SET principal_credits = duplicate_group.total_principal,
        interest_earned_credits = duplicate_group.total_interest
    WHERE id = canonical_id;

    UPDATE public.bank_deposits
    SET principal_credits = 0,
        interest_earned_credits = 0,
        closed_at = clock_timestamp()
    WHERE player_id = duplicate_group.player_id
      AND system_x = duplicate_group.system_x
      AND system_y = duplicate_group.system_y
      AND system_z = duplicate_group.system_z
      AND id <> canonical_id
      AND closed_at IS NULL
      AND (principal_credits > 0 OR interest_earned_credits > 0);
  END LOOP;
END;
$migration$;

CREATE UNIQUE INDEX IF NOT EXISTS bank_deposits_one_active_per_player_system_idx
ON public.bank_deposits (player_id, system_x, system_y, system_z)
WHERE closed_at IS NULL
  AND (principal_credits > 0 OR interest_earned_credits > 0);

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
  n timestamptz := clock_timestamp();
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
  IF p_amount IS NULL OR p_amount<=0 OR p_amount>1000000000000 THEN
    RAISE EXCEPTION 'INVALID_AMOUNT' USING ERRCODE='22023';
  END IF;

  SELECT id INTO ship_id_value FROM public.ships WHERE player_id=uid;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO ctx FROM private.bank_context_system(ship_id_value);

  SELECT * INTO treasury_row FROM public.bank_treasuries
    WHERE system_x=ctx.system_x AND system_y=ctx.system_y AND system_z=ctx.system_z
    FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT * INTO ship_row FROM public.ships WHERE id=ship_id_value FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO ctx_locked FROM private.bank_context_system(ship_row.id);
  IF ctx_locked.system_x<>ctx.system_x OR ctx_locked.system_y<>ctx.system_y OR ctx_locked.system_z<>ctx.system_z THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE='40001';
  END IF;
  IF ship_row.credits<p_amount THEN RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE='23514'; END IF;

  SELECT * INTO deposit_row
  FROM public.bank_deposits
  WHERE player_id=uid
    AND system_x=ctx.system_x AND system_y=ctx.system_y AND system_z=ctx.system_z
    AND closed_at IS NULL
    AND (principal_credits>0 OR interest_earned_credits>0)
  ORDER BY created_at,id
  LIMIT 1
  FOR UPDATE;

  UPDATE public.ships SET credits=credits-p_amount WHERE id=ship_row.id;
  UPDATE public.bank_treasuries
  SET treasury_credits=treasury_credits+p_amount,updated_at=n
  WHERE system_x=ctx.system_x AND system_y=ctx.system_y AND system_z=ctx.system_z;

  IF deposit_row.id IS NOT NULL THEN
    UPDATE public.bank_deposits
    SET principal_credits=principal_credits+p_amount
    WHERE id=deposit_row.id
    RETURNING * INTO deposit_row;
    deposit_id_value:=deposit_row.id;
  ELSE
    SELECT * INTO cfg FROM private.bank_configuration WHERE singleton=true;
    INSERT INTO public.bank_deposits(
      player_id,ship_id,system_x,system_y,system_z,
      principal_credits,interest_earned_credits,next_interest_at
    ) VALUES(
      uid,ship_row.id,ctx.system_x,ctx.system_y,ctx.system_z,p_amount,0,
      n+make_interval(hours=>cfg.interest_period_hours)
    ) RETURNING * INTO deposit_row;
    deposit_id_value:=deposit_row.id;
  END IF;

  INSERT INTO public.bank_transactions(
    system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
    treasury_delta_credits,ship_delta_credits,deposit_id
  ) VALUES(
    ctx.system_x,ctx.system_y,ctx.system_z,uid,ship_row.id,'deposit',
    p_amount,p_amount,-p_amount,deposit_id_value
  );

  RETURN jsonb_build_object(
    'deposit_id',deposit_id_value,
    'amount_credits',p_amount,
    'treasury_credits',treasury_row.treasury_credits+p_amount,
    'ship_credits',ship_row.credits-p_amount
  );
END;
$function$;
