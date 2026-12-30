-- Financial overview and auditable mission reward activity.
ALTER TABLE public.bank_transactions
  DROP CONSTRAINT bank_transactions_event_type_check;
ALTER TABLE public.bank_transactions
  ADD CONSTRAINT bank_transactions_event_type_check
  CHECK (event_type = ANY (ARRAY[
    'deposit','withdrawal','loan_disbursement','loan_repayment',
    'deposit_interest_accrued','loan_interest_paid','loan_interest_accrued',
    'market_spread_income','market_purchase_from_player','fine_income','mission_reward'
  ]::text[]));

CREATE OR REPLACE FUNCTION private.deliver_planetary_demand_missions_after_ship_dock()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_inventory_quantity integer;
  v_delivery_quantity integer;
  v_delivered_total integer;
BEGIN
  IF NEW.player_id IS NULL THEN RETURN NEW; END IF;
  IF OLD.x IS NOT DISTINCT FROM NEW.x
    AND OLD.y IS NOT DISTINCT FROM NEW.y
    AND OLD.z IS NOT DISTINCT FROM NEW.z
    AND OLD.planet_number IS NOT DISTINCT FROM NEW.planet_number
  THEN RETURN NEW; END IF;

  FOR v_mission IN
    SELECT m.* FROM public.planetary_demand_missions AS m
    WHERE m.player_id=NEW.player_id AND m.status='accepted'
      AND m.system_x=NEW.x AND m.system_y=NEW.y AND m.system_z=NEW.z
      AND m.destination_planet=NEW.planet_number
    ORDER BY m.accepted_at,m.id FOR UPDATE
  LOOP
    SELECT i.quantity INTO v_inventory_quantity
    FROM public.ship_inventory AS i
    WHERE i.ship_id=NEW.id AND i.good_code=v_mission.good_code
    FOR UPDATE;
    IF NOT FOUND OR v_inventory_quantity<=0 THEN CONTINUE; END IF;

    v_delivery_quantity:=LEAST(v_inventory_quantity,v_mission.quantity-v_mission.delivered_quantity);
    IF v_delivery_quantity<=0 THEN CONTINUE; END IF;

    IF v_delivery_quantity=v_inventory_quantity THEN
      DELETE FROM public.ship_inventory AS i
      WHERE i.ship_id=NEW.id AND i.good_code=v_mission.good_code;
    ELSE
      UPDATE public.ship_inventory AS i
      SET quantity=i.quantity-v_delivery_quantity,updated_at=clock_timestamp()
      WHERE i.ship_id=NEW.id AND i.good_code=v_mission.good_code;
    END IF;

    v_delivered_total:=v_mission.delivered_quantity+v_delivery_quantity;
    IF v_delivered_total>=v_mission.quantity THEN
      UPDATE public.ships AS s SET credits=s.credits+v_mission.reward_credits WHERE s.id=NEW.id;

      INSERT INTO public.bank_transactions(
        system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
        treasury_delta_credits,ship_delta_credits,metadata
      ) VALUES(
        v_mission.system_x,v_mission.system_y,v_mission.system_z,
        NEW.player_id,NEW.id,'mission_reward',v_mission.reward_credits,0,v_mission.reward_credits,
        jsonb_build_object(
          'mission_id',v_mission.id,'mission_name',v_mission.mission_name,
          'good_code',v_mission.good_code,'delivered_quantity',v_mission.quantity
        )
      );

      DELETE FROM public.planetary_demand_missions AS m WHERE m.id=v_mission.id;
    ELSE
      UPDATE public.planetary_demand_missions AS m
      SET delivered_quantity=v_delivered_total WHERE m.id=v_mission.id;
    END IF;
  END LOOP;
  RETURN NEW;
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
      CASE WHEN b.event_type IN ('loan_interest_paid','loan_interest_accrued','fine_income') THEN b.amount_credits ELSE 0 END AS expense_credits,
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
      CASE WHEN b.event_type IN ('loan_interest_paid','loan_interest_accrued','fine_income') THEN b.amount_credits ELSE 0 END AS expense_credits,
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
        WHEN b.event_type='deposit' THEN 'Depósito'
        WHEN b.event_type='withdrawal' THEN 'Retirada de depósito'
        WHEN b.event_type='loan_disbursement' THEN 'Préstamo recibido'
        WHEN b.event_type='loan_repayment' THEN 'Amortización de préstamo'
        ELSE b.event_type END AS description,
      CASE
        WHEN b.event_type IN ('mission_reward','deposit_interest_accrued') THEN 'income'
        WHEN b.event_type IN ('loan_interest_paid','loan_interest_accrued','fine_income') THEN 'expense'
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

CREATE OR REPLACE FUNCTION public.get_bank_financial_overview(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$
  SELECT private.get_bank_financial_overview(p_days);
$function$;

REVOKE ALL ON FUNCTION private.get_bank_financial_overview(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.get_bank_financial_overview(integer) TO authenticated;
REVOKE ALL ON FUNCTION public.get_bank_financial_overview(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_bank_financial_overview(integer) TO authenticated;
NOTIFY pgrst, 'reload schema';
