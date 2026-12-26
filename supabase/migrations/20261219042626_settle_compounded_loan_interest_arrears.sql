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
    SET interest_charged_credits = COALESCE(l.interest_charged_credits, 0)
      + CASE
          WHEN NEW.event_type = 'loan_interest_paid'
            AND NEW.metadata ? 'new_interest_credits'
            THEN COALESCE(
              NULLIF(NEW.metadata->>'new_interest_credits', '')::numeric,
              NEW.amount_credits
            )
          ELSE NEW.amount_credits
        END
    WHERE l.id = NEW.loan_id;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.process_bank_loan_interest(p_as_of timestamptz DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  tick timestamptz := COALESCE(p_as_of, clock_timestamp());
  cfg private.bank_configuration%ROWTYPE;
  ref record;
  loan_row public.bank_loans%ROWTYPE;
  ship_row public.ships%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  charge numeric;
  previously_accrued numeric;
  interest_due numeric;
  events integer := 0;
  period_at timestamptz;
BEGIN
  SELECT * INTO cfg
  FROM private.bank_configuration
  WHERE singleton = true;

  FOR ref IN
    SELECT l.id, l.ship_id, l.system_x, l.system_y, l.system_z
    FROM public.bank_loans AS l
    WHERE l.status = 'active'
      AND l.next_interest_at <= tick
    ORDER BY l.next_interest_at, l.id
    LIMIT 500
  LOOP
    SELECT * INTO t
    FROM public.bank_treasuries
    WHERE system_x = ref.system_x
      AND system_y = ref.system_y
      AND system_z = ref.system_z
    FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    SELECT * INTO ship_row
    FROM public.ships
    WHERE id = ref.ship_id
    FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    SELECT * INTO loan_row
    FROM public.bank_loans
    WHERE id = ref.id
      AND status = 'active'
    FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    WHILE loan_row.next_interest_at <= tick LOOP
      charge := greatest(
        1,
        round(
          (loan_row.principal_outstanding_credits + loan_row.interest_outstanding_credits)
          * t.loan_interest_rate_percent / 100
        )
      );
      period_at := loan_row.next_interest_at;
      previously_accrued := COALESCE(loan_row.interest_outstanding_credits, 0);
      interest_due := previously_accrued + charge;

      IF ship_row.credits::numeric >= interest_due THEN
        ship_row.credits := ship_row.credits - interest_due::bigint;
        t.treasury_credits := t.treasury_credits + interest_due::bigint;
        loan_row.interest_outstanding_credits := 0;

        INSERT INTO public.bank_transactions(
          system_x, system_y, system_z, player_id, ship_id, event_type, amount_credits,
          treasury_delta_credits, ship_delta_credits, loan_id, metadata
        ) VALUES (
          ref.system_x, ref.system_y, ref.system_z, loan_row.player_id, ship_row.id,
          'loan_interest_paid', interest_due, interest_due, -interest_due, loan_row.id,
          jsonb_build_object(
            'period_at', period_at,
            'new_interest_credits', charge,
            'previously_accrued_credits', previously_accrued
          )
        );
      ELSE
        loan_row.interest_outstanding_credits := interest_due;

        INSERT INTO public.bank_transactions(
          system_x, system_y, system_z, player_id, ship_id, event_type, amount_credits,
          treasury_delta_credits, ship_delta_credits, loan_id, metadata
        ) VALUES (
          ref.system_x, ref.system_y, ref.system_z, loan_row.player_id, ship_row.id,
          'loan_interest_accrued', charge, 0, 0, loan_row.id,
          jsonb_build_object('period_at', period_at)
        );
      END IF;

      loan_row.next_interest_at := loan_row.next_interest_at
        + make_interval(hours => cfg.interest_period_hours);
      events := events + 1;
    END LOOP;

    UPDATE public.ships
    SET credits = ship_row.credits
    WHERE id = ship_row.id;

    UPDATE public.bank_treasuries
    SET treasury_credits = t.treasury_credits,
        updated_at = tick
    WHERE system_x = t.system_x
      AND system_y = t.system_y
      AND system_z = t.system_z;

    UPDATE public.bank_loans
    SET interest_outstanding_credits = loan_row.interest_outstanding_credits,
        next_interest_at = loan_row.next_interest_at
    WHERE id = loan_row.id;
  END LOOP;

  RETURN events;
END;
$function$;

REVOKE ALL ON FUNCTION private.accumulate_bank_loan_interest() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.process_bank_loan_interest(timestamptz) FROM PUBLIC, anon, authenticated;
