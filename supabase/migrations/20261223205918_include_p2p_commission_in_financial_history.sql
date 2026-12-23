-- Include P2P seller commissions in bank expense totals and transaction history.

CREATE OR REPLACE FUNCTION private.enforce_bank_transaction_retention()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(COALESCE(NEW.player_id::text,'__system__'),0)
  );

  DELETE FROM private.bank_transaction_daily_totals
  WHERE activity_day < current_date-89;

  INSERT INTO private.bank_transaction_daily_totals(
    player_id,activity_day,income_credits,expense_credits,cash_delta_credits
  )
  SELECT
    b.player_id,
    b.created_at::date,
    COALESCE(sum(CASE
      WHEN b.event_type IN (
        'mission_reward','deposit_interest_accrued','carrier_ticket_refund','starting_allowance'
      ) THEN b.amount_credits ELSE 0 END),0),
    COALESCE(sum(CASE
      WHEN b.event_type IN (
        'loan_interest_paid','loan_interest_accrued','fine_income','carrier_ticket_purchase',
        'crew_hiring','crew_payroll','p2p_market_commission'
      ) THEN CASE
        WHEN b.event_type='loan_interest_paid' AND b.metadata ? 'new_interest_credits'
          THEN COALESCE(NULLIF(b.metadata->>'new_interest_credits','')::numeric,b.amount_credits)
        ELSE b.amount_credits
      END ELSE 0 END),0),
    COALESCE(sum(CASE
      WHEN b.event_type NOT IN ('market_spread_income','market_purchase_from_player')
        THEN b.ship_delta_credits ELSE 0 END),0)
  FROM (
    SELECT tx.player_id,tx.created_at,tx.event_type,tx.amount_credits,tx.ship_delta_credits,tx.metadata
    FROM public.bank_transactions AS tx
    WHERE tx.player_id IS NOT DISTINCT FROM NEW.player_id
    ORDER BY tx.created_at DESC,tx.id DESC
    OFFSET 50
  ) AS b
  WHERE b.player_id IS NOT NULL
    AND b.created_at >= (current_date-89)::timestamptz
  GROUP BY b.player_id,b.created_at::date
  ON CONFLICT(player_id,activity_day) DO UPDATE
  SET income_credits=private.bank_transaction_daily_totals.income_credits+EXCLUDED.income_credits,
      expense_credits=private.bank_transaction_daily_totals.expense_credits+EXCLUDED.expense_credits,
      cash_delta_credits=private.bank_transaction_daily_totals.cash_delta_credits+EXCLUDED.cash_delta_credits;

  DELETE FROM public.bank_transactions AS tx
  WHERE tx.id IN (
    SELECT candidate_tx.id
    FROM public.bank_transactions AS candidate_tx
    WHERE candidate_tx.player_id IS NOT DISTINCT FROM NEW.player_id
    ORDER BY candidate_tx.created_at DESC,candidate_tx.id DESC
    OFFSET 50
  );

  RETURN NEW;
END;
$function$
;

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
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT s.* INTO ship_row FROM public.ships AS s WHERE s.player_id=uid LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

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
      CASE WHEN b.event_type IN (
        'mission_reward','deposit_interest_accrued','carrier_ticket_refund','starting_allowance'
      ) THEN b.amount_credits ELSE 0 END AS income_credits,
      CASE WHEN b.event_type IN (
        'loan_interest_paid','loan_interest_accrued','fine_income','carrier_ticket_purchase',
        'crew_hiring','crew_payroll','ship_module_purchase','p2p_market_commission'
      ) THEN CASE
        WHEN b.event_type='loan_interest_paid' AND b.metadata ? 'new_interest_credits'
          THEN COALESCE(NULLIF(b.metadata->>'new_interest_credits','')::numeric,b.amount_credits)
        ELSE b.amount_credits
      END ELSE 0 END AS expense_credits,
      b.ship_delta_credits AS cash_delta_credits
    FROM public.bank_transactions AS b
    WHERE b.player_id=uid AND b.created_at>=start_at
      AND b.event_type NOT IN ('market_spread_income','market_purchase_from_player','workshop_spread_income')
    UNION ALL
    SELECT m.created_at,
      CASE WHEN m.side='sell' THEN m.total_credits ELSE 0 END,
      CASE WHEN m.side='buy' THEN m.total_credits ELSE 0 END,
      CASE WHEN m.side='sell' THEN m.total_credits ELSE -m.total_credits END
    FROM public.market_transactions AS m
    WHERE m.ship_id=ship_row.id AND m.created_at>=start_at
    UNION ALL
    SELECT w.created_at,
      0::bigint,
      w.total_credits,
      -w.total_credits
    FROM public.workshop_transactions AS w
    WHERE w.ship_id=ship_row.id AND w.created_at>=start_at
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
      CASE WHEN b.event_type IN (
        'mission_reward','deposit_interest_accrued','carrier_ticket_refund','starting_allowance'
      ) THEN b.amount_credits ELSE 0 END AS income_credits,
      CASE WHEN b.event_type IN (
        'loan_interest_paid','loan_interest_accrued','fine_income','carrier_ticket_purchase',
        'crew_hiring','crew_payroll','ship_module_purchase','p2p_market_commission'
      ) THEN CASE
        WHEN b.event_type='loan_interest_paid' AND b.metadata ? 'new_interest_credits'
          THEN COALESCE(NULLIF(b.metadata->>'new_interest_credits','')::numeric,b.amount_credits)
        ELSE b.amount_credits
      END ELSE 0 END AS expense_credits,
      b.ship_delta_credits AS cash_delta_credits
    FROM public.bank_transactions AS b
    WHERE b.player_id=uid AND b.created_at>=start_at
      AND b.event_type NOT IN ('market_spread_income','market_purchase_from_player','workshop_spread_income')
    UNION ALL
    SELECT m.created_at,
      CASE WHEN m.side='sell' THEN m.total_credits ELSE 0 END,
      CASE WHEN m.side='buy' THEN m.total_credits ELSE 0 END,
      CASE WHEN m.side='sell' THEN m.total_credits ELSE -m.total_credits END
    FROM public.market_transactions AS m
    WHERE m.ship_id=ship_row.id AND m.created_at>=start_at
    UNION ALL
    SELECT w.created_at,
      0::bigint,
      w.total_credits,
      -w.total_credits
    FROM public.workshop_transactions AS w
    WHERE w.ship_id=ship_row.id AND w.created_at>=start_at
  ),
  daily AS (
    SELECT occurred_at::date AS day,
      sum(income_credits)::bigint AS income_credits,
      sum(expense_credits)::bigint AS expense_credits,
      sum(cash_delta_credits)::bigint AS cash_delta_credits
    FROM activity
    GROUP BY occurred_at::date
  ),
  calendar AS (
    SELECT generated_day::date AS day
    FROM generate_series(start_day::timestamp,current_date::timestamp,interval '1 day') AS generated_day
  ),
  combined AS (
    SELECT c.day,
      COALESCE(d.income_credits,0)::bigint AS income_credits,
      COALESCE(d.expense_credits,0)::bigint AS expense_credits,
      COALESCE(d.cash_delta_credits,0)::bigint AS cash_delta_credits
    FROM calendar c
    LEFT JOIN daily d USING(day)
  ),
  plotted AS (
    SELECT day,income_credits,expense_credits,
      (ship_row.credits-cash_delta_total
       +sum(cash_delta_credits) OVER (
         ORDER BY day ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
       )
      )::bigint AS liquidity_credits
    FROM combined
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'day',day,'income_credits',income_credits,
    'expense_credits',expense_credits,'liquidity_credits',liquidity_credits
  ) ORDER BY day),'[]'::jsonb)
  INTO history_json
  FROM plotted;

  WITH recent_events AS (
    SELECT b.id::text AS transaction_id,
      b.created_at AS occurred_at,
      b.event_type,
      b.amount_credits,
      b.ship_delta_credits AS cash_delta_credits,
      CASE
        WHEN b.event_type='mission_reward' THEN 'Recompensa de misión'
        WHEN b.event_type='deposit_interest_accrued' THEN 'Interés de depósito'
        WHEN b.event_type='loan_interest_paid' THEN 'Interés de préstamo pagado'
        WHEN b.event_type='loan_interest_accrued' THEN 'Interés añadido a deuda'
        WHEN b.event_type='fine_income' THEN 'Multa'
        WHEN b.event_type='carrier_ticket_purchase' THEN 'Billete de porta-naves'
        WHEN b.event_type='carrier_ticket_refund' THEN 'Devolución de billete'
        WHEN b.event_type='crew_hiring' THEN 'Contratación de tripulante'
        WHEN b.event_type='crew_payroll' THEN 'Nómina de tripulación'
        WHEN b.event_type='ship_module_purchase' THEN 'Compra de módulo de nave'
        WHEN b.event_type='p2p_market_commission' THEN 'Comisión de mercado P2P'
        WHEN b.event_type='starting_allowance' THEN 'Dotación inicial'
        WHEN b.event_type='deposit' THEN 'Depósito'
        WHEN b.event_type='withdrawal' THEN 'Retirada de depósito'
        WHEN b.event_type='loan_disbursement' THEN 'Préstamo recibido'
        WHEN b.event_type='loan_repayment' THEN 'Amortización de préstamo'
        ELSE b.event_type
      END AS description,
      CASE
        WHEN b.event_type IN (
          'mission_reward','deposit_interest_accrued','carrier_ticket_refund','starting_allowance'
        ) THEN 'income'
        WHEN b.event_type IN (
          'loan_interest_paid','loan_interest_accrued','fine_income','carrier_ticket_purchase',
          'crew_hiring','crew_payroll','ship_module_purchase','p2p_market_commission'
        ) THEN 'expense'
        ELSE 'transfer'
      END AS flow_type
    FROM public.bank_transactions AS b
    WHERE b.player_id=uid
      AND b.event_type NOT IN (
        'market_spread_income','market_purchase_from_player','workshop_spread_income'
      )

    UNION ALL

    SELECT m.id::text AS transaction_id,
      m.created_at AS occurred_at,
      CASE WHEN m.side='buy' THEN 'market_buy' ELSE 'market_sell' END AS event_type,
      m.total_credits AS amount_credits,
      CASE WHEN m.side='buy' THEN -m.total_credits ELSE m.total_credits END AS cash_delta_credits,
      CASE
        WHEN m.side='buy' THEN 'Compra en el mercado: '
        ELSE 'Venta en el mercado: '
      END || m.quantity::text || ' × ' || g.name AS description,
      CASE WHEN m.side='buy' THEN 'expense' ELSE 'income' END AS flow_type
    FROM public.market_transactions AS m
    JOIN public.goods AS g ON g.code=m.good_code
    WHERE m.ship_id=ship_row.id

    UNION ALL

    SELECT w.id::text AS transaction_id,
      w.created_at AS occurred_at,
      'workshop_buy' AS event_type,
      w.total_credits AS amount_credits,
      -w.total_credits AS cash_delta_credits,
      'Compra en el taller: ' || w.quantity::text || ' × ' || g.name AS description,
      'expense' AS flow_type
    FROM public.workshop_transactions AS w
    JOIN public.goods AS g ON g.code=w.good_code
    WHERE w.ship_id=ship_row.id
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'occurred_at',occurred_at,'event_type',event_type,'description',description,
    'flow_type',flow_type,'amount_credits',amount_credits,
    'cash_delta_credits',cash_delta_credits
  ) ORDER BY occurred_at DESC,transaction_id DESC),'[]'::jsonb)
  INTO transactions_json
  FROM (
    SELECT *
    FROM recent_events
    ORDER BY occurred_at DESC,transaction_id DESC
    LIMIT 50
  ) AS recent_history;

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
$function$
;
