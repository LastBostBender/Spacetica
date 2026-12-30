ALTER TABLE public.bank_transactions
  DROP CONSTRAINT bank_transactions_event_type_check;

ALTER TABLE public.bank_transactions
  ADD CONSTRAINT bank_transactions_event_type_check
  CHECK (
    event_type = ANY (
      ARRAY[
        'deposit',
        'withdrawal',
        'loan_disbursement',
        'loan_repayment',
        'deposit_interest_accrued',
        'loan_interest_paid',
        'loan_interest_accrued',
        'market_spread_income',
        'workshop_spread_income',
        'market_purchase_from_player',
        'fine_income',
        'mission_reward',
        'carrier_ticket_purchase',
        'carrier_ticket_refund',
        'admin_credit_grant'
      ]::text[]
    )
  );
