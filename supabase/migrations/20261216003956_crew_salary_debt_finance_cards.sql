-- Individual salary debt cards and targeted salary payments in Finance.
-- Flight payroll remains progressive: a full 180-second cycle is charged during
-- flight; the final partial cycle is paid at landing and rounded to whole credits.
-- No flight-time remainder is carried into a later trip.

CREATE OR REPLACE FUNCTION public.get_crew_salary_debts()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  docked boolean := false;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT NOT (
    s.space_x IS NOT NULL
    OR s.space_y IS NOT NULL
    OR s.local_zone_side IS NOT NULL
    OR s.local_zone_coordinate IS NOT NULL
    OR s.local_zone_trip_id IS NOT NULL
    OR EXISTS (
      SELECT 1 FROM public.ship_planetary_travels AS t
      WHERE t.ship_id = s.id AND t.completed_at IS NULL
    )
    OR EXISTS (
      SELECT 1 FROM public.ship_interplanetary_travels AS t
      WHERE t.ship_id = s.id AND t.completed_at IS NULL
    )
  )
  INTO docked
  FROM public.ships AS s
  WHERE s.player_id = uid
  ORDER BY s.created_at DESC
  LIMIT 1;

  RETURN jsonb_build_object(
    'is_docked', COALESCE(docked, false),
    'debts',
    COALESCE(
      (
        SELECT jsonb_agg(
          jsonb_build_object(
            'crew_member_id', m.id,
            'personal_name', m.personal_name,
            'salary_arrears_credits', m.salary_arrears_credits
          )
          ORDER BY m.hired_at, m.id
        )
        FROM public.crew_members AS m
        WHERE m.owner_player_id = uid
          AND m.salary_arrears_credits > 0
      ),
      '[]'::jsonb
    )
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.settle_crew_member_salary(p_crew_member_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_row public.ships%ROWTYPE;
  member_row record;
  ledger_row record;
  paid_credits bigint := 0;
  remaining_for_member bigint := 0;
  ledger_remaining bigint;
  ledger_payment bigint;
  salary_debt_remaining bigint := 0;
  settled_at timestamptz := clock_timestamp();
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.* INTO ship_row
  FROM public.ships AS s
  WHERE s.player_id = uid
  ORDER BY s.created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF ship_row.space_x IS NOT NULL
     OR ship_row.space_y IS NOT NULL
     OR ship_row.local_zone_side IS NOT NULL
     OR ship_row.local_zone_coordinate IS NOT NULL
     OR ship_row.local_zone_trip_id IS NOT NULL
     OR EXISTS (
       SELECT 1 FROM public.ship_planetary_travels AS t
       WHERE t.ship_id = ship_row.id AND t.completed_at IS NULL
     )
     OR EXISTS (
       SELECT 1 FROM public.ship_interplanetary_travels AS t
       WHERE t.ship_id = ship_row.id AND t.completed_at IS NULL
     ) THEN
    RAISE EXCEPTION 'CREW_PAYROLL_SETTLEMENT_ONLY_WHILE_DOCKED'
      USING ERRCODE = '55000';
  END IF;

  SELECT m.id, m.personal_name, m.salary_arrears_credits INTO member_row
  FROM public.crew_members AS m
  WHERE m.id = p_crew_member_id
    AND m.owner_player_id = uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CREW_MEMBER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  paid_credits := LEAST(
    GREATEST(0, ship_row.credits)::bigint,
    GREATEST(0, member_row.salary_arrears_credits)::bigint
  );

  IF paid_credits > 0 THEN
    UPDATE public.ships AS s
    SET credits = s.credits - paid_credits
    WHERE s.id = ship_row.id
      AND s.credits >= paid_credits
    RETURNING s.* INTO ship_row;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '22023';
    END IF;

    UPDATE public.crew_members AS m
    SET personal_credits = m.personal_credits + paid_credits,
        salary_arrears_credits = m.salary_arrears_credits - paid_credits
    WHERE m.id = member_row.id
    RETURNING m.salary_arrears_credits INTO salary_debt_remaining;

    remaining_for_member := paid_credits;

    FOR ledger_row IN
      SELECT l.id, l.amount_credits, l.paid_amount_credits
      FROM private.crew_payroll_ledger AS l
      WHERE l.crew_member_id = member_row.id
        AND l.paid_at IS NULL
        AND l.paid_amount_credits < l.amount_credits
      ORDER BY l.id
      FOR UPDATE
    LOOP
      EXIT WHEN remaining_for_member <= 0;
      ledger_remaining := ledger_row.amount_credits - ledger_row.paid_amount_credits;
      ledger_payment := LEAST(remaining_for_member, ledger_remaining);

      UPDATE private.crew_payroll_ledger AS l
      SET paid_amount_credits = l.paid_amount_credits + ledger_payment,
          paid_at = CASE
            WHEN l.paid_amount_credits + ledger_payment >= l.amount_credits
            THEN settled_at
            ELSE NULL
          END
      WHERE l.id = ledger_row.id;

      remaining_for_member := remaining_for_member - ledger_payment;
    END LOOP;

    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id, event_type,
      amount_credits, treasury_delta_credits, ship_delta_credits,
      metadata, created_at
    )
    VALUES (
      ship_row.x, ship_row.y, ship_row.z, uid, ship_row.id, 'crew_payroll',
      paid_credits, 0, -paid_credits,
      jsonb_build_object(
        'crew_members_paid', 1,
        'crew_payments', jsonb_build_array(
          jsonb_build_object(
            'crew_member_id', member_row.id,
            'crew_name', member_row.personal_name,
            'amount_credits', paid_credits
          )
        ),
        'settlement', 'individual_salary_debt'
      ),
      settled_at
    );
  ELSE
    salary_debt_remaining := member_row.salary_arrears_credits;
  END IF;

  RETURN jsonb_build_object(
    'crew_member_id', member_row.id,
    'personal_name', member_row.personal_name,
    'paid_credits', paid_credits,
    'salary_arrears_credits', COALESCE(salary_debt_remaining, 0),
    'credits', ship_row.credits
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_crew_salary_debts() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_crew_salary_debts() TO authenticated;
REVOKE ALL ON FUNCTION public.settle_crew_member_salary(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.settle_crew_member_salary(uuid) TO authenticated;
