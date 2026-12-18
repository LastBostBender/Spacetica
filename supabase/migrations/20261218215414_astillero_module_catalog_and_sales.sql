ALTER TABLE public.ship_module_catalog
  ADD COLUMN reference_price_credits bigint NOT NULL DEFAULT 1000
    CHECK (reference_price_credits > 0);

UPDATE public.ship_module_catalog
SET reference_price_credits = CASE module_code
  WHEN 'cabin_basic' THEN 8000
  WHEN 'engine_basic' THEN 12000
  WHEN 'room_basic' THEN 4000
  WHEN 'bathroom_basic' THEN 1500
  WHEN 'cleaning_basic' THEN 1500
  WHEN 'vending_basic' THEN 3500
  WHEN 'seats_basic' THEN 2000
  WHEN 'cargo_bay_basic' THEN 5000
  WHEN 'water_tank_basic' THEN 3500
  ELSE reference_price_credits
END;

CREATE OR REPLACE FUNCTION private.get_planet_workshop()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_planet public.planets%ROWTYPE;
  v_used_cargo numeric(12,2);
  v_occupied_volume numeric(12,2);
  v_market_treasury_credits bigint := 0;
  v_goods jsonb;
  v_sell_goods jsonb;
  v_modules jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.market_ship_is_docked(v_ship.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT p.*
  INTO v_planet
  FROM public.planets AS p
  WHERE p.system_x = v_ship.x
    AND p.system_y = v_ship.y
    AND p.system_z = v_ship.z
    AND p.planet_number = v_ship.planet_number;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_PLANET_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(MAX(t.treasury_credits), 0)::bigint
  INTO v_market_treasury_credits
  FROM public.bank_treasuries AS t
  WHERE t.system_x = v_ship.x
    AND t.system_y = v_ship.y
    AND t.system_z = v_ship.z;

  SELECT COALESCE(SUM(i.quantity * g.cargo_volume_m3), 0)
  INTO v_used_cargo
  FROM public.ship_inventory AS i
  JOIN public.goods AS g ON g.code = i.good_code
  WHERE i.ship_id = v_ship.id;

  SELECT COALESCE(SUM(c.physical_volume_m3), 0)
  INTO v_occupied_volume
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = v_ship.id;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'code', g.code,
        'name', g.name,
        'branch', g.branch,
        'functional_type', g.functional_type,
        'fuel_type', g.fuel_type,
        'fuel_units_per_item', g.fuel_units_per_item,
        'cargo_volume_m3', g.cargo_volume_m3,
        'reference_price_credits', g.reference_price_credits,
        'vocation_modifier', price_data.modifier,
        'buy_price_credits',
          round(g.reference_price_credits * price_data.modifier * 1.10)::bigint,
        'inventory_quantity', COALESCE(i.quantity, 0)
      )
      ORDER BY g.name
    ),
    '[]'::jsonb
  )
  INTO v_goods
  FROM public.goods AS g
  LEFT JOIN public.ship_inventory AS i
    ON i.ship_id = v_ship.id
   AND i.good_code = g.code
  CROSS JOIN LATERAL (
    SELECT CASE
      WHEN v_planet.vocation = g.branch THEN 0.70::numeric
      WHEN v_planet.secondary_vocations[1] = g.branch THEN 0.85::numeric
      WHEN v_planet.secondary_vocations[2] = g.branch THEN 0.90::numeric
      ELSE 1.00::numeric
    END AS modifier
  ) AS price_data
  WHERE g.sales_channel = 'workshop'
    AND (g.functional_type = 'fuel' OR g.branch = 'warfare');

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'code', g.code,
        'name', g.name,
        'branch', g.branch,
        'functional_type', g.functional_type,
        'cargo_volume_m3', g.cargo_volume_m3,
        'buy_price_credits',
          round(g.reference_price_credits * price_data.modifier * 1.10)::bigint,
        'sell_price_credits',
          round(g.reference_price_credits * price_data.modifier * 0.90)::bigint,
        'inventory_quantity', i.quantity
      )
      ORDER BY g.name
    ),
    '[]'::jsonb
  )
  INTO v_sell_goods
  FROM public.goods AS g
  JOIN public.ship_inventory AS i
    ON i.ship_id = v_ship.id
   AND i.good_code = g.code
  CROSS JOIN LATERAL (
    SELECT CASE
      WHEN v_planet.vocation = g.branch THEN 0.70::numeric
      WHEN v_planet.secondary_vocations[1] = g.branch THEN 0.85::numeric
      WHEN v_planet.secondary_vocations[2] = g.branch THEN 0.90::numeric
      ELSE 1.00::numeric
    END AS modifier
  ) AS price_data
  WHERE g.sales_channel = 'workshop'
    AND (g.functional_type = 'fuel' OR g.branch = 'warfare')
    AND i.quantity > 0;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'module_code', c.module_code,
        'family', c.family,
        'name', c.name,
        'description', c.description,
        'tier', c.tier,
        'physical_volume_m3', c.physical_volume_m3,
        'cargo_capacity_m3', c.cargo_capacity_m3,
        'fuel_capacity', c.fuel_capacity,
        'food_capacity', c.food_capacity,
        'water_capacity', c.water_capacity,
        'crew_capacity', c.crew_capacity,
        'accepted_fuel_types', c.accepted_fuel_types,
        'reference_price_credits', c.reference_price_credits,
        'buy_price_credits', round(c.reference_price_credits * 1.10)::bigint,
        'installed_quantity', COALESCE(installed.quantity, 0)
      )
      ORDER BY c.family, c.tier, c.name
    ),
    '[]'::jsonb
  )
  INTO v_modules
  FROM public.ship_module_catalog AS c
  LEFT JOIN LATERAL (
    SELECT count(*)::integer AS quantity
    FROM public.ship_modules AS m
    WHERE m.ship_id = v_ship.id
      AND m.module_code = c.module_code
  ) AS installed ON true;

  RETURN jsonb_build_object(
    'credits', v_ship.credits,
    'cargo_capacity_m3', v_ship.cargo_capacity_m3,
    'used_cargo_m3', v_used_cargo,
    'free_cargo_m3', v_ship.cargo_capacity_m3 - v_used_cargo,
    'market_treasury_credits', v_market_treasury_credits,
    'hull_volume_m3', v_ship.hull_volume_m3,
    'occupied_module_volume_m3', v_occupied_volume,
    'free_module_volume_m3', v_ship.hull_volume_m3 - v_occupied_volume,
    'planet', jsonb_build_object(
      'name', v_planet.name,
      'system_x', v_planet.system_x,
      'system_y', v_planet.system_y,
      'system_z', v_planet.system_z,
      'planet_number', v_planet.planet_number,
      'vocation', v_planet.vocation,
      'secondary_vocations', v_planet.secondary_vocations
    ),
    'goods', v_goods,
    'sell_goods', v_sell_goods,
    'modules', v_modules
  );
END;
$function$


CREATE OR REPLACE FUNCTION private.buy_ship_module(p_module_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_id_value uuid;
  initial_ship public.ships%ROWTYPE;
  s public.ships%ROWTYPE;
  c public.ship_module_catalog%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  occupied_volume numeric(12,2);
  total bigint;
  spread bigint;
  installed_id uuid;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_module_code IS NULL OR btrim(p_module_code) = '' THEN
    RAISE EXCEPTION 'INVALID_MODULE' USING ERRCODE = '22023';
  END IF;

  SELECT id
  INTO ship_id_value
  FROM public.ships
  WHERE player_id = uid;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO initial_ship
  FROM public.ships
  WHERE id = ship_id_value;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO t
  FROM public.bank_treasuries
  WHERE system_x = initial_ship.x
    AND system_y = initial_ship.y
    AND system_z = initial_ship.z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO s
  FROM public.ships
  WHERE id = ship_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF s.x <> initial_ship.x OR s.y <> initial_ship.y OR s.z <> initial_ship.z THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE = '40001';
  END IF;

  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT *
  INTO c
  FROM public.ship_module_catalog
  WHERE module_code = p_module_code
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MODULE_NOT_AVAILABLE_AT_ASTILLERO' USING ERRCODE = '22023';
  END IF;

  SELECT COALESCE(SUM(catalog.physical_volume_m3), 0)
  INTO occupied_volume
  FROM public.ship_modules AS installed
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = installed.module_code
  WHERE installed.ship_id = s.id;

  IF occupied_volume + c.physical_volume_m3 > s.hull_volume_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_HULL_VOLUME' USING ERRCODE = '23514';
  END IF;

  total := round(c.reference_price_credits * 1.10)::bigint;
  spread := greatest(0, total - c.reference_price_credits);

  IF s.credits < total THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '23514';
  END IF;

  UPDATE public.ships
  SET credits = credits - total
  WHERE id = s.id;

  INSERT INTO public.ship_modules (ship_id, module_code)
  VALUES (s.id, c.module_code)
  RETURNING id INTO installed_id;

  IF spread > 0 THEN
    UPDATE public.bank_treasuries
    SET treasury_credits = treasury_credits + spread,
        updated_at = clock_timestamp()
    WHERE system_x = s.x
      AND system_y = s.y
      AND system_z = s.z;
  END IF;

  INSERT INTO public.bank_transactions (
    system_x, system_y, system_z, player_id, ship_id, event_type,
    amount_credits, treasury_delta_credits, ship_delta_credits, metadata
  )
  VALUES (
    s.x, s.y, s.z, uid, s.id, 'ship_module_purchase',
    total, spread, -total,
    jsonb_build_object(
      'module_code', c.module_code,
      'module_name', c.name,
      'unit_price_credits', total,
      'channel', 'astillero'
    )
  );

  RETURN jsonb_build_object(
    'module_id', installed_id,
    'module_code', c.module_code,
    'module_name', c.name,
    'unit_price_credits', total,
    'total_credits', total,
    'credits', s.credits - total,
    'occupied_module_volume_m3', occupied_volume + c.physical_volume_m3,
    'hull_volume_m3', s.hull_volume_m3,
    'free_module_volume_m3', s.hull_volume_m3 - occupied_volume - c.physical_volume_m3
  );
END;
$function$


CREATE OR REPLACE FUNCTION public.buy_ship_module(p_module_code text)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$
  SELECT private.buy_ship_module(p_module_code);
$function$


REVOKE ALL ON FUNCTION private.buy_ship_module(text) FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.buy_ship_module(text) TO authenticated;
REVOKE ALL ON FUNCTION public.buy_ship_module(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.buy_ship_module(text) TO authenticated;

ALTER TABLE public.bank_transactions DROP CONSTRAINT bank_transactions_event_type_check;
ALTER TABLE public.bank_transactions
  ADD CONSTRAINT bank_transactions_event_type_check
  CHECK (event_type = ANY (ARRAY[
    'deposit'::text,'withdrawal'::text,'loan_disbursement'::text,'loan_repayment'::text,
    'deposit_interest_accrued'::text,'loan_interest_paid'::text,'loan_interest_accrued'::text,
    'market_spread_income'::text,'workshop_spread_income'::text,'market_purchase_from_player'::text,
    'fine_income'::text,'mission_reward'::text,'carrier_ticket_purchase'::text,
    'carrier_ticket_refund'::text,'admin_credit_grant'::text,'crew_hiring'::text,
    'crew_payroll'::text,'starting_allowance'::text,'ship_module_purchase'::text
  ]));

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
        'crew_hiring','crew_payroll','ship_module_purchase','ship_module_purchase'
      ) THEN b.amount_credits ELSE 0 END AS expense_credits,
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
        'crew_hiring','crew_payroll','ship_module_purchase','ship_module_purchase'
      ) THEN b.amount_credits ELSE 0 END AS expense_credits,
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
        WHEN b.event_type='ship_module_purchase' THEN 'Compra de módulo de nave'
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
          'crew_hiring','crew_payroll','ship_module_purchase','ship_module_purchase'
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

