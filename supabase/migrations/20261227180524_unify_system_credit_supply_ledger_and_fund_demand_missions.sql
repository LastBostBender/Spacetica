-- Migration 20261227180524: system-wide credit journal and treasury-funded demand missions.


-- Replace the NPC-only supply journal with a permanent system-wide credit journal.
ALTER TABLE private.npc_credit_supply_ledger RENAME TO system_credit_supply_ledger;
ALTER SEQUENCE private.npc_credit_supply_ledger_id_seq RENAME TO system_credit_supply_ledger_id_seq;

ALTER TABLE private.system_credit_supply_ledger
  ADD COLUMN crew_delta_credits bigint NOT NULL DEFAULT 0,
  ADD COLUMN escrow_delta_credits bigint NOT NULL DEFAULT 0,
  ADD COLUMN external_delta_credits bigint NOT NULL DEFAULT 0,
  ADD COLUMN loan_asset_delta_credits bigint NOT NULL DEFAULT 0,
  ADD COLUMN deposit_liability_delta_credits bigint NOT NULL DEFAULT 0,
  ADD COLUMN treasury_result_delta_credits bigint NOT NULL DEFAULT 0;

ALTER TABLE private.system_credit_supply_ledger
  DROP CONSTRAINT npc_credit_supply_ledger_channel_check,
  DROP CONSTRAINT npc_credit_supply_ledger_event_type_check,
  DROP CONSTRAINT npc_credit_supply_ledger_source_check,
  DROP CONSTRAINT npc_credit_supply_ledger_conservation;

ALTER TABLE private.system_credit_supply_ledger
  ADD CONSTRAINT system_credit_supply_ledger_channel_check
    CHECK (channel = ANY (ARRAY['system','market','workshop','bank']::text[])),
  ADD CONSTRAINT system_credit_supply_ledger_event_type_check
    CHECK (length(btrim(event_type)) > 0),
  ADD CONSTRAINT system_credit_supply_ledger_source_check CHECK (
    (
      event_type = 'treasury_initialization'
      AND channel = 'system'
      AND market_transaction_id IS NULL
      AND workshop_transaction_id IS NULL
      AND player_id IS NULL
      AND ship_id IS NULL
      AND good_code IS NULL
      AND gross_credits = 0
    )
    OR
    (
      channel IN ('market','workshop')
      AND ((market_transaction_id IS NOT NULL)::integer
        + (workshop_transaction_id IS NOT NULL)::integer = 1)
      AND player_id IS NOT NULL
      AND ship_id IS NOT NULL
      AND good_code IS NOT NULL
      AND quantity > 0
      AND gross_credits > 0
    )
    OR
    (
      channel = 'bank'
      AND market_transaction_id IS NULL
      AND workshop_transaction_id IS NULL
      AND good_code IS NULL
      AND quantity = 0
    )
  ),
  ADD CONSTRAINT system_credit_supply_ledger_conservation CHECK (
    treasury_delta_credits
      + player_delta_credits
      + crew_delta_credits
      + escrow_delta_credits
      + external_delta_credits
      = credits_created - credits_destroyed
  );

ALTER TABLE private.system_credit_supply_ledger
  RENAME CONSTRAINT npc_credit_supply_ledger_pkey TO system_credit_supply_ledger_pkey;
ALTER TABLE private.system_credit_supply_ledger
  RENAME CONSTRAINT npc_credit_supply_ledger_good_code_fkey TO system_credit_supply_ledger_good_code_fkey;
ALTER TABLE private.system_credit_supply_ledger
  RENAME CONSTRAINT npc_credit_supply_ledger_market_transaction_id_fkey TO system_credit_supply_ledger_market_transaction_id_fkey;
ALTER TABLE private.system_credit_supply_ledger
  RENAME CONSTRAINT npc_credit_supply_ledger_player_id_fkey TO system_credit_supply_ledger_player_id_fkey;
ALTER TABLE private.system_credit_supply_ledger
  RENAME CONSTRAINT npc_credit_supply_ledger_ship_id_fkey TO system_credit_supply_ledger_ship_id_fkey;
ALTER TABLE private.system_credit_supply_ledger
  RENAME CONSTRAINT npc_credit_supply_ledger_system_fkey TO system_credit_supply_ledger_system_fkey;
ALTER TABLE private.system_credit_supply_ledger
  RENAME CONSTRAINT npc_credit_supply_ledger_workshop_transaction_id_fkey TO system_credit_supply_ledger_workshop_transaction_id_fkey;
ALTER TABLE private.system_credit_supply_ledger
  RENAME CONSTRAINT npc_credit_supply_ledger_credits_created_check TO system_credit_supply_ledger_credits_created_check;
ALTER TABLE private.system_credit_supply_ledger
  RENAME CONSTRAINT npc_credit_supply_ledger_credits_destroyed_check TO system_credit_supply_ledger_credits_destroyed_check;
ALTER TABLE private.system_credit_supply_ledger
  RENAME CONSTRAINT npc_credit_supply_ledger_gross_credits_check TO system_credit_supply_ledger_gross_credits_check;
ALTER TABLE private.system_credit_supply_ledger
  RENAME CONSTRAINT npc_credit_supply_ledger_quantity_check TO system_credit_supply_ledger_quantity_check;

ALTER INDEX private.npc_credit_supply_ledger_market_tx_uidx RENAME TO system_credit_supply_ledger_market_tx_uidx;
ALTER INDEX private.npc_credit_supply_ledger_system_idx RENAME TO system_credit_supply_ledger_system_idx;
ALTER INDEX private.npc_credit_supply_ledger_treasury_seed_uidx RENAME TO system_credit_supply_ledger_treasury_seed_uidx;
ALTER INDEX private.npc_credit_supply_ledger_workshop_tx_uidx RENAME TO system_credit_supply_ledger_workshop_tx_uidx;

CREATE UNIQUE INDEX system_credit_supply_ledger_bank_transaction_uidx
  ON private.system_credit_supply_ledger ((metadata->>'bank_transaction_id'))
  WHERE channel = 'bank' AND metadata ? 'bank_transaction_id';

CREATE INDEX system_credit_supply_ledger_system_time_idx
  ON private.system_credit_supply_ledger (system_x, system_y, system_z, occurred_at DESC);

COMMENT ON TABLE private.system_credit_supply_ledger IS
  'Permanent system-wide journal of credit creation, destruction, transfers, escrow, and bank balance-sheet movements.';

ALTER TABLE public.planetary_demand_missions
  ADD COLUMN reward_reserved_credits bigint NOT NULL DEFAULT 0;

ALTER TABLE public.planetary_demand_missions
  ADD CONSTRAINT planetary_demand_missions_reward_reserve_check
  CHECK (reward_reserved_credits >= 0 AND reward_reserved_credits <= reward_credits);


CREATE OR REPLACE FUNCTION private.accept_planetary_demand_mission(p_mission_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship_reference public.ships%ROWTYPE;
  v_ship public.ships%ROWTYPE;
  v_system public.systems%ROWTYPE;
  v_treasury public.bank_treasuries%ROWTYPE;
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_active_count integer;
  v_now timestamptz := clock_timestamp();
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_mission_id IS NULL THEN
    RAISE EXCEPTION 'MISSION_NOT_AVAILABLE' USING ERRCODE = '22023';
  END IF;

  -- Lock order is treasury -> ship -> mission, matching financial operations.
  SELECT s.*
  INTO v_ship_reference
  FROM public.ships AS s
  WHERE s.player_id = v_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT t.*
  INTO v_treasury
  FROM public.bank_treasuries AS t
  WHERE t.system_x = v_ship_reference.x
    AND t.system_y = v_ship_reference.y
    AND t.system_z = v_ship_reference.z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.id = v_ship_reference.id
    AND s.player_id = v_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_ship.x <> v_ship_reference.x
    OR v_ship.y <> v_ship_reference.y
    OR v_ship.z <> v_ship_reference.z THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE = '40001';
  END IF;

  SELECT s.*
  INTO v_system
  FROM public.systems AS s
  WHERE s.x = v_ship.x
    AND s.y = v_ship.y
    AND s.z = v_ship.z;

  IF NOT FOUND
    OR v_ship.planet_number <> v_system.jump_port_planet
    OR NOT private.market_ship_is_docked(v_ship.id)
  THEN
    RAISE EXCEPTION 'SHIP_NOT_AT_JUMP_PORT' USING ERRCODE = '55000';
  END IF;

  SELECT count(*)::integer
  INTO v_active_count
  FROM public.planetary_demand_missions AS m
  WHERE m.player_id = v_user_id
    AND m.status = 'accepted';

  IF v_active_count >= 5 THEN
    RAISE EXCEPTION 'MISSION_ACTIVE_LIMIT_REACHED' USING ERRCODE = '55000';
  END IF;

  SELECT m.*
  INTO v_mission
  FROM public.planetary_demand_missions AS m
  WHERE m.id = p_mission_id
    AND m.status = 'available'
    AND m.system_x = v_ship.x
    AND m.system_y = v_ship.y
    AND m.system_z = v_ship.z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_NOT_AVAILABLE' USING ERRCODE = '55000';
  END IF;

  IF v_treasury.treasury_credits < v_mission.reward_credits THEN
    RAISE EXCEPTION 'INSUFFICIENT_TREASURY_LIQUIDITY' USING ERRCODE = '23514';
  END IF;

  UPDATE public.bank_treasuries AS t
  SET treasury_credits = t.treasury_credits - v_mission.reward_credits,
      updated_at = v_now
  WHERE t.system_x = v_mission.system_x
    AND t.system_y = v_mission.system_y
    AND t.system_z = v_mission.system_z;

  UPDATE public.planetary_demand_missions AS m
  SET status = 'accepted',
      player_id = v_user_id,
      accepted_at = v_now,
      reward_reserved_credits = v_mission.reward_credits
  WHERE m.id = v_mission.id
  RETURNING m.* INTO v_mission;

  INSERT INTO public.bank_transactions (
    system_x, system_y, system_z, player_id, ship_id, event_type,
    amount_credits, treasury_delta_credits, ship_delta_credits, metadata, created_at
  )
  VALUES (
    v_mission.system_x, v_mission.system_y, v_mission.system_z,
    v_user_id, v_ship.id, 'mission_reward_reserved',
    v_mission.reward_credits, -v_mission.reward_credits, 0,
    jsonb_build_object(
      'mission_id',v_mission.id,
      'funding_source','system_treasury',
      'escrow_account','planetary_demand_mission'
    ),
    v_now
  );

  PERFORM private.create_planetary_demand_mission(
    v_ship.x,
    v_ship.y,
    v_ship.z
  );

  RETURN jsonb_build_object(
    'mission_id', v_mission.id,
    'mission_name', v_mission.mission_name,
    'reward_credits', v_mission.reward_credits,
    'active_missions_count', v_active_count + 1
  );
END;
$function$


CREATE OR REPLACE FUNCTION private.cancel_planetary_demand_mission(p_mission_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship_reference public.ships%ROWTYPE;
  v_ship public.ships%ROWTYPE;
  v_mission_reference public.planetary_demand_missions%ROWTYPE;
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_treasury public.bank_treasuries%ROWTYPE;
  v_cancellation_fee bigint;
  v_new_credits bigint;
  v_released_reserve bigint;
  v_now timestamptz := clock_timestamp();
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT m.*
  INTO v_mission_reference
  FROM public.planetary_demand_missions AS m
  WHERE m.id = p_mission_id
    AND m.player_id = v_user_id
    AND m.status = 'accepted';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_NOT_FOUND_OR_NOT_OWNED' USING ERRCODE = 'P0002';
  END IF;

  SELECT t.*
  INTO v_treasury
  FROM public.bank_treasuries AS t
  WHERE t.system_x = v_mission_reference.system_x
    AND t.system_y = v_mission_reference.system_y
    AND t.system_z = v_mission_reference.system_z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT m.*
  INTO v_mission
  FROM public.planetary_demand_missions AS m
  WHERE m.id = p_mission_id
    AND m.player_id = v_user_id
    AND m.status = 'accepted'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_NOT_FOUND_OR_NOT_OWNED' USING ERRCODE = 'P0002';
  END IF;

  v_cancellation_fee := ceil(v_mission.reward_credits::numeric * 0.20)::bigint;
  v_released_reserve := v_mission.reward_reserved_credits;

  IF v_ship.credits < v_cancellation_fee THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS_FOR_CANCELLATION' USING ERRCODE = '23514';
  END IF;

  IF v_released_reserve > 0 THEN
    UPDATE public.bank_treasuries AS t
    SET treasury_credits = t.treasury_credits + v_released_reserve,
        updated_at = v_now
    WHERE t.system_x = v_mission.system_x
      AND t.system_y = v_mission.system_y
      AND t.system_z = v_mission.system_z;

    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id, event_type,
      amount_credits, treasury_delta_credits, ship_delta_credits, metadata, created_at
    )
    VALUES (
      v_mission.system_x, v_mission.system_y, v_mission.system_z,
      v_user_id, v_ship.id, 'mission_reward_reservation_released',
      v_released_reserve, v_released_reserve, 0,
      jsonb_build_object(
        'mission_id',v_mission.id,
        'funding_source','system_treasury',
        'escrow_account','planetary_demand_mission'
      ),
      v_now
    );
  END IF;

  UPDATE public.ships AS s
  SET credits = s.credits - v_cancellation_fee
  WHERE s.id = v_ship.id
  RETURNING s.credits INTO v_new_credits;

  IF v_cancellation_fee > 0 THEN
    UPDATE public.bank_treasuries AS t
    SET treasury_credits = t.treasury_credits + v_cancellation_fee,
        updated_at = v_now
    WHERE t.system_x = v_mission.system_x
      AND t.system_y = v_mission.system_y
      AND t.system_z = v_mission.system_z;

    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id,
      event_type, amount_credits, treasury_delta_credits, ship_delta_credits,
      metadata, created_at
    )
    VALUES (
      v_mission.system_x, v_mission.system_y, v_mission.system_z,
      v_user_id, v_ship.id, 'fine_income', v_cancellation_fee,
      v_cancellation_fee, -v_cancellation_fee,
      jsonb_build_object(
        'source', 'planetary_mission_cancellation',
        'mission_id', v_mission.id,
        'mission_reward_credits', v_mission.reward_credits
      ),
      v_now
    );
  END IF;

  DELETE FROM public.planetary_demand_missions AS m
  WHERE m.id = v_mission.id;

  RETURN jsonb_build_object(
    'mission_id', v_mission.id,
    'mission_name', v_mission.mission_name,
    'fee_credits', v_cancellation_fee,
    'credits', v_new_credits
  );
END;
$function$


CREATE OR REPLACE FUNCTION private.classify_system_npc_treasury_result()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.channel IN ('market','workshop')
     AND NEW.event_type = 'npc_sale_to_player'
     AND NEW.treasury_delta_credits <> 0 THEN
    UPDATE private.system_credit_supply_ledger
    SET treasury_result_delta_credits = NEW.treasury_delta_credits
    WHERE id = NEW.id;
  END IF;
  RETURN NEW;
END;
$function$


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
    SELECT m.*
    FROM public.planetary_demand_missions AS m
    WHERE m.player_id = NEW.player_id
      AND m.status = 'accepted'
      AND m.system_x = NEW.x
      AND m.system_y = NEW.y
      AND m.system_z = NEW.z
      AND m.destination_planet = NEW.planet_number
    ORDER BY m.accepted_at, m.id
    FOR UPDATE
  LOOP
    SELECT floor(i.quantity)::integer
    INTO v_inventory_quantity
    FROM public.ship_inventory AS i
    WHERE i.ship_id = NEW.id
      AND i.good_code = v_mission.good_code
    FOR UPDATE;

    IF NOT FOUND OR v_inventory_quantity <= 0 THEN CONTINUE; END IF;

    v_delivery_quantity := LEAST(
      v_inventory_quantity,
      v_mission.quantity - v_mission.delivered_quantity
    );
    IF v_delivery_quantity <= 0 THEN CONTINUE; END IF;

    IF v_delivery_quantity = v_inventory_quantity THEN
      DELETE FROM public.ship_inventory AS i
      WHERE i.ship_id = NEW.id
        AND i.good_code = v_mission.good_code;
    ELSE
      UPDATE public.ship_inventory AS i
      SET quantity = i.quantity - v_delivery_quantity,
          updated_at = clock_timestamp()
      WHERE i.ship_id = NEW.id
        AND i.good_code = v_mission.good_code;
    END IF;

    v_delivered_total := v_mission.delivered_quantity + v_delivery_quantity;

    IF v_delivered_total >= v_mission.quantity THEN
      IF v_mission.reward_reserved_credits <> v_mission.reward_credits THEN
        RAISE EXCEPTION 'MISSION_REWARD_NOT_RESERVED' USING ERRCODE = '23514';
      END IF;

      UPDATE public.ships AS s
      SET credits = s.credits + v_mission.reward_reserved_credits
      WHERE s.id = NEW.id;

      INSERT INTO public.bank_transactions (
        system_x, system_y, system_z, player_id, ship_id, event_type,
        amount_credits, treasury_delta_credits, ship_delta_credits, metadata
      )
      VALUES (
        v_mission.system_x, v_mission.system_y, v_mission.system_z,
        NEW.player_id, NEW.id, 'mission_reward',
        v_mission.reward_reserved_credits, 0, v_mission.reward_reserved_credits,
        jsonb_build_object(
          'mission_id', v_mission.id,
          'mission_name', v_mission.mission_name,
          'good_code', v_mission.good_code,
          'delivered_quantity', v_mission.quantity,
          'funding_source', 'system_treasury_reserved'
        )
      );

      DELETE FROM public.planetary_demand_missions AS m
      WHERE m.id = v_mission.id;
    ELSE
      UPDATE public.planetary_demand_missions AS m
      SET delivered_quantity = v_delivered_total
      WHERE m.id = v_mission.id;
    END IF;
  END LOOP;

  RETURN NEW;
END;
$function$


CREATE OR REPLACE FUNCTION private.get_bank_commercial_metrics()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship_id uuid;
  v_context record;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.id INTO v_ship_id
  FROM public.ships AS s
  WHERE s.player_id = v_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_context
  FROM private.bank_context_system(v_ship_id);

  RETURN jsonb_build_object(
    'p2p_commission_income_credits',
      COALESCE((
        SELECT sum(f.commission_credits)
        FROM public.p2p_market_fills AS f
        WHERE f.system_x = v_context.system_x
          AND f.system_y = v_context.system_y
          AND f.system_z = v_context.system_z
      ), 0),
    'npc_credits_created_credits',
      COALESCE((
        SELECT sum(l.credits_created)
        FROM private.system_credit_supply_ledger AS l
        WHERE l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
      ), 0),
    'npc_credits_destroyed_credits',
      COALESCE((
        SELECT sum(l.credits_destroyed)
        FROM private.system_credit_supply_ledger AS l
        WHERE l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
      ), 0),
    'npc_legacy_unreconciled_sales_count',
      COALESCE((
        SELECT count(*)
        FROM private.system_credit_supply_ledger AS l
        WHERE l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
          AND l.event_type = 'npc_sale_to_player_unreconciled'
      ), 0),
    'npc_legacy_unreconciled_destroyed_min_credits',
      COALESCE((
        SELECT sum((l.metadata->>'destroyed_min_credits')::bigint)
        FROM private.system_credit_supply_ledger AS l
        WHERE l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
          AND l.event_type = 'npc_sale_to_player_unreconciled'
      ), 0),
    'npc_legacy_unreconciled_destroyed_max_credits',
      COALESCE((
        SELECT sum((l.metadata->>'destroyed_max_credits')::bigint)
        FROM private.system_credit_supply_ledger AS l
        WHERE l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
          AND l.event_type = 'npc_sale_to_player_unreconciled'
      ), 0)
  );
END;
$function$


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
  p2p_escrow_total bigint;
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

  SELECT COALESCE(sum(o.escrow_credits),0)
  INTO p2p_escrow_total
  FROM public.p2p_market_orders AS o
  WHERE o.player_id=uid AND o.side='buy' AND o.status='open' AND o.escrow_credits>0;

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
        'mission_reward','deposit_interest_accrued','carrier_ticket_refund','starting_allowance','p2p_market_sell'
      ) THEN b.amount_credits ELSE 0 END AS income_credits,
      CASE WHEN b.event_type IN (
        'loan_interest_paid','loan_interest_accrued','fine_income','carrier_ticket_purchase',
        'crew_hiring','crew_payroll','ship_module_purchase','p2p_market_commission','p2p_market_buy'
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
        'mission_reward','deposit_interest_accrued','carrier_ticket_refund','starting_allowance','p2p_market_sell'
      ) THEN b.amount_credits ELSE 0 END AS income_credits,
      CASE WHEN b.event_type IN (
        'loan_interest_paid','loan_interest_accrued','fine_income','carrier_ticket_purchase',
        'crew_hiring','crew_payroll','ship_module_purchase','p2p_market_commission','p2p_market_buy'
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
        WHEN b.event_type='p2p_market_commission' THEN 'Comisión comercial P2P'
        WHEN b.event_type='starting_allowance' THEN 'Dotación inicial'
        WHEN b.event_type='deposit' THEN 'Depósito'
        WHEN b.event_type='withdrawal' THEN 'Retirada de depósito'
        WHEN b.event_type='loan_disbursement' THEN 'Préstamo recibido'
        WHEN b.event_type='loan_repayment' THEN 'Amortización de préstamo'
        ELSE b.event_type
      END AS description,
      CASE
        WHEN b.event_type IN (
          'mission_reward','deposit_interest_accrued','carrier_ticket_refund','starting_allowance','p2p_market_sell'
        ) THEN 'income'
        WHEN b.event_type IN (
          'loan_interest_paid','loan_interest_accrued','fine_income','carrier_ticket_purchase',
          'crew_hiring','crew_payroll','ship_module_purchase','p2p_market_commission','p2p_market_buy'
        ) THEN 'expense'
        ELSE 'transfer'
      END AS flow_type
    FROM public.bank_transactions AS b
    WHERE b.player_id=uid
      AND b.event_type NOT IN (
        'market_spread_income','market_purchase_from_player','workshop_spread_income',
        'p2p_market_buy','p2p_market_sell','p2p_market_commission',
        'mission_reward_reserved','mission_reward_reservation_released',
        'p2p_order_escrowed','p2p_order_escrow_refunded'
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

    UNION ALL

    SELECT 'p2p-buy-'||f.id::text AS transaction_id,
      f.created_at AS occurred_at,
      'p2p_market_buy' AS event_type,
      f.gross_credits AS amount_credits,
      -f.gross_credits AS cash_delta_credits,
      'Compra P2P: ' || f.quantity::text || ' × ' || g.name AS description,
      'expense' AS flow_type
    FROM public.p2p_market_fills AS f
    JOIN public.goods AS g ON g.code=f.good_code
    WHERE f.buyer_player_id=uid

    UNION ALL

    SELECT 'p2p-sell-'||f.id::text AS transaction_id,
      f.created_at AS occurred_at,
      'p2p_market_sell' AS event_type,
      f.gross_credits AS amount_credits,
      f.gross_credits AS cash_delta_credits,
      'Venta P2P: ' || f.quantity::text || ' × ' || g.name AS description,
      'income' AS flow_type
    FROM public.p2p_market_fills AS f
    JOIN public.goods AS g ON g.code=f.good_code
    WHERE f.seller_player_id=uid

    UNION ALL

    SELECT 'p2p-fee-'||f.id::text AS transaction_id,
      f.created_at AS occurred_at,
      'p2p_market_commission' AS event_type,
      f.commission_credits AS amount_credits,
      -f.commission_credits AS cash_delta_credits,
      'Comisión comercial P2P: ' || f.quantity::text || ' × ' || g.name AS description,
      'expense' AS flow_type
    FROM public.p2p_market_fills AS f
    JOIN public.goods AS g ON g.code=f.good_code
    WHERE f.seller_player_id=uid AND f.commission_credits>0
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
    'assets_credits',ship_row.credits+deposits_total+p2p_escrow_total,
    'liabilities_credits',liabilities_total,
    'equity_credits',ship_row.credits+deposits_total+p2p_escrow_total-liabilities_total,
    'ship_value_credits',NULL,
    'income_credits',income_total,'expenses_credits',expense_total,
    'history',history_json,'transactions',transactions_json
  );
END;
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
$function$


CREATE OR REPLACE FUNCTION private.record_bank_credit_supply_flow()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM private.record_bank_credit_supply_flow(NEW);
  RETURN NEW;
END;
$function$


CREATE OR REPLACE FUNCTION private.record_bank_credit_supply_flow(p_transaction bank_transactions)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_amount bigint := round(COALESCE(p_transaction.amount_credits,0))::bigint;
  v_treasury bigint := round(COALESCE(p_transaction.treasury_delta_credits,0))::bigint;
  v_player bigint := round(COALESCE(p_transaction.ship_delta_credits,0))::bigint;
  v_crew bigint := 0;
  v_escrow bigint := 0;
  v_external bigint := 0;
  v_loan_asset bigint := 0;
  v_deposit_liability bigint := 0;
  v_result bigint := 0;
  v_net bigint;
BEGIN
  IF p_transaction.event_type IN (
    'market_spread_income',
    'market_purchase_from_player',
    'workshop_spread_income'
  ) THEN
    RETURN;
  END IF;

  CASE p_transaction.event_type
    WHEN 'crew_payroll' THEN
      v_crew := v_amount;
    WHEN 'carrier_ticket_purchase' THEN
      v_external := v_amount;
    WHEN 'carrier_ticket_refund' THEN
      v_external := -v_amount;
    WHEN 'p2p_order_escrowed' THEN
      v_escrow := v_amount;
    WHEN 'p2p_order_escrow_refunded' THEN
      v_escrow := -v_amount;
    WHEN 'mission_reward_reserved' THEN
      v_escrow := v_amount;
    WHEN 'mission_reward_reservation_released' THEN
      v_escrow := -v_amount;
    WHEN 'mission_reward' THEN
      IF p_transaction.metadata->>'funding_source' = 'system_treasury_reserved' THEN
        v_escrow := -v_amount;
      END IF;
    WHEN 'p2p_market_buy' THEN
      -- The buyer's cash left the ship when the buy order was escrowed.
      v_player := 0;
      v_escrow := -v_amount;
    ELSE
      NULL;
  END CASE;

  IF p_transaction.event_type = 'fine_income'
     AND p_transaction.metadata->>'source' = 'interstellar_carrier_cancellation' THEN
    v_external := -v_amount;
  END IF;

  CASE p_transaction.event_type
    WHEN 'loan_disbursement' THEN
      v_loan_asset := v_amount;
    WHEN 'loan_interest_accrued' THEN
      v_loan_asset := v_amount;
      v_result := v_amount;
    WHEN 'loan_interest_paid' THEN
      v_loan_asset := -COALESCE(
        NULLIF(p_transaction.metadata->>'previously_accrued_credits','')::bigint,
        0
      );
      v_result := COALESCE(
        NULLIF(p_transaction.metadata->>'new_interest_credits','')::bigint,
        v_amount
      );
    WHEN 'loan_repayment' THEN
      v_loan_asset := -v_amount;
    WHEN 'deposit' THEN
      v_deposit_liability := v_amount;
    WHEN 'deposit_interest_accrued' THEN
      v_deposit_liability := v_amount;
      v_result := -v_amount;
    WHEN 'withdrawal' THEN
      v_deposit_liability := -v_amount;
    WHEN 'fine_income' THEN
      v_result := v_amount;
    WHEN 'crew_hiring' THEN
      v_result := v_amount;
    WHEN 'ship_module_purchase' THEN
      v_result := v_treasury;
    WHEN 'p2p_market_commission' THEN
      v_result := v_treasury;
    WHEN 'mission_reward' THEN
      v_result := -v_amount;
    ELSE
      NULL;
  END CASE;

  v_net := v_treasury + v_player + v_crew + v_escrow + v_external;

  INSERT INTO private.system_credit_supply_ledger (
    system_x, system_y, system_z, event_type, channel,
    player_id, ship_id, quantity, gross_credits,
    treasury_delta_credits, player_delta_credits,
    crew_delta_credits, escrow_delta_credits, external_delta_credits,
    loan_asset_delta_credits, deposit_liability_delta_credits,
    treasury_result_delta_credits,
    credits_created, credits_destroyed, occurred_at, metadata
  )
  VALUES (
    p_transaction.system_x, p_transaction.system_y, p_transaction.system_z,
    p_transaction.event_type, 'bank',
    p_transaction.player_id, p_transaction.ship_id, 0,
    GREATEST(0,abs(v_amount)),
    v_treasury, v_player, v_crew, v_escrow, v_external,
    v_loan_asset, v_deposit_liability, v_result,
    GREATEST(v_net,0), GREATEST(-v_net,0),
    p_transaction.created_at,
    COALESCE(p_transaction.metadata,'{}'::jsonb)
      || jsonb_build_object('bank_transaction_id',p_transaction.id)
  )
  ON CONFLICT DO NOTHING;
END;
$function$


CREATE OR REPLACE FUNCTION private.record_npc_market_credit_flow()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_good public.goods%ROWTYPE;
  v_planet public.planets%ROWTYPE;
  v_pricing record;
  v_base_total bigint := 0;
  v_spread bigint := 0;
  v_treasury_delta bigint := 0;
  v_player_delta bigint := 0;
  v_created bigint := 0;
  v_destroyed bigint := 0;
  v_event_type text;
BEGIN
  SELECT * INTO v_good
  FROM public.goods
  WHERE code = NEW.good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NPC_CREDIT_AUDIT_GOOD_NOT_FOUND' USING ERRCODE = '23503';
  END IF;

  SELECT * INTO v_planet
  FROM public.planets
  WHERE system_x = NEW.system_x
    AND system_y = NEW.system_y
    AND system_z = NEW.system_z
    AND planet_number = NEW.planet_number;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NPC_CREDIT_AUDIT_PLANET_NOT_FOUND' USING ERRCODE = '23503';
  END IF;

  IF NEW.side = 'buy' THEN
    SELECT * INTO v_pricing
    FROM private.calculate_market_prices(
      v_good.reference_price_credits,
      v_good.branch,
      v_planet.vocation,
      v_planet.secondary_vocations,
      NULL
    );

    v_base_total := v_pricing.adjusted_reference_price_credits * NEW.quantity;
    v_spread := GREATEST(0, NEW.total_credits - v_base_total);
    v_treasury_delta := v_spread;
    v_player_delta := -NEW.total_credits;
    v_destroyed := GREATEST(0, NEW.total_credits - v_spread);
    v_event_type := 'npc_sale_to_player';
  ELSE
    v_treasury_delta := -NEW.total_credits;
    v_player_delta := NEW.total_credits;
    v_event_type := 'npc_purchase_from_player';
  END IF;

  INSERT INTO private.system_credit_supply_ledger (
    system_x, system_y, system_z, event_type, channel,
    market_transaction_id, player_id, ship_id, good_code,
    quantity, gross_credits, treasury_delta_credits, player_delta_credits,
    credits_created, credits_destroyed, occurred_at, metadata
  )
  VALUES (
    NEW.system_x, NEW.system_y, NEW.system_z,
    v_event_type, v_good.sales_channel,
    NEW.id, (SELECT s.player_id FROM public.ships AS s WHERE s.id = NEW.ship_id),
    NEW.ship_id, NEW.good_code,
    NEW.quantity, NEW.total_credits, v_treasury_delta, v_player_delta,
    v_created, v_destroyed, NEW.created_at,
    jsonb_build_object(
      'unit_price_credits', NEW.unit_price_credits,
      'adjusted_reference_total_credits', v_base_total,
      'treasury_spread_credits', v_spread,
      'accounting', 'npc_treasury_delta_plus_player_delta_equals_issuance_minus_destruction'
    )
  );

  RETURN NEW;
END;
$function$


CREATE OR REPLACE FUNCTION private.record_npc_treasury_initialization()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  INSERT INTO private.system_credit_supply_ledger (
    system_x, system_y, system_z, event_type, channel,
    treasury_delta_credits, player_delta_credits,
    credits_created, credits_destroyed, occurred_at, metadata
  )
  VALUES (
    NEW.system_x, NEW.system_y, NEW.system_z,
    'treasury_initialization', 'system',
    NEW.treasury_credits, 0,
    NEW.treasury_credits, 0,
    NEW.updated_at,
    jsonb_build_object('opening_balance_baseline', true, 'source', 'bank_treasury_insert')
  )
  ON CONFLICT (system_x, system_y, system_z)
    WHERE event_type = 'treasury_initialization'
  DO NOTHING;

  RETURN NEW;
END;
$function$


CREATE OR REPLACE FUNCTION private.record_npc_workshop_credit_flow()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_good public.goods%ROWTYPE;
  v_planet public.planets%ROWTYPE;
  v_pricing record;
  v_base_total bigint;
  v_spread bigint;
  v_player_id uuid;
BEGIN
  SELECT * INTO v_good
  FROM public.goods
  WHERE code = NEW.good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NPC_CREDIT_AUDIT_GOOD_NOT_FOUND' USING ERRCODE = '23503';
  END IF;

  SELECT * INTO v_planet
  FROM public.planets
  WHERE system_x = NEW.system_x
    AND system_y = NEW.system_y
    AND system_z = NEW.system_z
    AND planet_number = NEW.planet_number;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NPC_CREDIT_AUDIT_PLANET_NOT_FOUND' USING ERRCODE = '23503';
  END IF;

  SELECT s.player_id INTO v_player_id
  FROM public.ships AS s
  WHERE s.id = NEW.ship_id;

  SELECT * INTO v_pricing
  FROM private.calculate_market_prices(
    v_good.reference_price_credits,
    v_good.branch,
    v_planet.vocation,
    v_planet.secondary_vocations,
    NULL
  );

  v_base_total := v_pricing.adjusted_reference_price_credits * NEW.quantity;
  v_spread := GREATEST(0, NEW.total_credits - v_base_total);

  INSERT INTO private.system_credit_supply_ledger (
    system_x, system_y, system_z, event_type, channel,
    workshop_transaction_id, player_id, ship_id, good_code,
    quantity, gross_credits, treasury_delta_credits, player_delta_credits,
    credits_created, credits_destroyed, occurred_at, metadata
  )
  VALUES (
    NEW.system_x, NEW.system_y, NEW.system_z,
    'npc_sale_to_player', 'workshop',
    NEW.id, v_player_id, NEW.ship_id, NEW.good_code,
    NEW.quantity, NEW.total_credits, v_spread, -NEW.total_credits,
    0, GREATEST(0, NEW.total_credits - v_spread), NEW.created_at,
    jsonb_build_object(
      'unit_price_credits', NEW.unit_price_credits,
      'adjusted_reference_total_credits', v_base_total,
      'treasury_spread_credits', v_spread,
      'accounting', 'npc_treasury_delta_plus_player_delta_equals_issuance_minus_destruction'
    )
  );

  RETURN NEW;
END;
$function$


CREATE OR REPLACE FUNCTION private.record_p2p_fill_financial_transactions()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_metadata jsonb;
  v_buy_limit bigint;
  v_refund bigint;
BEGIN
  v_metadata := jsonb_build_object(
    'fill_id', NEW.id,
    'good_code', NEW.good_code,
    'quantity', NEW.quantity,
    'unit_price_credits', NEW.unit_price_credits,
    'gross_credits', NEW.gross_credits,
    'commission_rate_percent', NEW.commission_rate_percent,
    'commission_credits', NEW.commission_credits,
    'seller_net_credits', NEW.seller_net_credits
  );

  SELECT limit_price_credits
  INTO v_buy_limit
  FROM public.p2p_market_orders
  WHERE id = NEW.buy_order_id;

  v_refund := GREATEST(
    0,
    NEW.quantity * COALESCE(v_buy_limit,NEW.unit_price_credits) - NEW.gross_credits
  );

  INSERT INTO public.bank_transactions (
    system_x, system_y, system_z, player_id, ship_id, event_type,
    amount_credits, treasury_delta_credits, ship_delta_credits, created_at, metadata
  )
  VALUES (
    NEW.system_x, NEW.system_y, NEW.system_z,
    NEW.buyer_player_id, NEW.buyer_ship_id, 'p2p_market_buy',
    NEW.gross_credits, 0, 0, NEW.created_at, v_metadata
  );

  IF v_refund > 0 THEN
    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id, event_type,
      amount_credits, treasury_delta_credits, ship_delta_credits, created_at, metadata
    )
    VALUES (
      NEW.system_x, NEW.system_y, NEW.system_z,
      NEW.buyer_player_id, NEW.buyer_ship_id, 'p2p_order_escrow_refunded',
      v_refund, 0, v_refund, NEW.created_at,
      v_metadata || jsonb_build_object('order_id',NEW.buy_order_id,'price_improvement',true)
    );
  END IF;

  INSERT INTO public.bank_transactions (
    system_x, system_y, system_z, player_id, ship_id, event_type,
    amount_credits, treasury_delta_credits, ship_delta_credits, created_at, metadata
  )
  VALUES (
    NEW.system_x, NEW.system_y, NEW.system_z,
    NEW.seller_player_id, NEW.seller_ship_id, 'p2p_market_sell',
    NEW.gross_credits, 0, NEW.gross_credits, NEW.created_at, v_metadata
  );

  RETURN NEW;
END;
$function$


CREATE OR REPLACE FUNCTION private.record_p2p_order_credit_escrow()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.side <> 'buy' THEN
    RETURN NEW;
  END IF;

  IF COALESCE(OLD.escrow_credits,0) = 0 AND NEW.escrow_credits > 0 THEN
    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id, event_type,
      amount_credits, treasury_delta_credits, ship_delta_credits, metadata, created_at
    )
    VALUES (
      NEW.system_x, NEW.system_y, NEW.system_z, NEW.player_id, NEW.ship_id,
      'p2p_order_escrowed', NEW.escrow_credits, 0, -NEW.escrow_credits,
      jsonb_build_object('order_id',NEW.id), NEW.updated_at
    );
  ELSIF NEW.status = 'cancelled'
    AND OLD.escrow_credits > 0
    AND NEW.escrow_credits = 0 THEN
    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id, event_type,
      amount_credits, treasury_delta_credits, ship_delta_credits, metadata, created_at
    )
    VALUES (
      NEW.system_x, NEW.system_y, NEW.system_z, NEW.player_id, NEW.ship_id,
      'p2p_order_escrow_refunded', OLD.escrow_credits, 0, OLD.escrow_credits,
      jsonb_build_object('order_id',NEW.id), NEW.updated_at
    );
  END IF;

  RETURN NEW;
END;
$function$



-- Backfill NPC sale margins into the treasury result field.
UPDATE private.system_credit_supply_ledger
SET treasury_result_delta_credits = treasury_delta_credits
WHERE channel IN ('market','workshop')
  AND event_type = 'npc_sale_to_player'
  AND treasury_result_delta_credits = 0;

DROP TRIGGER IF EXISTS system_credit_supply_ledger_classify_treasury_result
  ON private.system_credit_supply_ledger;
CREATE TRIGGER system_credit_supply_ledger_classify_treasury_result
AFTER INSERT ON private.system_credit_supply_ledger
FOR EACH ROW
EXECUTE FUNCTION private.classify_system_npc_treasury_result();

-- Backfill the retained personal statement rows once. Older pruned rows cannot
-- be reconstructed and are deliberately not fabricated.
DO $migration$
DECLARE
  v_transaction public.bank_transactions%ROWTYPE;
BEGIN
  FOR v_transaction IN
    SELECT * FROM public.bank_transactions ORDER BY id
  LOOP
    PERFORM private.record_bank_credit_supply_flow(v_transaction);
  END LOOP;
END;
$migration$;

DROP TRIGGER IF EXISTS bank_transactions_record_system_credit_flow
  ON public.bank_transactions;
CREATE TRIGGER bank_transactions_record_system_credit_flow
AFTER INSERT ON public.bank_transactions
FOR EACH ROW
EXECUTE FUNCTION private.record_bank_credit_supply_flow();

DROP TRIGGER IF EXISTS p2p_market_orders_record_credit_escrow
  ON public.p2p_market_orders;
CREATE TRIGGER p2p_market_orders_record_credit_escrow
AFTER UPDATE OF escrow_credits ON public.p2p_market_orders
FOR EACH ROW
EXECUTE FUNCTION private.record_p2p_order_credit_escrow();
