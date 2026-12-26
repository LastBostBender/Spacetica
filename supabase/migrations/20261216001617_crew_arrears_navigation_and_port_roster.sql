-- Keep crew arrears independent from bank loans and permit movement while wages remain unpaid.
-- Crew roster changes are restricted to the system jump-port planet.
-- Payroll settlement is allocated per crew member and can be partial.

ALTER TABLE private.crew_payroll_ledger
  ADD COLUMN IF NOT EXISTS paid_amount_credits bigint NOT NULL DEFAULT 0;

UPDATE private.crew_payroll_ledger
SET paid_amount_credits = amount_credits
WHERE paid_at IS NOT NULL
  AND paid_amount_credits = 0;

DO $constraint$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'private.crew_payroll_ledger'::regclass
      AND conname = 'crew_payroll_ledger_paid_amount_check'
  ) THEN
    ALTER TABLE private.crew_payroll_ledger
      ADD CONSTRAINT crew_payroll_ledger_paid_amount_check
      CHECK (paid_amount_credits >= 0 AND paid_amount_credits <= amount_credits);
  END IF;
END;
$constraint$;

CREATE OR REPLACE FUNCTION private.assign_crew_member(p_crew_member_id uuid, p_assign_to_ship boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_row public.ships%ROWTYPE;
  member_row public.crew_members%ROWTYPE;
  jump_port_planet smallint;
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

  SELECT sys.jump_port_planet
  INTO jump_port_planet
  FROM public.systems AS sys
  WHERE sys.x=ship_row.x
    AND sys.y=ship_row.y
    AND sys.z=ship_row.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_SYSTEM_NOT_FOUND' USING ERRCODE='23503';
  END IF;

  IF ship_row.planet_number IS DISTINCT FROM jump_port_planet
     OR EXISTS(
       SELECT 1 FROM public.interstellar_carrier_reservations AS r
       WHERE r.ship_id=ship_row.id
         AND r.status IN ('reserved','boarded','in_transit')
     ) THEN
    RAISE EXCEPTION 'CREW_ASSIGNMENT_ONLY_AT_JUMP_PORT' USING ERRCODE='55000';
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
$function$
;
CREATE OR REPLACE FUNCTION private.prepare_crew_payroll_for_local_flight()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  ship_row public.ships%ROWTYPE;
BEGIN
  SELECT s.* INTO ship_row
  FROM public.ships AS s
  WHERE s.id=NEW.ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  -- Finalize any previous flight time and pay what the ship can afford.
  -- Unpaid amounts remain attached to each crew member; they never block travel.
  PERFORM private.process_crew_payroll_ticks(ship_row.player_id);
  PERFORM private.settle_crew_payroll_arrears(ship_row.id);

  NEW.payroll_accounted_until := NEW.departed_at;
  RETURN NEW;
END;
$function$
;
CREATE OR REPLACE FUNCTION private.settle_crew_payroll_arrears(p_ship_id uuid)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  ship_row public.ships%ROWTYPE;
  member_row record;
  ledger_row record;
  member_payment bigint;
  remaining_for_member bigint;
  ledger_remaining bigint;
  ledger_payment bigint;
  total_paid bigint := 0;
  members_paid integer := 0;
  payment_details jsonb := '[]'::jsonb;
  settled_at timestamptz := clock_timestamp();
BEGIN
  SELECT s.* INTO ship_row
  FROM public.ships AS s
  WHERE s.id=p_ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  IF ship_row.credits <= 0 THEN
    RETURN 0;
  END IF;

  -- Each crew member owns a separate cumulative wage debt. Available credits
  -- are allocated in hiring order; a member may receive a partial settlement.
  FOR member_row IN
    SELECT m.id,m.personal_name,m.salary_arrears_credits
    FROM public.crew_members AS m
    WHERE m.owner_player_id=ship_row.player_id
      AND m.salary_arrears_credits>0
    ORDER BY m.hired_at,m.id
    FOR UPDATE
  LOOP
    EXIT WHEN ship_row.credits<=0;

    member_payment := LEAST(ship_row.credits,member_row.salary_arrears_credits);
    IF member_payment<=0 THEN
      CONTINUE;
    END IF;

    UPDATE public.ships AS s
    SET credits=s.credits-member_payment
    WHERE s.id=ship_row.id
      AND s.credits>=member_payment
    RETURNING s.credits INTO ship_row.credits;

    IF NOT FOUND THEN
      EXIT;
    END IF;

    UPDATE public.crew_members AS m
    SET personal_credits=m.personal_credits+member_payment,
        salary_arrears_credits=m.salary_arrears_credits-member_payment
    WHERE m.id=member_row.id;

    remaining_for_member := member_payment;

    FOR ledger_row IN
      SELECT l.id,l.amount_credits,l.paid_amount_credits
      FROM private.crew_payroll_ledger AS l
      WHERE l.crew_member_id=member_row.id
        AND l.paid_at IS NULL
        AND l.paid_amount_credits<l.amount_credits
      ORDER BY l.id
      FOR UPDATE
    LOOP
      EXIT WHEN remaining_for_member<=0;

      ledger_remaining := ledger_row.amount_credits-ledger_row.paid_amount_credits;
      ledger_payment := LEAST(remaining_for_member,ledger_remaining);

      UPDATE private.crew_payroll_ledger AS l
      SET paid_amount_credits=l.paid_amount_credits+ledger_payment,
          paid_at=CASE
            WHEN l.paid_amount_credits+ledger_payment>=l.amount_credits
            THEN settled_at
            ELSE NULL
          END
      WHERE l.id=ledger_row.id;

      remaining_for_member := remaining_for_member-ledger_payment;
    END LOOP;

    total_paid := total_paid+member_payment;
    members_paid := members_paid+1;
    payment_details := payment_details || jsonb_build_array(
      jsonb_build_object(
        'crew_member_id',member_row.id,
        'crew_name',member_row.personal_name,
        'amount_credits',member_payment
      )
    );
  END LOOP;

  IF total_paid>0 THEN
    INSERT INTO public.bank_transactions(
      system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
      treasury_delta_credits,ship_delta_credits,metadata,created_at
    )
    VALUES(
      ship_row.x,ship_row.y,ship_row.z,ship_row.player_id,ship_row.id,
      'crew_payroll',total_paid,0,-total_paid,
      jsonb_build_object(
        'crew_members_paid',members_paid,
        'crew_payments',payment_details,
        'settlement','per_member_partial_salary_debt'
      ),
      settled_at
    );
  END IF;

  RETURN total_paid;
END;
$function$
;
