-- Count carrier reservation refunds as income in the financial overview and daily activity chart.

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
