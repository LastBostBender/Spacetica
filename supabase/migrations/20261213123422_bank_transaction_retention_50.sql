-- Retain no more than the 50 newest detailed bank transactions per player.
-- Older activity is compacted into daily totals; lifetime loan interest is stored on the loan.

CREATE TABLE private.bank_transaction_daily_totals (
  player_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  activity_day date NOT NULL,
  income_credits numeric NOT NULL DEFAULT 0,
  expense_credits numeric NOT NULL DEFAULT 0,
  cash_delta_credits numeric NOT NULL DEFAULT 0,
  CONSTRAINT bank_transaction_daily_totals_pkey PRIMARY KEY (player_id, activity_day)
);

ALTER TABLE private.bank_transaction_daily_totals ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.bank_transaction_daily_totals FROM PUBLIC, anon, authenticated;
COMMENT ON TABLE private.bank_transaction_daily_totals IS
  'Compact daily aggregates for bank activity older than the 50 retained transaction records per player.';

ALTER TABLE public.bank_loans
  ADD COLUMN interest_charged_credits numeric NOT NULL DEFAULT 0;

ALTER TABLE public.bank_loans
  ADD CONSTRAINT bank_loans_interest_charged_nonnegative
  CHECK (interest_charged_credits >= 0);

COMMENT ON COLUMN public.bank_loans.interest_charged_credits IS
  'Lifetime loan interest charged or accrued. Kept separately from the capped bank transaction history.';

UPDATE public.bank_loans AS l
SET interest_charged_credits = COALESCE((
  SELECT sum(t.amount_credits)
  FROM public.bank_transactions AS t
  WHERE t.loan_id = l.id
    AND t.event_type IN ('loan_interest_paid', 'loan_interest_accrued')
), 0);

WITH ranked AS (
  SELECT
    b.player_id,
    b.created_at,
    b.event_type,
    b.amount_credits,
    b.ship_delta_credits,
    row_number() OVER (
      PARTITION BY b.player_id
      ORDER BY b.created_at DESC, b.id DESC
    ) AS position
  FROM public.bank_transactions AS b
)
INSERT INTO private.bank_transaction_daily_totals (
  player_id, activity_day, income_credits, expense_credits, cash_delta_credits
)
SELECT
  r.player_id,
  r.created_at::date,
  COALESCE(sum(CASE
    WHEN r.event_type IN ('mission_reward', 'deposit_interest_accrued', 'carrier_ticket_refund')
      THEN r.amount_credits ELSE 0 END), 0),
  COALESCE(sum(CASE
    WHEN r.event_type IN ('loan_interest_paid', 'loan_interest_accrued', 'fine_income', 'carrier_ticket_purchase')
      THEN r.amount_credits ELSE 0 END), 0),
  COALESCE(sum(r.ship_delta_credits), 0)
FROM ranked AS r
WHERE r.position > 50
  AND r.player_id IS NOT NULL
  AND r.created_at >= (current_date - 89)::timestamptz
GROUP BY r.player_id, r.created_at::date
ON CONFLICT (player_id, activity_day) DO UPDATE
SET income_credits = private.bank_transaction_daily_totals.income_credits + EXCLUDED.income_credits,
    expense_credits = private.bank_transaction_daily_totals.expense_credits + EXCLUDED.expense_credits,
    cash_delta_credits = private.bank_transaction_daily_totals.cash_delta_credits + EXCLUDED.cash_delta_credits;

WITH ranked AS (
  SELECT
    b.id,
    row_number() OVER (
      PARTITION BY b.player_id
      ORDER BY b.created_at DESC, b.id DESC
    ) AS position
  FROM public.bank_transactions AS b
)
DELETE FROM public.bank_transactions AS b
USING ranked AS r
WHERE b.id = r.id
  AND r.position > 50;

CREATE OR REPLACE FUNCTION private.accumulate_bank_loan_interest()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF NEW.loan_id IS NOT NULL
     AND NEW.event_type IN ('loan_interest_paid', 'loan_interest_accrued') THEN
    UPDATE public.bank_loans AS l
    SET interest_charged_credits = l.interest_charged_credits + NEW.amount_credits
    WHERE l.id = NEW.loan_id;
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.accumulate_bank_loan_interest() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER bank_transactions_01_accumulate_loan_interest
AFTER INSERT ON public.bank_transactions
FOR EACH ROW
EXECUTE FUNCTION private.accumulate_bank_loan_interest();

CREATE OR REPLACE FUNCTION private.enforce_bank_transaction_retention()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(COALESCE(NEW.player_id::text, '__system__'), 0)
  );

  DELETE FROM private.bank_transaction_daily_totals
  WHERE activity_day < current_date - 89;

  INSERT INTO private.bank_transaction_daily_totals (
    player_id, activity_day, income_credits, expense_credits, cash_delta_credits
  )
  SELECT
    b.player_id,
    b.created_at::date,
    COALESCE(sum(CASE
      WHEN b.event_type IN ('mission_reward', 'deposit_interest_accrued', 'carrier_ticket_refund')
        THEN b.amount_credits ELSE 0 END), 0),
    COALESCE(sum(CASE
      WHEN b.event_type IN ('loan_interest_paid', 'loan_interest_accrued', 'fine_income', 'carrier_ticket_purchase')
        THEN b.amount_credits ELSE 0 END), 0),
    COALESCE(sum(b.ship_delta_credits), 0)
  FROM (
    SELECT tx.player_id, tx.created_at, tx.event_type, tx.amount_credits, tx.ship_delta_credits
    FROM public.bank_transactions AS tx
    WHERE tx.player_id IS NOT DISTINCT FROM NEW.player_id
    ORDER BY tx.created_at DESC, tx.id DESC
    OFFSET 50
  ) AS b
  WHERE b.player_id IS NOT NULL
    AND b.created_at >= (current_date - 89)::timestamptz
  GROUP BY b.player_id, b.created_at::date
  ON CONFLICT (player_id, activity_day) DO UPDATE
  SET income_credits = private.bank_transaction_daily_totals.income_credits + EXCLUDED.income_credits,
      expense_credits = private.bank_transaction_daily_totals.expense_credits + EXCLUDED.expense_credits,
      cash_delta_credits = private.bank_transaction_daily_totals.cash_delta_credits + EXCLUDED.cash_delta_credits;

  DELETE FROM public.bank_transactions AS tx
  WHERE tx.id IN (
    SELECT old.id
    FROM public.bank_transactions AS old
    WHERE old.player_id IS NOT DISTINCT FROM NEW.player_id
    ORDER BY old.created_at DESC, old.id DESC
    OFFSET 50
  );

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.enforce_bank_transaction_retention() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER bank_transactions_02_enforce_retention
AFTER INSERT ON public.bank_transactions
FOR EACH ROW
EXECUTE FUNCTION private.enforce_bank_transaction_retention();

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
    'deposit_interest_rate_percent',bt.deposit_interest_rate_percent,
    'deposit_rate_direction',bt.deposit_rate_direction,
    'next_interest_at',d.next_interest_at,'created_at',d.created_at
  ) ORDER BY d.created_at),'[]'::jsonb)
  INTO deposits_json
  FROM public.bank_deposits d JOIN public.systems sys
    ON sys.x=d.system_x AND sys.y=d.system_y AND sys.z=d.system_z
  JOIN public.bank_treasuries bt
    ON bt.system_x=d.system_x AND bt.system_y=d.system_y AND bt.system_z=d.system_z
  WHERE d.player_id=uid AND d.principal_credits+d.interest_earned_credits>0;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id',l.id,'system_x',l.system_x,'system_y',l.system_y,'system_z',l.system_z,
    'system_name',sys.name,'original_principal_credits',l.original_principal_credits,
    'principal_outstanding_credits',l.principal_outstanding_credits,
    'interest_outstanding_credits',l.interest_outstanding_credits,
    'total_outstanding_credits',l.principal_outstanding_credits+l.interest_outstanding_credits,
    'interest_charged_credits',COALESCE(l.interest_charged_credits,0),
    'next_interest_at',l.next_interest_at,
    'grace_period_ends_at',l.grace_period_ends_at,
    'created_at',l.created_at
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
      'deposit_rate_direction',treasury_row.deposit_rate_direction,
      'loan_rate_direction',treasury_row.loan_rate_direction,
      'weekly_comparison_ready',treasury_row.weekly_comparison_ready,
      'last_weekly_ratio',treasury_row.last_weekly_ratio,
      'last_weekly_direction',treasury_row.last_weekly_direction,
      'loan_grace_period_hours',cfg.loan_grace_period_hours,
      'max_loan_credits',max_loan,
      'current_debt_credits',debt_here,
      'available_loan_credits',greatest(0,max_loan-debt_here)
    ),
    'total_deposits_credits',deposits_total,
    'total_debt_credits',debt_total,
    'deposits',deposits_json,
    'loans',loans_json
  );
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
    SELECT r.activity_day::timestamptz AS occurred_at,
      r.income_credits,r.expense_credits,r.cash_delta_credits
    FROM private.bank_transaction_daily_totals AS r
    WHERE r.player_id=uid AND r.activity_day>=start_day
    UNION ALL
    SELECT b.created_at AS occurred_at,
      CASE WHEN b.event_type IN ('mission_reward','deposit_interest_accrued','carrier_ticket_refund') THEN b.amount_credits ELSE 0 END AS income_credits,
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
    SELECT r.activity_day::timestamptz AS occurred_at,
      r.income_credits,r.expense_credits,r.cash_delta_credits
    FROM private.bank_transaction_daily_totals AS r
    WHERE r.player_id=uid AND r.activity_day>=start_day
    UNION ALL
    SELECT b.created_at AS occurred_at,
      CASE WHEN b.event_type IN ('mission_reward','deposit_interest_accrued','carrier_ticket_refund') THEN b.amount_credits ELSE 0 END AS income_credits,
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

  WITH recent_events AS (
    SELECT b.id AS transaction_id,
      b.created_at AS occurred_at,b.event_type,b.amount_credits,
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
    FROM public.bank_transactions AS b
    WHERE b.player_id=uid
      AND b.event_type NOT IN ('market_spread_income','market_purchase_from_player')
    ORDER BY b.created_at DESC,b.id DESC
    LIMIT 50
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'occurred_at',occurred_at,'event_type',event_type,'description',description,
    'flow_type',flow_type,'amount_credits',amount_credits,'cash_delta_credits',cash_delta_credits
  ) ORDER BY occurred_at DESC,transaction_id DESC),'[]'::jsonb)
  INTO transactions_json
  FROM recent_events;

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
