-- Centralized system treasuries, player deposits/loans, scheduled interest, and cron.


CREATE TABLE private.bank_configuration (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 loan_base_interest_percent numeric(7,3) NOT NULL DEFAULT 20.000,
 deposit_initial_interest_percent numeric(7,3) NOT NULL DEFAULT 2.000,
 deposit_max_interest_percent numeric(7,3) NOT NULL DEFAULT 5.000,
 loan_min_interest_percent numeric(7,3) NOT NULL DEFAULT 5.000,
 loan_max_interest_percent numeric(7,3) NOT NULL DEFAULT 40.000,
 base_max_loan_credits bigint NOT NULL DEFAULT 500000,
 loan_distance_factor numeric(8,5) NOT NULL DEFAULT 0.20000,
 interest_period_hours integer NOT NULL DEFAULT 18,
 weekly_indicator_days integer NOT NULL DEFAULT 7,
 initial_treasury_credits bigint NOT NULL DEFAULT 5000000,
 CONSTRAINT bank_config_rates_check CHECK(loan_min_interest_percent>0
  AND loan_max_interest_percent>=loan_min_interest_percent
  AND loan_base_interest_percent BETWEEN loan_min_interest_percent AND loan_max_interest_percent
  AND deposit_initial_interest_percent>0
  AND deposit_max_interest_percent>=deposit_initial_interest_percent),
 CONSTRAINT bank_config_values_check CHECK(base_max_loan_credits>0 AND loan_distance_factor>=0
  AND interest_period_hours BETWEEN 1 AND 720 AND weekly_indicator_days BETWEEN 1 AND 90
  AND initial_treasury_credits>=0)
);
INSERT INTO private.bank_configuration(singleton) VALUES(true) ON CONFLICT(singleton) DO NOTHING;

CREATE TABLE public.bank_treasuries (
 system_x smallint NOT NULL,system_y smallint NOT NULL,system_z smallint NOT NULL,
 treasury_credits bigint NOT NULL CHECK(treasury_credits>=0),
 weekly_reference_credits bigint NOT NULL CHECK(weekly_reference_credits>=0),
 last_weekly_snapshot_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 next_weekly_snapshot_at timestamptz NOT NULL,
 weekly_comparison_ready boolean NOT NULL DEFAULT false,
 deposit_interest_rate_percent numeric(7,3) NOT NULL CHECK(deposit_interest_rate_percent>0),
 loan_interest_rate_percent numeric(7,3) NOT NULL CHECK(loan_interest_rate_percent>0),
 last_weekly_ratio numeric(24,12),
 last_weekly_direction text NOT NULL DEFAULT 'initial'
  CHECK(last_weekly_direction IN ('initial','growth','decline','stable')),
 updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(system_x,system_y,system_z),
 FOREIGN KEY(system_x,system_y,system_z) REFERENCES public.systems(x,y,z) ON DELETE RESTRICT
);
CREATE TABLE public.bank_deposits (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 player_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
 ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE RESTRICT,
 system_x smallint NOT NULL,system_y smallint NOT NULL,system_z smallint NOT NULL,
 principal_credits bigint NOT NULL CHECK(principal_credits>=0),
 interest_earned_credits bigint NOT NULL DEFAULT 0 CHECK(interest_earned_credits>=0),
 next_interest_at timestamptz NOT NULL,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),closed_at timestamptz,
 FOREIGN KEY(system_x,system_y,system_z)
  REFERENCES public.bank_treasuries(system_x,system_y,system_z) ON DELETE RESTRICT
);
CREATE INDEX bank_deposits_player_idx ON public.bank_deposits(player_id,created_at DESC);
CREATE INDEX bank_deposits_due_idx ON public.bank_deposits(next_interest_at)
 WHERE principal_credits>0 AND closed_at IS NULL;

CREATE TABLE public.bank_loans (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 player_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
 ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE RESTRICT,
 system_x smallint NOT NULL,system_y smallint NOT NULL,system_z smallint NOT NULL,
 original_principal_credits bigint NOT NULL CHECK(original_principal_credits>0),
 principal_outstanding_credits bigint NOT NULL CHECK(principal_outstanding_credits>=0),
 interest_outstanding_credits bigint NOT NULL DEFAULT 0 CHECK(interest_outstanding_credits>=0),
 next_interest_at timestamptz NOT NULL,status text NOT NULL DEFAULT 'active' CHECK(status IN ('active','paid')),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),paid_at timestamptz,
 FOREIGN KEY(system_x,system_y,system_z)
  REFERENCES public.bank_treasuries(system_x,system_y,system_z) ON DELETE RESTRICT,
 CHECK((status='active' AND principal_outstanding_credits+interest_outstanding_credits>0)
  OR (status='paid' AND principal_outstanding_credits=0 AND interest_outstanding_credits=0))
);
CREATE INDEX bank_loans_player_system_idx ON public.bank_loans(player_id,system_x,system_y,system_z)
 WHERE status='active';
CREATE INDEX bank_loans_due_idx ON public.bank_loans(next_interest_at) WHERE status='active';

CREATE TABLE public.bank_transactions (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 system_x smallint NOT NULL,system_y smallint NOT NULL,system_z smallint NOT NULL,
 player_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
 ship_id uuid REFERENCES public.ships(id) ON DELETE SET NULL,
 event_type text NOT NULL CHECK(event_type IN (
  'deposit','withdrawal','loan_disbursement','loan_repayment','deposit_interest_accrued',
  'loan_interest_paid','loan_interest_accrued','market_spread_income',
  'market_purchase_from_player','fine_income')),
 amount_credits bigint NOT NULL CHECK(amount_credits>0),
 treasury_delta_credits bigint NOT NULL DEFAULT 0,ship_delta_credits bigint NOT NULL DEFAULT 0,
 deposit_id uuid REFERENCES public.bank_deposits(id) ON DELETE SET NULL,
 loan_id uuid REFERENCES public.bank_loans(id) ON DELETE SET NULL,
 metadata jsonb NOT NULL DEFAULT '{}'::jsonb,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(system_x,system_y,system_z)
  REFERENCES public.bank_treasuries(system_x,system_y,system_z) ON DELETE RESTRICT
);
CREATE INDEX bank_transactions_system_idx ON public.bank_transactions(system_x,system_y,system_z,created_at DESC);
CREATE INDEX bank_transactions_player_idx ON public.bank_transactions(player_id,created_at DESC);
ALTER TABLE public.bank_treasuries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bank_deposits ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bank_loans ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bank_transactions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.bank_treasuries,public.bank_deposits,public.bank_loans,public.bank_transactions
 FROM PUBLIC,anon,authenticated;
REVOKE ALL ON TABLE private.bank_configuration FROM PUBLIC,anon,authenticated;


CREATE OR REPLACE FUNCTION private.seed_system_bank_treasury()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  c private.bank_configuration%ROWTYPE;
  n timestamptz := clock_timestamp();
BEGIN
  SELECT * INTO c FROM private.bank_configuration WHERE singleton=true;
  INSERT INTO public.bank_treasuries(
    system_x,system_y,system_z,treasury_credits,weekly_reference_credits,
    last_weekly_snapshot_at,next_weekly_snapshot_at,weekly_comparison_ready,
    deposit_interest_rate_percent,loan_interest_rate_percent
  ) VALUES (
    NEW.x,NEW.y,NEW.z,c.initial_treasury_credits,c.initial_treasury_credits,
    n,n+make_interval(days=>c.weekly_indicator_days),false,
    c.deposit_initial_interest_percent,c.loan_base_interest_percent
  ) ON CONFLICT(system_x,system_y,system_z) DO NOTHING;
  RETURN NEW;
END;
$function$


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
    WHERE x.ship_id=s.id AND x.status IN ('boarded','in_transit')
    ORDER BY x.reserved_at DESC,x.id DESC LIMIT 1
  ) r ON true
  WHERE s.id=p_ship_id;
$function$


CREATE OR REPLACE FUNCTION private.has_active_bank_debt(p_player_id uuid, p_system_x smallint, p_system_y smallint, p_system_z smallint)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM public.bank_loans l
    WHERE l.player_id=p_player_id
      AND l.system_x=p_system_x AND l.system_y=p_system_y AND l.system_z=p_system_z
      AND l.status='active'
      AND l.principal_outstanding_credits+l.interest_outstanding_credits>0
  );
$function$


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
  debt_here bigint;
  deposits_total bigint;
  debt_total bigint;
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
$function$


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

  SELECT * INTO cfg FROM private.bank_configuration WHERE singleton=true;
  UPDATE public.ships SET credits=credits-p_amount WHERE id=ship_row.id;
  UPDATE public.bank_treasuries SET treasury_credits=treasury_credits+p_amount,updated_at=n
    WHERE system_x=ctx.system_x AND system_y=ctx.system_y AND system_z=ctx.system_z;
  INSERT INTO public.bank_deposits(
    player_id,ship_id,system_x,system_y,system_z,principal_credits,interest_earned_credits,next_interest_at
  ) VALUES(uid,ship_row.id,ctx.system_x,ctx.system_y,ctx.system_z,p_amount,0,
    n+make_interval(hours=>cfg.interest_period_hours)) RETURNING id INTO deposit_id_value;
  INSERT INTO public.bank_transactions(
    system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
    treasury_delta_credits,ship_delta_credits,deposit_id
  ) VALUES(ctx.system_x,ctx.system_y,ctx.system_z,uid,ship_row.id,'deposit',p_amount,p_amount,-p_amount,deposit_id_value);

  RETURN jsonb_build_object('deposit_id',deposit_id_value,'amount_credits',p_amount,
    'treasury_credits',treasury_row.treasury_credits+p_amount,'ship_credits',ship_row.credits-p_amount);
END;
$function$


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
    WHERE r.ship_id=ship_row.id AND r.status='reserved' AND r.reservation_expires_at>n)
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
$function$


CREATE OR REPLACE FUNCTION private.withdraw_bank_deposit(p_deposit_id uuid, p_amount bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  deposit_ref public.bank_deposits%ROWTYPE;
  d public.bank_deposits%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  interest_used bigint;
  principal_used bigint;
  n timestamptz := clock_timestamp();
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
  IF p_deposit_id IS NULL OR p_amount IS NULL OR p_amount<=0 OR p_amount>1000000000000 THEN
    RAISE EXCEPTION 'INVALID_AMOUNT' USING ERRCODE='22023';
  END IF;
  SELECT * INTO deposit_ref FROM public.bank_deposits
    WHERE id=p_deposit_id AND player_id=uid;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_DEPOSIT_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  SELECT * INTO t FROM public.bank_treasuries
    WHERE system_x=deposit_ref.system_x AND system_y=deposit_ref.system_y AND system_z=deposit_ref.system_z
    FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO ship_row FROM public.ships WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO d FROM public.bank_deposits
    WHERE id=p_deposit_id AND player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_DEPOSIT_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  IF p_amount>d.principal_credits+d.interest_earned_credits THEN
    RAISE EXCEPTION 'WITHDRAWAL_EXCEEDS_DEPOSIT_BALANCE' USING ERRCODE='23514';
  END IF;
  IF t.treasury_credits<p_amount THEN
    RAISE EXCEPTION 'INSUFFICIENT_TREASURY_LIQUIDITY' USING ERRCODE='23514';
  END IF;

  interest_used := least(p_amount,d.interest_earned_credits);
  principal_used := p_amount-interest_used;
  UPDATE public.bank_deposits
  SET interest_earned_credits=interest_earned_credits-interest_used,
      principal_credits=principal_credits-principal_used,
      closed_at=CASE WHEN principal_credits-principal_used=0
        AND interest_earned_credits-interest_used=0 THEN n ELSE NULL END
  WHERE id=d.id;
  UPDATE public.bank_treasuries SET treasury_credits=treasury_credits-p_amount,updated_at=n
    WHERE system_x=d.system_x AND system_y=d.system_y AND system_z=d.system_z;
  UPDATE public.ships SET credits=credits+p_amount WHERE id=ship_row.id;
  INSERT INTO public.bank_transactions(
    system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
    treasury_delta_credits,ship_delta_credits,deposit_id
  ) VALUES(d.system_x,d.system_y,d.system_z,uid,ship_row.id,'withdrawal',p_amount,-p_amount,p_amount,d.id);

  RETURN jsonb_build_object('amount_credits',p_amount,'treasury_credits',t.treasury_credits-p_amount,
    'ship_credits',ship_row.credits+p_amount,
    'deposit_remaining_credits',d.principal_credits+d.interest_earned_credits-p_amount);
END;
$function$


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
  outstanding bigint;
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
$function$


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
  charge bigint;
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
      )::bigint);
      period_at := loan_row.next_interest_at;
      IF ship_row.credits>=charge THEN
        ship_row.credits := ship_row.credits-charge;
        t.treasury_credits := t.treasury_credits+charge;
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
$function$


CREATE OR REPLACE FUNCTION private.process_bank_weekly_snapshots(p_as_of timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  tick timestamptz := COALESCE(p_as_of,clock_timestamp());
  cfg private.bank_configuration%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  ratio numeric(24,12);
  deposit_rate numeric(7,3);
  loan_rate numeric(7,3);
  direction text;
  done integer := 0;
  current_value bigint;
  previous_value bigint;
BEGIN
  SELECT * INTO cfg FROM private.bank_configuration WHERE singleton=true;
  FOR t IN
    SELECT * FROM public.bank_treasuries
    WHERE next_weekly_snapshot_at<=tick
    ORDER BY next_weekly_snapshot_at,system_x,system_y,system_z
    FOR UPDATE SKIP LOCKED
  LOOP
    current_value:=t.treasury_credits;
    previous_value:=t.weekly_reference_credits;
    ratio:=NULL;

    IF current_value=previous_value THEN
      direction:='stable'; loan_rate:=cfg.loan_base_interest_percent;
    ELSIF current_value>previous_value THEN
      direction:='growth'; loan_rate:=cfg.loan_min_interest_percent;
    ELSE
      direction:='decline'; loan_rate:=cfg.loan_max_interest_percent;
    END IF;

    IF current_value=0 OR previous_value=0 THEN
      deposit_rate:=cfg.deposit_max_interest_percent;
      IF current_value>previous_value THEN loan_rate:=cfg.loan_min_interest_percent;
      ELSIF current_value<previous_value THEN loan_rate:=cfg.loan_max_interest_percent;
      END IF;
    ELSE
      ratio:=greatest(current_value,previous_value)::numeric/least(current_value,previous_value)::numeric;
      deposit_rate:=least(cfg.deposit_max_interest_percent,greatest(0.001,ratio));
      IF current_value>previous_value THEN
        loan_rate:=greatest(cfg.loan_min_interest_percent,
          least(cfg.loan_max_interest_percent,cfg.loan_base_interest_percent-ratio));
      ELSIF current_value<previous_value THEN
        loan_rate:=greatest(cfg.loan_min_interest_percent,
          least(cfg.loan_max_interest_percent,cfg.loan_base_interest_percent+ratio));
      END IF;
    END IF;

    UPDATE public.bank_treasuries SET
      weekly_reference_credits=current_value,last_weekly_snapshot_at=tick,
      next_weekly_snapshot_at=tick+make_interval(days=>cfg.weekly_indicator_days),
      weekly_comparison_ready=true,deposit_interest_rate_percent=greatest(0.001,deposit_rate),
      loan_interest_rate_percent=loan_rate,last_weekly_ratio=ratio,
      last_weekly_direction=direction,updated_at=tick
    WHERE system_x=t.system_x AND system_y=t.system_y AND system_z=t.system_z;
    done:=done+1;
  END LOOP;
  RETURN done;
END;
$function$


CREATE OR REPLACE FUNCTION private.process_bank_deposit_interest(p_as_of timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  tick timestamptz := COALESCE(p_as_of,clock_timestamp());
  cfg private.bank_configuration%ROWTYPE;
  d public.bank_deposits%ROWTYPE;
  rate numeric(7,3);
  amount bigint;
  added bigint;
  next_at timestamptz;
  period_at timestamptz;
  events integer:=0;
BEGIN
  SELECT * INTO cfg FROM private.bank_configuration WHERE singleton=true;
  FOR d IN
    SELECT * FROM public.bank_deposits
    WHERE principal_credits>0 AND closed_at IS NULL AND next_interest_at<=tick
    ORDER BY next_interest_at,id
    FOR UPDATE SKIP LOCKED
  LOOP
    SELECT deposit_interest_rate_percent INTO rate
    FROM public.bank_treasuries
    WHERE system_x=d.system_x AND system_y=d.system_y AND system_z=d.system_z;
    IF NOT FOUND THEN CONTINUE; END IF;

    added:=0;
    next_at:=d.next_interest_at;
    WHILE next_at<=tick LOOP
      amount:=greatest(1,round(d.principal_credits*rate/100)::bigint);
      period_at:=next_at;
      added:=added+amount;
      INSERT INTO public.bank_transactions(
        system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
        treasury_delta_credits,ship_delta_credits,deposit_id,metadata
      ) VALUES(d.system_x,d.system_y,d.system_z,d.player_id,d.ship_id,
        'deposit_interest_accrued',amount,0,0,d.id,jsonb_build_object('period_at',period_at));
      next_at:=next_at+make_interval(hours=>cfg.interest_period_hours);
      events:=events+1;
    END LOOP;

    UPDATE public.bank_deposits SET interest_earned_credits=interest_earned_credits+added,
      next_interest_at=next_at WHERE id=d.id;
  END LOOP;
  RETURN events;
END;
$function$


CREATE OR REPLACE FUNCTION private.process_system_bank_schedules()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  loans_count integer;
  weekly_count integer;
  deposits_count integer;
BEGIN
  loans_count:=private.process_bank_loan_interest(clock_timestamp());
  weekly_count:=private.process_bank_weekly_snapshots(clock_timestamp());
  deposits_count:=private.process_bank_deposit_interest(clock_timestamp());
  RETURN loans_count+weekly_count+deposits_count;
END;
$function$


CREATE OR REPLACE FUNCTION public.get_bank_overview()
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ SELECT private.get_bank_overview(); $function$


CREATE OR REPLACE FUNCTION public.deposit_bank_credits(p_amount bigint)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ SELECT private.deposit_bank_credits(p_amount); $function$


CREATE OR REPLACE FUNCTION public.request_bank_loan(p_amount bigint)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ SELECT private.request_bank_loan(p_amount); $function$


CREATE OR REPLACE FUNCTION public.withdraw_bank_deposit(p_deposit_id uuid, p_amount bigint)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ SELECT private.withdraw_bank_deposit(p_deposit_id,p_amount); $function$


CREATE OR REPLACE FUNCTION public.repay_bank_loan(p_loan_id uuid, p_amount bigint)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ SELECT private.repay_bank_loan(p_loan_id,p_amount); $function$



REVOKE ALL ON FUNCTION private.seed_system_bank_treasury() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.bank_context_system(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.has_active_bank_debt(uuid,smallint,smallint,smallint) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.get_bank_overview() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION private.get_bank_overview() TO authenticated;
REVOKE ALL ON FUNCTION private.deposit_bank_credits(bigint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION private.deposit_bank_credits(bigint) TO authenticated;
REVOKE ALL ON FUNCTION private.request_bank_loan(bigint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION private.request_bank_loan(bigint) TO authenticated;
REVOKE ALL ON FUNCTION private.withdraw_bank_deposit(uuid,bigint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION private.withdraw_bank_deposit(uuid,bigint) TO authenticated;
REVOKE ALL ON FUNCTION private.repay_bank_loan(uuid,bigint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION private.repay_bank_loan(uuid,bigint) TO authenticated;
REVOKE ALL ON FUNCTION private.process_bank_loan_interest(timestamptz) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.process_bank_weekly_snapshots(timestamptz) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.process_bank_deposit_interest(timestamptz) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.process_system_bank_schedules() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.get_bank_overview() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_bank_overview() TO authenticated;
REVOKE ALL ON FUNCTION public.deposit_bank_credits(bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.deposit_bank_credits(bigint) TO authenticated;
REVOKE ALL ON FUNCTION public.request_bank_loan(bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.request_bank_loan(bigint) TO authenticated;
REVOKE ALL ON FUNCTION public.withdraw_bank_deposit(uuid,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.withdraw_bank_deposit(uuid,bigint) TO authenticated;
REVOKE ALL ON FUNCTION public.repay_bank_loan(uuid,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.repay_bank_loan(uuid,bigint) TO authenticated;
CREATE TRIGGER systems_seed_bank_treasury AFTER INSERT ON public.systems
 FOR EACH ROW EXECUTE FUNCTION private.seed_system_bank_treasury();
INSERT INTO public.bank_treasuries(
 system_x,system_y,system_z,treasury_credits,weekly_reference_credits,last_weekly_snapshot_at,
 next_weekly_snapshot_at,weekly_comparison_ready,deposit_interest_rate_percent,loan_interest_rate_percent
)
SELECT s.x,s.y,s.z,c.initial_treasury_credits,c.initial_treasury_credits,clock_timestamp(),
 clock_timestamp()+make_interval(days=>c.weekly_indicator_days),false,c.deposit_initial_interest_percent,
 c.loan_base_interest_percent
FROM public.systems s CROSS JOIN private.bank_configuration c WHERE c.singleton=true
ON CONFLICT(system_x,system_y,system_z) DO NOTHING;
DO $schedule$
DECLARE j record;
BEGIN
 FOR j IN SELECT jobid FROM cron.job WHERE jobname='spacetica-process-system-bank-schedules'
 LOOP PERFORM cron.unschedule(j.jobid); END LOOP;
 PERFORM cron.schedule('spacetica-process-system-bank-schedules','*/5 * * * *',
  'SELECT private.process_system_bank_schedules();');
END;
$schedule$;

