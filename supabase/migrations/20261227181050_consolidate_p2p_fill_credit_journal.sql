-- Migration 20261227181050: consolidate each P2P fill into one conserved journal entry.

CREATE OR REPLACE FUNCTION private.record_bank_credit_supply_flow(
  p_transaction public.bank_transactions
)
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
    'workshop_spread_income',
    'p2p_market_buy',
    'p2p_market_sell',
    'p2p_market_commission'
  ) OR (
    p_transaction.event_type = 'p2p_order_escrow_refunded'
    AND p_transaction.metadata ? 'fill_id'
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
$function$;

CREATE OR REPLACE FUNCTION private.record_p2p_fill_system_credit_flow()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_buy_limit bigint;
  v_reserved bigint;
  v_refund bigint;
BEGIN
  SELECT limit_price_credits
  INTO v_buy_limit
  FROM public.p2p_market_orders
  WHERE id = NEW.buy_order_id;

  v_reserved := NEW.quantity * COALESCE(v_buy_limit,NEW.unit_price_credits);
  v_refund := GREATEST(0,v_reserved-NEW.gross_credits);

  INSERT INTO private.system_credit_supply_ledger (
    system_x,system_y,system_z,event_type,channel,
    player_id,ship_id,quantity,gross_credits,
    treasury_delta_credits,player_delta_credits,
    crew_delta_credits,escrow_delta_credits,external_delta_credits,
    loan_asset_delta_credits,deposit_liability_delta_credits,
    treasury_result_delta_credits,
    credits_created,credits_destroyed,occurred_at,metadata
  )
  VALUES (
    NEW.system_x,NEW.system_y,NEW.system_z,'p2p_fill_settlement','bank',
    NULL,NULL,0,NEW.gross_credits,
    NEW.commission_credits,
    NEW.seller_net_credits+v_refund,
    0,-v_reserved,0,
    0,0,NEW.commission_credits,
    0,0,NEW.created_at,
    jsonb_build_object(
      'p2p_fill_id',NEW.id,
      'buy_order_id',NEW.buy_order_id,
      'sell_order_id',NEW.sell_order_id,
      'buyer_player_id',NEW.buyer_player_id,
      'seller_player_id',NEW.seller_player_id,
      'quantity',NEW.quantity,
      'gross_credits',NEW.gross_credits,
      'reserved_credits',v_reserved,
      'price_improvement_refund',v_refund,
      'commission_credits',NEW.commission_credits,
      'seller_net_credits',NEW.seller_net_credits
    )
  )
  ON CONFLICT DO NOTHING;

  RETURN NEW;
END;
$function$;

CREATE UNIQUE INDEX IF NOT EXISTS system_credit_supply_ledger_p2p_fill_uidx
  ON private.system_credit_supply_ledger ((metadata->>'p2p_fill_id'))
  WHERE channel='bank' AND event_type='p2p_fill_settlement'
  AND metadata ? 'p2p_fill_id';

DROP TRIGGER IF EXISTS p2p_market_fills_record_system_credit_flow
  ON public.p2p_market_fills;
CREATE TRIGGER p2p_market_fills_record_system_credit_flow
AFTER INSERT ON public.p2p_market_fills
FOR EACH ROW
EXECUTE FUNCTION private.record_p2p_fill_system_credit_flow();
