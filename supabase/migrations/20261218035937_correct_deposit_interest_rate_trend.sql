CREATE OR REPLACE FUNCTION private.process_bank_weekly_snapshots(
  p_as_of timestamp with time zone DEFAULT NULL::timestamp with time zone
) RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  tick timestamptz := COALESCE(p_as_of,clock_timestamp());
  cfg private.bank_configuration%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  ratio numeric(24,12);
  deposit_rate numeric(7,3);
  loan_rate numeric(7,3);
  direction text;
  deposit_direction text;
  loan_direction text;
  done integer := 0;
  current_value bigint;
  previous_value bigint;
BEGIN
  SELECT * INTO cfg
  FROM private.bank_configuration
  WHERE singleton=true;

  FOR t IN
    SELECT *
    FROM public.bank_treasuries
    WHERE next_weekly_snapshot_at<=tick
    ORDER BY next_weekly_snapshot_at,system_x,system_y,system_z
    FOR UPDATE SKIP LOCKED
  LOOP
    current_value:=t.treasury_credits;
    previous_value:=t.weekly_reference_credits;
    ratio:=NULL;

    IF current_value=previous_value THEN
      direction:='stable';
      loan_rate:=cfg.loan_base_interest_percent;
    ELSIF current_value>previous_value THEN
      direction:='growth';
      loan_rate:=cfg.loan_min_interest_percent;
    ELSE
      direction:='decline';
      loan_rate:=cfg.loan_max_interest_percent;
    END IF;

    IF current_value=0 AND previous_value=0 THEN
      deposit_rate:=cfg.deposit_initial_interest_percent;
      loan_rate:=cfg.loan_base_interest_percent;
    ELSIF current_value=0 THEN
      deposit_rate:=0.001;
      loan_rate:=cfg.loan_max_interest_percent;
    ELSIF previous_value=0 THEN
      deposit_rate:=cfg.deposit_max_interest_percent;
      loan_rate:=cfg.loan_min_interest_percent;
    ELSE
      ratio:=greatest(current_value,previous_value)::numeric
        /least(current_value,previous_value)::numeric;

      IF current_value>previous_value THEN
        deposit_rate:=least(
          cfg.deposit_max_interest_percent,
          greatest(0.001,cfg.deposit_initial_interest_percent*ratio)
        );
        loan_rate:=greatest(
          cfg.loan_min_interest_percent,
          least(
            cfg.loan_max_interest_percent,
            cfg.loan_base_interest_percent-ratio
          )
        );
      ELSIF current_value<previous_value THEN
        deposit_rate:=greatest(
          0.001,
          cfg.deposit_initial_interest_percent/ratio
        );
        loan_rate:=greatest(
          cfg.loan_min_interest_percent,
          least(
            cfg.loan_max_interest_percent,
            cfg.loan_base_interest_percent+ratio
          )
        );
      ELSE
        deposit_rate:=cfg.deposit_initial_interest_percent;
        loan_rate:=cfg.loan_base_interest_percent;
      END IF;
    END IF;

    deposit_direction:=CASE
      WHEN deposit_rate>t.deposit_interest_rate_percent THEN 'up'
      WHEN deposit_rate<t.deposit_interest_rate_percent THEN 'down'
      ELSE 'stable'
    END;
    loan_direction:=CASE
      WHEN loan_rate>t.loan_interest_rate_percent THEN 'up'
      WHEN loan_rate<t.loan_interest_rate_percent THEN 'down'
      ELSE 'stable'
    END;

    UPDATE public.bank_treasuries SET
      weekly_reference_credits=current_value,
      last_weekly_snapshot_at=tick,
      next_weekly_snapshot_at=tick+make_interval(days=>cfg.weekly_indicator_days),
      weekly_comparison_ready=true,
      previous_deposit_interest_rate_percent=t.deposit_interest_rate_percent,
      previous_loan_interest_rate_percent=t.loan_interest_rate_percent,
      deposit_interest_rate_percent=greatest(0.001,deposit_rate),
      loan_interest_rate_percent=loan_rate,
      deposit_rate_direction=deposit_direction,
      loan_rate_direction=loan_direction,
      last_weekly_ratio=ratio,
      last_weekly_direction=direction,
      updated_at=tick
    WHERE system_x=t.system_x
      AND system_y=t.system_y
      AND system_z=t.system_z;

    done:=done+1;
  END LOOP;

  RETURN done;
END;
$function$;

-- Recalculate published deposit rates from the latest weekly comparison.
-- Stable treasuries retain the configured 2% reference; growth scales it up;
-- decline scales it down. Loan rates are unchanged by this one-time correction.
WITH desired_rates AS (
  SELECT
    t.ctid AS row_id,
    CASE
      WHEN NOT t.weekly_comparison_ready THEN t.deposit_interest_rate_percent
      WHEN t.last_weekly_direction='stable' THEN c.deposit_initial_interest_percent
      WHEN t.last_weekly_direction='growth'
        AND t.last_weekly_ratio IS NOT NULL
        THEN least(
          c.deposit_max_interest_percent,
          greatest(0.001,c.deposit_initial_interest_percent*t.last_weekly_ratio)
        )
      WHEN t.last_weekly_direction='growth'
        THEN c.deposit_max_interest_percent
      WHEN t.last_weekly_direction='decline'
        AND t.last_weekly_ratio IS NOT NULL
        THEN greatest(0.001,c.deposit_initial_interest_percent/t.last_weekly_ratio)
      WHEN t.last_weekly_direction='decline' THEN 0.001
      ELSE t.deposit_interest_rate_percent
    END AS rate
  FROM public.bank_treasuries AS t
  CROSS JOIN private.bank_configuration AS c
  WHERE c.singleton=true
)
UPDATE public.bank_treasuries AS t
SET
  deposit_interest_rate_percent=d.rate,
  deposit_rate_direction=CASE
    WHEN d.rate>t.previous_deposit_interest_rate_percent THEN 'up'
    WHEN d.rate<t.previous_deposit_interest_rate_percent THEN 'down'
    ELSE 'stable'
  END,
  updated_at=clock_timestamp()
FROM desired_rates AS d
WHERE t.ctid=d.row_id
  AND t.weekly_comparison_ready;
