-- Crew economy: system recruitment revenue, per-member wallets and flight payroll.
ALTER TABLE private.crew_recruitment_config
  ADD COLUMN IF NOT EXISTS hiring_costs_by_level jsonb NOT NULL
    DEFAULT '{"1":20000,"2":30000,"3":45000,"4":65000,"5":90000}'::jsonb,
  ADD COLUMN IF NOT EXISTS salary_by_level jsonb NOT NULL
    DEFAULT '{"1":400,"2":600,"3":900,"4":1300,"5":1800}'::jsonb,
  ADD COLUMN IF NOT EXISTS flight_unit_seconds integer NOT NULL DEFAULT 180
    CHECK (flight_unit_seconds BETWEEN 1 AND 86400),
  ADD COLUMN IF NOT EXISTS starting_allowance_credits bigint NOT NULL DEFAULT 50000
    CHECK (starting_allowance_credits >= 0);

UPDATE private.crew_recruitment_config
SET hiring_costs_by_level = '{"1":20000,"2":30000,"3":45000,"4":65000,"5":90000}'::jsonb,
    salary_by_level = '{"1":400,"2":600,"3":900,"4":1300,"5":1800}'::jsonb,
    flight_unit_seconds = 180,
    starting_allowance_credits = 50000
WHERE singleton = true;

ALTER TABLE public.crew_members
  ADD COLUMN IF NOT EXISTS personal_credits bigint NOT NULL DEFAULT 0
    CHECK (personal_credits >= 0),
  ADD COLUMN IF NOT EXISTS career_earnings_credits bigint NOT NULL DEFAULT 0
    CHECK (career_earnings_credits >= 0),
  ADD COLUMN IF NOT EXISTS salary_arrears_credits bigint NOT NULL DEFAULT 0
    CHECK (salary_arrears_credits >= 0);

ALTER TABLE public.ships
  ADD COLUMN IF NOT EXISTS starting_allowance_granted_at timestamptz;

ALTER TABLE public.ship_planetary_travels
  ADD COLUMN IF NOT EXISTS payroll_accounted_until timestamptz NOT NULL DEFAULT clock_timestamp();

ALTER TABLE public.ship_interplanetary_travels
  ADD COLUMN IF NOT EXISTS payroll_accounted_until timestamptz NOT NULL DEFAULT clock_timestamp();

ALTER TABLE public.bank_transactions
  DROP CONSTRAINT IF EXISTS bank_transactions_event_type_check;

ALTER TABLE public.bank_transactions
  ADD CONSTRAINT bank_transactions_event_type_check
  CHECK (event_type = ANY (ARRAY[
    'deposit','withdrawal','loan_disbursement','loan_repayment',
    'deposit_interest_accrued','loan_interest_paid','loan_interest_accrued',
    'market_spread_income','workshop_spread_income','market_purchase_from_player',
    'fine_income','mission_reward','carrier_ticket_purchase','carrier_ticket_refund',
    'admin_credit_grant','crew_hiring','crew_payroll','starting_allowance'
  ]::text[]));

CREATE TABLE IF NOT EXISTS private.crew_payroll_ledger (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  crew_member_id uuid NOT NULL REFERENCES public.crew_members(id) ON DELETE CASCADE,
  owner_player_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  travel_type text NOT NULL CHECK (travel_type IN ('planetary','interplanetary')),
  travel_id uuid NOT NULL,
  period_start timestamptz NOT NULL,
  period_end timestamptz NOT NULL,
  salary_rate_credits bigint NOT NULL CHECK (salary_rate_credits >= 0),
  amount_credits bigint NOT NULL CHECK (amount_credits > 0),
  paid_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (period_end > period_start),
  UNIQUE (crew_member_id,travel_type,travel_id,period_start,period_end)
);

CREATE INDEX IF NOT EXISTS crew_payroll_ledger_owner_unpaid_idx
  ON private.crew_payroll_ledger(owner_player_id,created_at)
  WHERE paid_at IS NULL;

ALTER TABLE private.crew_payroll_ledger ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.crew_payroll_ledger FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.crew_hiring_price_for_level(p_level smallint)
RETURNS bigint
LANGUAGE sql
STABLE
SET search_path = ''
AS $function$
  SELECT COALESCE(
    (c.hiring_costs_by_level ->> p_level::text)::bigint,
    0
  )
  FROM private.crew_recruitment_config AS c
  WHERE c.singleton = true;
$function$;

CREATE OR REPLACE FUNCTION private.crew_salary_per_flight_unit(p_level smallint)
RETURNS bigint
LANGUAGE sql
STABLE
SET search_path = ''
AS $function$
  SELECT COALESCE(
    (c.salary_by_level ->> LEAST(5,GREATEST(1,p_level))::text)::bigint,
    0
  )
  FROM private.crew_recruitment_config AS c
  WHERE c.singleton = true;
$function$;

CREATE OR REPLACE FUNCTION private.apply_crew_hiring_price()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.level IS NOT NULL THEN
    NEW.hiring_cost_credits := private.crew_hiring_price_for_level(NEW.level);
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS recruitment_agency_slots_apply_hiring_price
  ON public.recruitment_agency_slots;
CREATE TRIGGER recruitment_agency_slots_apply_hiring_price
BEFORE INSERT OR UPDATE OF level, hiring_cost_credits
ON public.recruitment_agency_slots
FOR EACH ROW
EXECUTE FUNCTION private.apply_crew_hiring_price();

UPDATE public.recruitment_agency_slots
SET hiring_cost_credits = private.crew_hiring_price_for_level(level)
WHERE candidate_id IS NOT NULL AND level IS NOT NULL;

CREATE OR REPLACE FUNCTION private.process_payroll_before_crew_roster_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF TG_OP='INSERT' THEN
    PERFORM private.process_crew_payroll_ticks(NEW.owner_player_id);
  ELSIF TG_OP='UPDATE'
    AND (
      OLD.status IS DISTINCT FROM NEW.status
      OR OLD.assigned_ship_id IS DISTINCT FROM NEW.assigned_ship_id
    ) THEN
    PERFORM private.process_crew_payroll_ticks(OLD.owner_player_id);
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS crew_members_process_payroll_before_roster_change
  ON public.crew_members;
CREATE TRIGGER crew_members_process_payroll_before_roster_change
BEFORE INSERT OR UPDATE OF status,assigned_ship_id
ON public.crew_members
FOR EACH ROW
EXECUTE FUNCTION private.process_payroll_before_crew_roster_change();

CREATE OR REPLACE FUNCTION private.record_crew_hiring_treasury()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  ship_id_value uuid;
BEGIN
  IF NEW.hiring_cost_credits <= 0 THEN
    RETURN NEW;
  END IF;

  SELECT s.id INTO ship_id_value
  FROM public.ships AS s
  WHERE s.player_id = NEW.owner_player_id
  ORDER BY s.created_at DESC
  LIMIT 1;

  IF ship_id_value IS NULL THEN
    RAISE EXCEPTION 'CREW_HIRING_SHIP_NOT_FOUND' USING ERRCODE='23503';
  END IF;

  UPDATE public.bank_treasuries AS t
  SET treasury_credits = t.treasury_credits + NEW.hiring_cost_credits,
      updated_at = clock_timestamp()
  WHERE t.system_x = NEW.hired_system_x
    AND t.system_y = NEW.hired_system_y
    AND t.system_z = NEW.hired_system_z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CREW_HIRING_SYSTEM_TREASURY_NOT_FOUND' USING ERRCODE='23503';
  END IF;

  INSERT INTO public.bank_transactions(
    system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
    treasury_delta_credits,ship_delta_credits,metadata,created_at
  )
  VALUES(
    NEW.hired_system_x,NEW.hired_system_y,NEW.hired_system_z,
    NEW.owner_player_id,ship_id_value,'crew_hiring',NEW.hiring_cost_credits,
    NEW.hiring_cost_credits,-NEW.hiring_cost_credits,
    jsonb_build_object(
      'crew_member_id',NEW.id,
      'crew_name',NEW.personal_name,
      'crew_level',NEW.level,
      'class_code',NEW.class_code
    ),
    NEW.hired_at
  );

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS crew_members_record_hiring_treasury ON public.crew_members;
CREATE TRIGGER crew_members_record_hiring_treasury
AFTER INSERT ON public.crew_members
FOR EACH ROW
EXECUTE FUNCTION private.record_crew_hiring_treasury();

-- Reconcile historical recruitment fees that the previous hire RPC debited
-- without crediting the system treasury or writing a bank event.
UPDATE public.bank_treasuries AS t
SET treasury_credits = t.treasury_credits + legacy.total_credits,
    updated_at = clock_timestamp()
FROM (
  SELECT c.hired_system_x,c.hired_system_y,c.hired_system_z,
         sum(c.hiring_cost_credits)::bigint AS total_credits
  FROM public.crew_members AS c
  WHERE c.hiring_cost_credits > 0
    AND NOT EXISTS (
      SELECT 1 FROM public.bank_transactions AS b
      WHERE b.event_type='crew_hiring'
        AND b.metadata->>'crew_member_id'=c.id::text
    )
  GROUP BY c.hired_system_x,c.hired_system_y,c.hired_system_z
) AS legacy
WHERE t.system_x=legacy.hired_system_x
  AND t.system_y=legacy.hired_system_y
  AND t.system_z=legacy.hired_system_z;

INSERT INTO public.bank_transactions(
  system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
  treasury_delta_credits,ship_delta_credits,metadata,created_at
)
SELECT
  c.hired_system_x,c.hired_system_y,c.hired_system_z,
  c.owner_player_id,s.id,'crew_hiring',c.hiring_cost_credits,
  c.hiring_cost_credits,-c.hiring_cost_credits,
  jsonb_build_object(
    'crew_member_id',c.id,
    'crew_name',c.personal_name,
    'crew_level',c.level,
    'class_code',c.class_code,
    'legacy_reconciliation',true
  ),
  c.hired_at
FROM public.crew_members AS c
JOIN public.ships AS s ON s.player_id=c.owner_player_id
WHERE c.hiring_cost_credits > 0
  AND NOT EXISTS (
    SELECT 1 FROM public.bank_transactions AS b
    WHERE b.event_type='crew_hiring'
      AND b.metadata->>'crew_member_id'=c.id::text
  );

CREATE OR REPLACE FUNCTION private.apply_ship_starting_allowance_before_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  allowance bigint;
BEGIN
  IF NEW.starting_allowance_granted_at IS NOT NULL THEN
    RETURN NEW;
  END IF;

  SELECT c.starting_allowance_credits INTO allowance
  FROM private.crew_recruitment_config AS c
  WHERE c.singleton=true;

  allowance := COALESCE(allowance,50000);
  NEW.credits := NEW.credits + allowance;
  NEW.starting_allowance_granted_at := clock_timestamp();
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.record_ship_starting_allowance_after_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  allowance bigint;
BEGIN
  SELECT c.starting_allowance_credits INTO allowance
  FROM private.crew_recruitment_config AS c
  WHERE c.singleton=true;

  allowance := COALESCE(allowance,50000);
  IF allowance > 0 THEN
    INSERT INTO public.bank_transactions(
      system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
      treasury_delta_credits,ship_delta_credits,metadata,created_at
    )
    VALUES(
      NEW.x,NEW.y,NEW.z,NEW.player_id,NEW.id,'starting_allowance',allowance,
      0,allowance,
      jsonb_build_object('reason','initial_ship_allowance'),
      COALESCE(NEW.starting_allowance_granted_at,clock_timestamp())
    );
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS ships_apply_starting_allowance_before_insert ON public.ships;
CREATE TRIGGER ships_apply_starting_allowance_before_insert
BEFORE INSERT ON public.ships
FOR EACH ROW
EXECUTE FUNCTION private.apply_ship_starting_allowance_before_insert();

DROP TRIGGER IF EXISTS ships_record_starting_allowance_after_insert ON public.ships;
CREATE TRIGGER ships_record_starting_allowance_after_insert
AFTER INSERT ON public.ships
FOR EACH ROW
EXECUTE FUNCTION private.record_ship_starting_allowance_after_insert();

-- One-time onboarding allowance for accounts created before this economy existed.
DO $block$
DECLARE
  allowance bigint;
BEGIN
  SELECT starting_allowance_credits INTO allowance
  FROM private.crew_recruitment_config
  WHERE singleton=true;
  allowance := COALESCE(allowance,50000);

  WITH granted AS (
    UPDATE public.ships AS s
    SET credits=s.credits+allowance,
        starting_allowance_granted_at=clock_timestamp()
    WHERE s.starting_allowance_granted_at IS NULL
    RETURNING s.id,s.player_id,s.x,s.y,s.z,s.starting_allowance_granted_at
  )
  INSERT INTO public.bank_transactions(
    system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
    treasury_delta_credits,ship_delta_credits,metadata,created_at
  )
  SELECT g.x,g.y,g.z,g.player_id,g.id,'starting_allowance',allowance,
    0,allowance,jsonb_build_object('reason','one_time_existing_player_allowance'),
    g.starting_allowance_granted_at
  FROM granted AS g
  WHERE allowance > 0;
END;
$block$;

CREATE OR REPLACE FUNCTION private.settle_crew_payroll_arrears(p_ship_id uuid)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  ship_row public.ships%ROWTYPE;
  amount_due bigint;
  new_credits bigint;
  crew_due_count integer;
  settled_at timestamptz := clock_timestamp();
BEGIN
  SELECT s.* INTO ship_row
  FROM public.ships AS s
  WHERE s.id=p_ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT COALESCE(sum(c.salary_arrears_credits),0)::bigint,
         count(*) FILTER (WHERE c.salary_arrears_credits>0)::integer
  INTO amount_due,crew_due_count
  FROM public.crew_members AS c
  WHERE c.owner_player_id=ship_row.player_id;

  IF amount_due <= 0 OR ship_row.credits < amount_due THEN
    RETURN 0;
  END IF;

  UPDATE public.ships AS s
  SET credits=s.credits-amount_due
  WHERE s.id=ship_row.id AND s.credits>=amount_due
  RETURNING s.credits INTO new_credits;

  IF NOT FOUND THEN
    RETURN 0;
  END IF;

  UPDATE public.crew_members AS c
  SET personal_credits=c.personal_credits+c.salary_arrears_credits,
      salary_arrears_credits=0
  WHERE c.owner_player_id=ship_row.player_id
    AND c.salary_arrears_credits>0;

  UPDATE private.crew_payroll_ledger AS l
  SET paid_at=settled_at
  WHERE l.owner_player_id=ship_row.player_id
    AND l.paid_at IS NULL;

  INSERT INTO public.bank_transactions(
    system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
    treasury_delta_credits,ship_delta_credits,metadata,created_at
  )
  VALUES(
    ship_row.x,ship_row.y,ship_row.z,ship_row.player_id,ship_row.id,
    'crew_payroll',amount_due,0,-amount_due,
    jsonb_build_object(
      'crew_members_paid',crew_due_count,
      'settlement','earned_salary_to_personal_wallet'
    ),
    settled_at
  );

  RETURN amount_due;
END;
$function$;

CREATE OR REPLACE FUNCTION private.accrue_crew_payroll_for_trip(
  p_ship_id uuid,
  p_trip_id uuid,
  p_travel_type text,
  p_period_start timestamptz,
  p_period_end timestamptz
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  member_row record;
  unit_seconds integer;
  elapsed_seconds numeric;
  salary_rate bigint;
  earned_credits bigint;
  ledger_id bigint;
  inserted_count integer := 0;
BEGIN
  elapsed_seconds := GREATEST(
    0,EXTRACT(EPOCH FROM (p_period_end-p_period_start))::numeric
  );
  IF elapsed_seconds <= 0 THEN
    RETURN 0;
  END IF;

  SELECT c.flight_unit_seconds INTO unit_seconds
  FROM private.crew_recruitment_config AS c
  WHERE c.singleton=true;
  unit_seconds := GREATEST(1,COALESCE(unit_seconds,180));

  FOR member_row IN
    SELECT m.id,m.owner_player_id,m.level
    FROM public.crew_members AS m
    WHERE m.assigned_ship_id=p_ship_id
      AND m.status='onboard'
    ORDER BY m.id
  LOOP
    salary_rate := private.crew_salary_per_flight_unit(member_row.level);
    earned_credits := round(
      salary_rate::numeric*elapsed_seconds/unit_seconds
    )::bigint;

    IF earned_credits <= 0 THEN
      CONTINUE;
    END IF;

    ledger_id := NULL;
    INSERT INTO private.crew_payroll_ledger(
      crew_member_id,owner_player_id,ship_id,travel_type,travel_id,
      period_start,period_end,salary_rate_credits,amount_credits
    )
    VALUES(
      member_row.id,member_row.owner_player_id,p_ship_id,p_travel_type,p_trip_id,
      p_period_start,p_period_end,salary_rate,earned_credits
    )
    ON CONFLICT (crew_member_id,travel_type,travel_id,period_start,period_end)
    DO NOTHING
    RETURNING id INTO ledger_id;

    IF ledger_id IS NOT NULL THEN
      UPDATE public.crew_members AS m
      SET career_earnings_credits=m.career_earnings_credits+earned_credits,
          salary_arrears_credits=m.salary_arrears_credits+earned_credits
      WHERE m.id=member_row.id;
      inserted_count := inserted_count+1;
    END IF;
  END LOOP;

  RETURN inserted_count;
END;
$function$;

CREATE OR REPLACE FUNCTION private.process_crew_payroll_ticks(p_player_id uuid DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  tick_time timestamptz := COALESCE(
    NULLIF(current_setting('spacetica.game_event_as_of',true),'')::timestamptz,
    clock_timestamp()
  );
  trip_row record;
  effective_until timestamptz;
  processed_count integer := 0;
BEGIN
  FOR trip_row IN
    SELECT t.id,t.ship_id,t.departed_at,t.arrives_at,t.completed_at,
           t.payroll_accounted_until,s.player_id
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.payroll_accounted_until <
      LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id=p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    effective_until := LEAST(
      tick_time,COALESCE(trip_row.completed_at,trip_row.arrives_at),trip_row.arrives_at
    );
    IF effective_until > trip_row.payroll_accounted_until THEN
      PERFORM private.accrue_crew_payroll_for_trip(
        trip_row.ship_id,trip_row.id,'planetary',
        trip_row.payroll_accounted_until,effective_until
      );

      UPDATE public.ship_planetary_travels AS t
      SET payroll_accounted_until=effective_until
      WHERE t.id=trip_row.id;

      PERFORM private.settle_crew_payroll_arrears(trip_row.ship_id);
      processed_count := processed_count+1;
    END IF;
  END LOOP;

  FOR trip_row IN
    SELECT t.id,t.ship_id,t.departed_at,t.arrives_at,t.completed_at,
           t.payroll_accounted_until,s.player_id
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.payroll_accounted_until <
      LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id=p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    effective_until := LEAST(
      tick_time,COALESCE(trip_row.completed_at,trip_row.arrives_at),trip_row.arrives_at
    );
    IF effective_until > trip_row.payroll_accounted_until THEN
      PERFORM private.accrue_crew_payroll_for_trip(
        trip_row.ship_id,trip_row.id,'interplanetary',
        trip_row.payroll_accounted_until,effective_until
      );

      UPDATE public.ship_interplanetary_travels AS t
      SET payroll_accounted_until=effective_until
      WHERE t.id=trip_row.id;

      PERFORM private.settle_crew_payroll_arrears(trip_row.ship_id);
      processed_count := processed_count+1;
    END IF;
  END LOOP;

  RETURN processed_count;
END;
$function$;

CREATE OR REPLACE FUNCTION private.prepare_crew_payroll_for_local_flight()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  ship_row public.ships%ROWTYPE;
  arrears bigint;
BEGIN
  SELECT s.* INTO ship_row
  FROM public.ships AS s
  WHERE s.id=NEW.ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  -- Finalize the previous trip's last partial unit before a new departure.
  PERFORM private.process_crew_payroll_ticks(ship_row.player_id);

  SELECT COALESCE(sum(m.salary_arrears_credits),0)::bigint
  INTO arrears
  FROM public.crew_members AS m
  WHERE m.owner_player_id=ship_row.player_id;

  IF arrears>ship_row.credits THEN
    RAISE EXCEPTION 'CREW_PAYROLL_ARREARS_BLOCK_DEPARTURE'
      USING ERRCODE='55000';
  END IF;

  IF arrears>0 THEN
    PERFORM private.settle_crew_payroll_arrears(ship_row.id);
  END IF;

  NEW.payroll_accounted_until := NEW.departed_at;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS ship_planetary_travels_prepare_crew_payroll
  ON public.ship_planetary_travels;
CREATE TRIGGER ship_planetary_travels_prepare_crew_payroll
BEFORE INSERT ON public.ship_planetary_travels
FOR EACH ROW
EXECUTE FUNCTION private.prepare_crew_payroll_for_local_flight();

DROP TRIGGER IF EXISTS ship_interplanetary_travels_prepare_crew_payroll
  ON public.ship_interplanetary_travels;
CREATE TRIGGER ship_interplanetary_travels_prepare_crew_payroll
BEFORE INSERT ON public.ship_interplanetary_travels
FOR EACH ROW
EXECUTE FUNCTION private.prepare_crew_payroll_for_local_flight();

CREATE OR REPLACE FUNCTION private.process_local_consumable_game_event(
  p_event_id bigint,
  p_event_type text,
  p_trip_id uuid,
  p_player_id uuid,
  p_scheduled_at timestamptz,
  p_travel_type text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  PERFORM set_config('spacetica.game_event_as_of',p_scheduled_at::text,true);
  PERFORM private.process_crew_payroll_ticks(p_player_id);
  PERFORM private.process_food_consumption_ticks(p_player_id);
  PERFORM private.process_water_consumption_ticks(p_player_id);
  PERFORM set_config('spacetica.game_event_as_of','',true);

  IF p_event_type='local_consumable_tick' THEN
    PERFORM private.schedule_local_consumables_event(p_trip_id,p_travel_type);
  ELSIF p_event_type='local_consumable_finalize' THEN
    UPDATE private.scheduled_game_events
    SET status='processed',
        attempt_count=attempt_count+1,
        last_attempt_at=clock_timestamp(),
        last_error=NULL,
        processed_at=clock_timestamp()
    WHERE id=p_event_id;
  ELSE
    RAISE EXCEPTION 'UNKNOWN_LOCAL_CONSUMABLE_EVENT_TYPE: %',p_event_type
      USING ERRCODE='22023';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION private.schedule_local_consumables_event(
  p_trip_id uuid,
  p_travel_type text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  trip_row record;
  effective_until timestamptz;
  next_event_at timestamptz;
  food_rate_per_second numeric;
  water_rate_per_second numeric;
  unit_seconds integer;
BEGIN
  IF p_travel_type='planetary' THEN
    SELECT
      t.id,t.arrives_at,t.completed_at,t.food_accounted_until,
      t.food_crew_count,t.food_consumption_multiplier,
      t.water_accounted_until,t.water_consumption_multiplier,
      t.payroll_accounted_until,
      s.player_id,s.id AS ship_id,s.food AS current_food,s.water AS current_water,
      EXISTS(
        SELECT 1 FROM public.crew_members AS m
        WHERE m.assigned_ship_id=s.id AND m.status='onboard'
      ) AS has_onboard_crew
    INTO trip_row
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.id=p_trip_id;
  ELSIF p_travel_type='interplanetary' THEN
    SELECT
      t.id,t.arrives_at,t.completed_at,t.food_accounted_until,
      t.food_crew_count,t.food_consumption_multiplier,
      t.water_accounted_until,t.water_consumption_multiplier,
      t.payroll_accounted_until,
      s.player_id,s.id AS ship_id,s.food AS current_food,s.water AS current_water,
      EXISTS(
        SELECT 1 FROM public.crew_members AS m
        WHERE m.assigned_ship_id=s.id AND m.status='onboard'
      ) AS has_onboard_crew
    INTO trip_row
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.id=p_trip_id;
  ELSE
    RAISE EXCEPTION 'INVALID_LOCAL_CONSUMABLE_TRAVEL_TYPE: %',p_travel_type
      USING ERRCODE='22023';
  END IF;

  IF NOT FOUND THEN
    UPDATE private.scheduled_game_events AS e
    SET status='processed',processed_at=clock_timestamp(),last_error=NULL
    WHERE e.event_type='local_consumable_tick'
      AND e.aggregate_id=p_trip_id
      AND e.status='pending';
    RETURN;
  END IF;

  effective_until := LEAST(
    COALESCE(trip_row.completed_at,trip_row.arrives_at),trip_row.arrives_at
  );

  IF trip_row.food_accounted_until>=effective_until
     AND trip_row.water_accounted_until>=effective_until
     AND (
       NOT trip_row.has_onboard_crew
       OR trip_row.payroll_accounted_until>=effective_until
     ) THEN
    UPDATE private.scheduled_game_events AS e
    SET status='processed',processed_at=clock_timestamp(),last_error=NULL
    WHERE e.event_type='local_consumable_tick'
      AND e.aggregate_id=p_trip_id
      AND e.status='pending';
    RETURN;
  END IF;

  IF trip_row.completed_at IS NOT NULL THEN
    next_event_at := clock_timestamp();
  ELSE
    next_event_at := trip_row.arrives_at;

    food_rate_per_second := (
      2::numeric*GREATEST(1,trip_row.food_crew_count)
      *GREATEST(0,trip_row.food_consumption_multiplier)
    )/60;
    water_rate_per_second := (
      2::numeric*GREATEST(1,trip_row.food_crew_count)
      *GREATEST(0,trip_row.water_consumption_multiplier)
    )/60;

    IF trip_row.current_food>0 AND food_rate_per_second>0 THEN
      next_event_at := LEAST(
        next_event_at,
        trip_row.food_accounted_until
          + make_interval(secs=>(trip_row.current_food/food_rate_per_second)::double precision)
      );
    END IF;

    IF trip_row.current_water>0 AND water_rate_per_second>0 THEN
      next_event_at := LEAST(
        next_event_at,
        trip_row.water_accounted_until
          + make_interval(secs=>(trip_row.current_water/water_rate_per_second)::double precision)
      );
    END IF;

    IF trip_row.has_onboard_crew
       AND trip_row.payroll_accounted_until<effective_until THEN
      SELECT c.flight_unit_seconds INTO unit_seconds
      FROM private.crew_recruitment_config AS c
      WHERE c.singleton=true;
      next_event_at := LEAST(
        next_event_at,
        trip_row.payroll_accounted_until
          + make_interval(secs=>GREATEST(1,COALESCE(unit_seconds,180)))
      );
    END IF;

    IF next_event_at<=clock_timestamp() THEN
      next_event_at := clock_timestamp()+interval '1 second';
    END IF;
  END IF;

  INSERT INTO private.scheduled_game_events AS existing_event(
    event_type,aggregate_id,player_id,scheduled_at,payload
  )
  VALUES(
    'local_consumable_tick',p_trip_id,trip_row.player_id,next_event_at,
    jsonb_build_object('travel_type',p_travel_type)
  )
  ON CONFLICT(event_type,aggregate_id)
  DO UPDATE SET
    player_id=EXCLUDED.player_id,
    scheduled_at=EXCLUDED.scheduled_at,
    payload=EXCLUDED.payload,
    status='pending',
    attempt_count=CASE WHEN existing_event.status='pending'
      THEN existing_event.attempt_count ELSE 0 END,
    failure_count=CASE WHEN existing_event.status='pending'
      THEN existing_event.failure_count ELSE 0 END,
    last_attempt_at=CASE WHEN existing_event.status='pending'
      THEN existing_event.last_attempt_at ELSE NULL END,
    last_error=CASE WHEN existing_event.status='pending'
      THEN existing_event.last_error ELSE NULL END,
    processed_at=NULL;
END;
$function$;

-- Bring already-running journeys into the payroll cadence without charging
-- any pre-activation time. Preserve earlier resource-depletion events.
WITH active_trips AS (
  SELECT
    t.id AS trip_id,t.ship_id,s.player_id,t.arrives_at,t.payroll_accounted_until,
    'planetary'::text AS travel_type
  FROM public.ship_planetary_travels AS t
  JOIN public.ships AS s ON s.id=t.ship_id
  WHERE t.completed_at IS NULL
    AND EXISTS(
      SELECT 1 FROM public.crew_members AS m
      WHERE m.assigned_ship_id=s.id AND m.status='onboard'
    )
  UNION ALL
  SELECT
    t.id AS trip_id,t.ship_id,s.player_id,t.arrives_at,t.payroll_accounted_until,
    'interplanetary'::text AS travel_type
  FROM public.ship_interplanetary_travels AS t
  JOIN public.ships AS s ON s.id=t.ship_id
  WHERE t.completed_at IS NULL
    AND EXISTS(
      SELECT 1 FROM public.crew_members AS m
      WHERE m.assigned_ship_id=s.id AND m.status='onboard'
    )
)
INSERT INTO private.scheduled_game_events AS existing_event(
  event_type,aggregate_id,player_id,scheduled_at,payload
)
SELECT
  'local_consumable_tick',
  active.trip_id,
  active.player_id,
  LEAST(
    active.arrives_at,
    active.payroll_accounted_until
      + make_interval(secs=>GREATEST(1,config.flight_unit_seconds))
  ),
  jsonb_build_object('travel_type',active.travel_type)
FROM active_trips AS active
CROSS JOIN private.crew_recruitment_config AS config
WHERE config.singleton=true
ON CONFLICT(event_type,aggregate_id)
DO UPDATE SET
  player_id=EXCLUDED.player_id,
  scheduled_at=CASE
    WHEN existing_event.status='pending'
      THEN LEAST(existing_event.scheduled_at,EXCLUDED.scheduled_at)
    ELSE EXCLUDED.scheduled_at
  END,
  payload=EXCLUDED.payload,
  status='pending',
  attempt_count=CASE WHEN existing_event.status='pending'
    THEN existing_event.attempt_count ELSE 0 END,
  failure_count=CASE WHEN existing_event.status='pending'
    THEN existing_event.failure_count ELSE 0 END,
  last_attempt_at=CASE WHEN existing_event.status='pending'
    THEN existing_event.last_attempt_at ELSE NULL END,
  last_error=CASE WHEN existing_event.status='pending'
    THEN existing_event.last_error ELSE NULL END,
  processed_at=NULL;

CREATE OR REPLACE FUNCTION private.assign_crew_member(
  p_crew_member_id uuid,
  p_assign_to_ship boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_row public.ships%ROWTYPE;
  member_row public.crew_members%ROWTYPE;
  berth_capacity integer;
  onboard_count integer;
  new_status text;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;
  IF p_crew_member_id IS NULL OR p_assign_to_ship IS NULL THEN
    RAISE EXCEPTION 'INVALID_CREW_ASSIGNMENT' USING ERRCODE='22023';
  END IF;

  SELECT s.* INTO ship_row
  FROM public.ships AS s
  WHERE s.player_id=uid
  ORDER BY s.created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  IF ship_row.space_x IS NOT NULL OR ship_row.space_y IS NOT NULL
     OR ship_row.local_zone_side IS NOT NULL
     OR ship_row.local_zone_coordinate IS NOT NULL
     OR ship_row.local_zone_trip_id IS NOT NULL
     OR EXISTS(
       SELECT 1 FROM public.ship_planetary_travels AS t
       WHERE t.ship_id=ship_row.id AND t.completed_at IS NULL
     )
     OR EXISTS(
       SELECT 1 FROM public.ship_interplanetary_travels AS t
       WHERE t.ship_id=ship_row.id AND t.completed_at IS NULL
     ) THEN
    RAISE EXCEPTION 'CREW_ASSIGNMENT_ONLY_WHILE_DOCKED' USING ERRCODE='55000';
  END IF;

  SELECT m.* INTO member_row
  FROM public.crew_members AS m
  WHERE m.id=p_crew_member_id AND m.owner_player_id=uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CREW_MEMBER_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  IF p_assign_to_ship THEN
    IF member_row.status='onboard' AND member_row.assigned_ship_id=ship_row.id THEN
      RETURN jsonb_build_object('status','onboard','crew_member_id',member_row.id);
    END IF;

    SELECT COALESCE(sum(c.crew_capacity),0)::integer INTO berth_capacity
    FROM public.ship_modules AS m
    JOIN public.ship_module_catalog AS c ON c.module_code=m.module_code
    WHERE m.ship_id=ship_row.id;

    onboard_count := private.get_active_ship_crew_count(ship_row.id);
    IF onboard_count>=berth_capacity THEN
      RAISE EXCEPTION 'CREW_BERTH_CAPACITY_REACHED' USING ERRCODE='55000';
    END IF;

    UPDATE public.crew_members
    SET status='onboard',assigned_ship_id=ship_row.id
    WHERE id=member_row.id;
    new_status := 'onboard';
  ELSE
    IF member_row.status='reserve' AND member_row.assigned_ship_id IS NULL THEN
      RETURN jsonb_build_object('status','reserve','crew_member_id',member_row.id);
    END IF;
    IF member_row.assigned_ship_id IS DISTINCT FROM ship_row.id THEN
      RAISE EXCEPTION 'CREW_MEMBER_NOT_ASSIGNED_TO_SHIP' USING ERRCODE='55000';
    END IF;

    UPDATE public.crew_members
    SET status='reserve',assigned_ship_id=NULL
    WHERE id=member_row.id;
    new_status := 'reserve';
  END IF;

  RETURN jsonb_build_object(
    'status',new_status,
    'crew_member_id',member_row.id,
    'berth_capacity',COALESCE(berth_capacity,0),
    'onboard_count',private.get_active_ship_crew_count(ship_row.id)
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.assign_crew_member(
  p_crew_member_id uuid,
  p_assign_to_ship boolean
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT private.assign_crew_member(p_crew_member_id,p_assign_to_ship);
$function$;

REVOKE ALL ON FUNCTION private.assign_crew_member(uuid,boolean) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.assign_crew_member(uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.assign_crew_member(uuid,boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.settle_crew_payroll()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_row public.ships%ROWTYPE;
  ship_id_value uuid;
  paid_credits bigint := 0;
  arrears bigint := 0;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT s.* INTO ship_row
  FROM public.ships AS s
  WHERE s.player_id=uid
  ORDER BY s.created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  ship_id_value := ship_row.id;

  IF ship_row.space_x IS NOT NULL OR ship_row.space_y IS NOT NULL
     OR ship_row.local_zone_side IS NOT NULL
     OR ship_row.local_zone_coordinate IS NOT NULL
     OR ship_row.local_zone_trip_id IS NOT NULL
     OR EXISTS(
       SELECT 1 FROM public.ship_planetary_travels AS t
       WHERE t.ship_id=ship_row.id AND t.completed_at IS NULL
     )
     OR EXISTS(
       SELECT 1 FROM public.ship_interplanetary_travels AS t
       WHERE t.ship_id=ship_row.id AND t.completed_at IS NULL
     ) THEN
    RAISE EXCEPTION 'CREW_PAYROLL_SETTLEMENT_ONLY_WHILE_DOCKED' USING ERRCODE='55000';
  END IF;

  PERFORM private.process_crew_payroll_ticks(uid);
  paid_credits := private.settle_crew_payroll_arrears(ship_row.id);

  SELECT COALESCE(sum(m.salary_arrears_credits),0)::bigint INTO arrears
  FROM public.crew_members AS m
  WHERE m.owner_player_id=uid;

  SELECT s.* INTO ship_row FROM public.ships AS s WHERE s.id=ship_id_value;

  RETURN jsonb_build_object(
    'paid_credits',paid_credits,
    'payroll_debt_credits',arrears,
    'credits',ship_row.credits
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.settle_crew_payroll() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.settle_crew_payroll() TO authenticated;

CREATE OR REPLACE FUNCTION public.get_recruitment_agency()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  result_json jsonb;
  crew_json jsonb;
  slots_json jsonb;
  debt_credits bigint;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  result_json := private.get_recruitment_agency();

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id',m.id,
        'class_code',m.class_code,
        'professional_title',m.professional_title,
        'personal_name',m.personal_name,
        'level',m.level,
        'experience_points',m.experience_points,
        'status',m.status,
        'assigned_ship_id',m.assigned_ship_id,
        'hiring_cost_credits',m.hiring_cost_credits,
        'hired_at',m.hired_at,
        'personal_credits',m.personal_credits,
        'career_earnings_credits',m.career_earnings_credits,
        'salary_arrears_credits',m.salary_arrears_credits,
        'salary_per_flight_unit_credits',private.crew_salary_per_flight_unit(m.level)
      )
      ORDER BY m.hired_at DESC
    ),
    '[]'::jsonb
  )
  INTO crew_json
  FROM public.crew_members AS m
  WHERE m.owner_player_id=uid;

  SELECT COALESCE(
    jsonb_agg(
      e.slot || jsonb_build_object(
        'salary_per_flight_unit_credits',
        private.crew_salary_per_flight_unit((e.slot->>'level')::smallint)
      )
      ORDER BY CASE e.slot->>'class_code'
        WHEN 'agriculture' THEN 1
        WHEN 'engineering' THEN 2
        WHEN 'science' THEN 3
        WHEN 'warfare' THEN 4
        WHEN 'defense' THEN 5
        ELSE 6
      END
    ),
    '[]'::jsonb
  )
  INTO slots_json
  FROM jsonb_array_elements(COALESCE(result_json->'slots','[]'::jsonb)) AS e(slot);

  SELECT COALESCE(sum(m.salary_arrears_credits),0)::bigint
  INTO debt_credits
  FROM public.crew_members AS m
  WHERE m.owner_player_id=uid;

  result_json := jsonb_set(result_json,'{crew_members}',crew_json,true);
  result_json := jsonb_set(result_json,'{slots}',slots_json,true);
  result_json := result_json || jsonb_build_object(
    'payroll_debt_credits',debt_credits,
    'salary_unit_seconds',180
  );

  RETURN result_json;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_recruitment_agency() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_recruitment_agency() TO authenticated;

CREATE OR REPLACE FUNCTION private.enforce_bank_transaction_retention()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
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
        'crew_hiring','crew_payroll'
      ) THEN b.amount_credits ELSE 0 END),0),
    COALESCE(sum(CASE
      WHEN b.event_type NOT IN ('market_spread_income','market_purchase_from_player')
        THEN b.ship_delta_credits ELSE 0 END),0)
  FROM (
    SELECT tx.player_id,tx.created_at,tx.event_type,tx.amount_credits,tx.ship_delta_credits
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
$function$;

CREATE OR REPLACE FUNCTION private.get_bank_financial_overview(p_days integer DEFAULT 30)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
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
        'crew_hiring','crew_payroll'
      ) THEN b.amount_credits ELSE 0 END AS expense_credits,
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
        'crew_hiring','crew_payroll'
      ) THEN b.amount_credits ELSE 0 END AS expense_credits,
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
    SELECT b.id AS transaction_id,
      b.created_at AS occurred_at,b.event_type,b.amount_credits,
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
        WHEN b.event_type='starting_allowance' THEN 'Dotación inicial'
        WHEN b.event_type='deposit' THEN 'Depósito'
        WHEN b.event_type='withdrawal' THEN 'Retirada de depósito'
        WHEN b.event_type='loan_disbursement' THEN 'Préstamo recibido'
        WHEN b.event_type='loan_repayment' THEN 'Amortización de préstamo'
        ELSE b.event_type END AS description,
      CASE
        WHEN b.event_type IN (
          'mission_reward','deposit_interest_accrued','carrier_ticket_refund','starting_allowance'
        ) THEN 'income'
        WHEN b.event_type IN (
          'loan_interest_paid','loan_interest_accrued','fine_income','carrier_ticket_purchase',
          'crew_hiring','crew_payroll'
        ) THEN 'expense'
        ELSE 'transfer' END AS flow_type
    FROM public.bank_transactions AS b
    WHERE b.player_id=uid
      AND b.event_type NOT IN ('market_spread_income','market_purchase_from_player')
    ORDER BY b.created_at DESC,b.id DESC
    LIMIT 50
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'occurred_at',occurred_at,'event_type',event_type,'description',description,
    'flow_type',flow_type,'amount_credits',amount_credits,
    'cash_delta_credits',cash_delta_credits
  ) ORDER BY occurred_at DESC,transaction_id DESC),'[]'::jsonb)
  INTO transactions_json
  FROM recent_events;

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

REVOKE ALL ON FUNCTION private.crew_hiring_price_for_level(smallint) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.crew_salary_per_flight_unit(smallint) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.apply_crew_hiring_price() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.process_payroll_before_crew_roster_change() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.record_crew_hiring_treasury() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.apply_ship_starting_allowance_before_insert() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.record_ship_starting_allowance_after_insert() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.settle_crew_payroll_arrears(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.accrue_crew_payroll_for_trip(uuid,uuid,text,timestamptz,timestamptz) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.process_crew_payroll_ticks(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.prepare_crew_payroll_for_local_flight() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.process_local_consumable_game_event(bigint,text,uuid,uuid,timestamptz,text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.schedule_local_consumables_event(uuid,text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.enforce_bank_transaction_retention() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.get_bank_financial_overview(integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION private.get_bank_financial_overview(integer) TO authenticated;

NOTIFY pgrst,'reload schema';
