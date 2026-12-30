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
    COALESCE(sum(CASE
      WHEN b.event_type NOT IN ('market_spread_income', 'market_purchase_from_player')
        THEN b.ship_delta_credits ELSE 0 END), 0)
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
    SELECT candidate_tx.id
    FROM public.bank_transactions AS candidate_tx
    WHERE candidate_tx.player_id IS NOT DISTINCT FROM NEW.player_id
    ORDER BY candidate_tx.created_at DESC, candidate_tx.id DESC
    OFFSET 50
  );

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.enforce_bank_transaction_retention() FROM PUBLIC, anon, authenticated;
