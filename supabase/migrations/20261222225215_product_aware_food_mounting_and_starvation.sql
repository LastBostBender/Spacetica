-- Product-aware food storage, automatic replacement and starvation payroll.
ALTER TABLE public.goods
  ADD COLUMN IF NOT EXISTS food_auto_priority integer;

ALTER TABLE public.ships
  ADD COLUMN IF NOT EXISTS food_legacy numeric(14,8) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS mounted_food_good_code text,
  ADD COLUMN IF NOT EXISTS mounted_food_items numeric(14,8) NOT NULL DEFAULT 0;

ALTER TABLE public.ships
  ADD CONSTRAINT ships_mounted_food_good_code_fkey
    FOREIGN KEY (mounted_food_good_code) REFERENCES public.goods(code),
  ADD CONSTRAINT ships_mounted_food_items_nonnegative
    CHECK (mounted_food_items >= 0),
  ADD CONSTRAINT ships_mounted_food_identity_check
    CHECK (mounted_food_good_code IS NOT NULL OR mounted_food_items = 0);

UPDATE public.ships
SET food_legacy = GREATEST(0, food),
    mounted_food_good_code = NULL,
    mounted_food_items = 0;

-- Pizza is currently the only actual consumable food. Ingredients remain ineligible.
UPDATE public.goods
SET food_auto_priority = 1
WHERE code = 'synthetic_pizza'
  AND category = 'food'
  AND food_units_per_item > 0;

CREATE TABLE private.ship_food_starvation_periods (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  travel_type text NOT NULL CHECK (travel_type IN ('planetary', 'interplanetary')),
  travel_id uuid NOT NULL,
  started_at timestamptz NOT NULL,
  ended_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT ship_food_starvation_periods_time_check
    CHECK (ended_at IS NULL OR ended_at >= started_at)
);

CREATE UNIQUE INDEX ship_food_starvation_one_open_period
  ON private.ship_food_starvation_periods(ship_id, travel_type, travel_id)
  WHERE ended_at IS NULL;

CREATE INDEX ship_food_starvation_payroll_lookup
  ON private.ship_food_starvation_periods(travel_type, travel_id, started_at, ended_at);

REVOKE ALL ON private.ship_food_starvation_periods FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.initialize_ship_food_legacy()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  NEW.food_legacy := GREATEST(0, COALESCE(NEW.food, 0));
  NEW.mounted_food_good_code := NULL;
  NEW.mounted_food_items := 0;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS ships_initialize_food_legacy_before_insert ON public.ships;
CREATE TRIGGER ships_initialize_food_legacy_before_insert
BEFORE INSERT ON public.ships
FOR EACH ROW
EXECUTE FUNCTION private.initialize_ship_food_legacy();

CREATE OR REPLACE FUNCTION private.load_ship_food_good(
  p_ship_id uuid,
  p_good_code text,
  p_max_items numeric DEFAULT NULL,
  p_loaded_at timestamptz DEFAULT clock_timestamp()
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_inventory numeric(14,8);
  v_free_units numeric(14,8);
  v_items numeric(14,8);
BEGIN
  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id = p_ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_ship.mounted_food_good_code IS NOT NULL
     AND v_ship.mounted_food_good_code IS DISTINCT FROM p_good_code THEN
    RAISE EXCEPTION 'FOOD_PRODUCT_ALREADY_MOUNTED' USING ERRCODE = '55000';
  END IF;

  SELECT g.* INTO v_good
  FROM public.goods AS g
  WHERE g.code = p_good_code
    AND g.category = 'food'
    AND g.food_units_per_item IS NOT NULL
    AND g.food_units_per_item > 0;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_IS_NOT_CONSUMABLE_FOOD' USING ERRCODE = '22023';
  END IF;

  v_free_units := GREATEST(0, v_ship.max_food - v_ship.food);
  IF v_free_units <= 0 THEN
    RETURN 0;
  END IF;

  SELECT i.quantity INTO v_inventory
  FROM public.ship_inventory AS i
  WHERE i.ship_id = p_ship_id
    AND i.good_code = p_good_code
  FOR UPDATE;

  IF NOT FOUND OR v_inventory <= 0 THEN
    RETURN 0;
  END IF;

  v_items := LEAST(
    v_inventory,
    v_free_units / v_good.food_units_per_item,
    COALESCE(NULLIF(p_max_items, 0), v_inventory)
  );

  IF v_items <= 0 THEN
    RETURN 0;
  END IF;

  IF v_inventory - v_items <= 0.00000001 THEN
    DELETE FROM public.ship_inventory
    WHERE ship_id = p_ship_id AND good_code = p_good_code;
  ELSE
    UPDATE public.ship_inventory
    SET quantity = quantity - v_items,
        updated_at = p_loaded_at
    WHERE ship_id = p_ship_id AND good_code = p_good_code;
  END IF;

  UPDATE public.ships
  SET mounted_food_good_code = p_good_code,
      mounted_food_items = mounted_food_items + v_items,
      food = food + v_items * v_good.food_units_per_item
  WHERE id = p_ship_id;

  UPDATE private.ship_food_starvation_periods
  SET ended_at = GREATEST(started_at, p_loaded_at)
  WHERE ship_id = p_ship_id
    AND ended_at IS NULL;

  RETURN v_items;
END;
$function$;

CREATE OR REPLACE FUNCTION private.load_next_ship_food(
  p_ship_id uuid,
  p_loaded_at timestamptz DEFAULT clock_timestamp()
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_good_code text;
BEGIN
  SELECT g.code INTO v_good_code
  FROM public.goods AS g
  JOIN public.ship_inventory AS i
    ON i.good_code = g.code
   AND i.ship_id = p_ship_id
  WHERE g.category = 'food'
    AND g.food_units_per_item IS NOT NULL
    AND g.food_units_per_item > 0
    AND g.food_auto_priority IS NOT NULL
    AND i.quantity > 0
  ORDER BY g.food_auto_priority, g.generation, g.code
  LIMIT 1
  FOR UPDATE OF i SKIP LOCKED;

  IF v_good_code IS NULL THEN
    RETURN false;
  END IF;

  RETURN private.load_ship_food_good(p_ship_id, v_good_code, NULL, p_loaded_at) > 0;
END;
$function$;

CREATE OR REPLACE FUNCTION private.return_mounted_ship_food(p_ship_id uuid)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE;
  v_returned numeric(14,8);
BEGIN
  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id = p_ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  v_returned := GREATEST(0, v_ship.mounted_food_items);

  IF v_ship.mounted_food_good_code IS NOT NULL AND v_returned > 0 THEN
    INSERT INTO public.ship_inventory(ship_id, good_code, quantity, updated_at)
    VALUES (p_ship_id, v_ship.mounted_food_good_code, v_returned, clock_timestamp())
    ON CONFLICT (ship_id, good_code)
    DO UPDATE SET
      quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
      updated_at = EXCLUDED.updated_at;
  END IF;

  UPDATE public.ships
  SET mounted_food_good_code = NULL,
      mounted_food_items = 0,
      food = food_legacy
  WHERE id = p_ship_id;

  RETURN v_returned;
END;
$function$;

CREATE OR REPLACE FUNCTION private.take_ship_food_units(
  p_ship_id uuid,
  p_units numeric,
  p_consumed_at timestamptz
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_remaining numeric(14,8) := GREATEST(0, p_units);
  v_consumed numeric(14,8) := 0;
  v_ship public.ships%ROWTYPE;
  v_units_per_item numeric(14,8);
  v_available numeric(14,8);
  v_take numeric(14,8);
  v_items_after numeric(14,8);
  v_iterations integer := 0;
BEGIN
  WHILE v_remaining > 0.00000001 AND v_iterations < 100 LOOP
    v_iterations := v_iterations + 1;

    SELECT s.* INTO v_ship
    FROM public.ships AS s
    WHERE s.id = p_ship_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
    END IF;

    IF v_ship.food_legacy > 0 THEN
      v_take := LEAST(v_remaining, v_ship.food_legacy);
      UPDATE public.ships
      SET food_legacy = GREATEST(0, food_legacy - v_take),
          food = GREATEST(0, food - v_take)
      WHERE id = p_ship_id;
    ELSE
      IF v_ship.mounted_food_good_code IS NULL OR v_ship.mounted_food_items <= 0 THEN
        IF NOT private.load_next_ship_food(p_ship_id, p_consumed_at) THEN
          EXIT;
        END IF;
        CONTINUE;
      END IF;

      SELECT g.food_units_per_item INTO v_units_per_item
      FROM public.goods AS g
      WHERE g.code = v_ship.mounted_food_good_code;

      IF COALESCE(v_units_per_item, 0) <= 0 THEN
        RAISE EXCEPTION 'MOUNTED_FOOD_PRODUCT_INVALID' USING ERRCODE = '23514';
      END IF;

      v_available := v_ship.mounted_food_items * v_units_per_item;
      v_take := LEAST(v_remaining, v_available);
      v_items_after := GREATEST(0, v_ship.mounted_food_items - v_take / v_units_per_item);

      UPDATE public.ships
      SET mounted_food_good_code = CASE WHEN v_items_after <= 0.00000001 THEN NULL ELSE mounted_food_good_code END,
          mounted_food_items = CASE WHEN v_items_after <= 0.00000001 THEN 0 ELSE v_items_after END,
          food = food_legacy + CASE WHEN v_items_after <= 0.00000001 THEN 0 ELSE v_items_after * v_units_per_item END
      WHERE id = p_ship_id;
    END IF;

    v_consumed := v_consumed + v_take;
    v_remaining := GREATEST(0, v_remaining - v_take);
  END LOOP;

  RETURN v_consumed;
END;
$function$;

CREATE OR REPLACE FUNCTION private.consume_ship_food_interval(
  p_ship_id uuid,
  p_trip_id uuid,
  p_travel_type text,
  p_period_start timestamptz,
  p_period_end timestamptz,
  p_food_due numeric
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_remaining numeric(14,8) := GREATEST(0, p_food_due);
  v_consumed numeric(14,8) := 0;
  v_elapsed numeric;
  v_rate numeric;
  v_cursor timestamptz := p_period_start;
  v_ship public.ships%ROWTYPE;
  v_units_per_item numeric(14,8);
  v_available numeric(14,8);
  v_take numeric(14,8);
  v_items_after numeric(14,8);
  v_iterations integer := 0;
  v_has_open_starvation boolean;
BEGIN
  v_elapsed := GREATEST(0, EXTRACT(EPOCH FROM (p_period_end - p_period_start))::numeric);
  IF v_elapsed <= 0 OR v_remaining <= 0 THEN
    RETURN 0;
  END IF;

  v_rate := v_remaining / v_elapsed;

  WHILE v_remaining > 0.00000001 AND v_iterations < 100 LOOP
    v_iterations := v_iterations + 1;

    SELECT s.* INTO v_ship
    FROM public.ships AS s
    WHERE s.id = p_ship_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
    END IF;

    IF v_ship.food_legacy > 0 THEN
      v_take := LEAST(v_remaining, v_ship.food_legacy);
      UPDATE public.ships
      SET food_legacy = GREATEST(0, food_legacy - v_take),
          food = GREATEST(0, food - v_take)
      WHERE id = p_ship_id;
    ELSE
      IF v_ship.mounted_food_good_code IS NULL OR v_ship.mounted_food_items <= 0 THEN
        IF private.load_next_ship_food(p_ship_id, v_cursor) THEN
          CONTINUE;
        END IF;

        SELECT EXISTS (
          SELECT 1 FROM private.ship_food_starvation_periods AS p
          WHERE p.ship_id = p_ship_id
            AND p.travel_type = p_travel_type
            AND p.travel_id = p_trip_id
            AND p.ended_at IS NULL
        ) INTO v_has_open_starvation;

        IF NOT v_has_open_starvation THEN
          INSERT INTO private.ship_food_starvation_periods(
            ship_id, travel_type, travel_id, started_at
          ) VALUES (p_ship_id, p_travel_type, p_trip_id, v_cursor);
        END IF;
        EXIT;
      END IF;

      SELECT g.food_units_per_item INTO v_units_per_item
      FROM public.goods AS g
      WHERE g.code = v_ship.mounted_food_good_code;

      IF COALESCE(v_units_per_item, 0) <= 0 THEN
        RAISE EXCEPTION 'MOUNTED_FOOD_PRODUCT_INVALID' USING ERRCODE = '23514';
      END IF;

      v_available := v_ship.mounted_food_items * v_units_per_item;
      v_take := LEAST(v_remaining, v_available);
      v_items_after := GREATEST(0, v_ship.mounted_food_items - v_take / v_units_per_item);

      UPDATE public.ships
      SET mounted_food_good_code = CASE WHEN v_items_after <= 0.00000001 THEN NULL ELSE mounted_food_good_code END,
          mounted_food_items = CASE WHEN v_items_after <= 0.00000001 THEN 0 ELSE v_items_after END,
          food = food_legacy + CASE WHEN v_items_after <= 0.00000001 THEN 0 ELSE v_items_after * v_units_per_item END
      WHERE id = p_ship_id;
    END IF;

    v_consumed := v_consumed + v_take;
    v_remaining := GREATEST(0, v_remaining - v_take);
    v_cursor := LEAST(
      p_period_end,
      v_cursor + make_interval(secs => (v_take / v_rate)::double precision)
    );

    IF v_remaining > 0.00000001 THEN
      SELECT s.* INTO v_ship
      FROM public.ships AS s
      WHERE s.id = p_ship_id;

      IF v_ship.food_legacy <= 0
         AND (v_ship.mounted_food_good_code IS NULL OR v_ship.mounted_food_items <= 0)
         AND NOT private.load_next_ship_food(p_ship_id, v_cursor) THEN
        SELECT EXISTS (
          SELECT 1 FROM private.ship_food_starvation_periods AS p
          WHERE p.ship_id = p_ship_id
            AND p.travel_type = p_travel_type
            AND p.travel_id = p_trip_id
            AND p.ended_at IS NULL
        ) INTO v_has_open_starvation;

        IF NOT v_has_open_starvation THEN
          INSERT INTO private.ship_food_starvation_periods(
            ship_id, travel_type, travel_id, started_at
          ) VALUES (p_ship_id, p_travel_type, p_trip_id, v_cursor);
        END IF;
        EXIT;
      END IF;
    END IF;
  END LOOP;

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id=p_ship_id;

  IF v_ship.food_legacy<=0
     AND (v_ship.mounted_food_good_code IS NULL OR v_ship.mounted_food_items<=0)
     AND NOT private.load_next_ship_food(p_ship_id,v_cursor) THEN
    SELECT EXISTS (
      SELECT 1 FROM private.ship_food_starvation_periods AS p
      WHERE p.ship_id=p_ship_id
        AND p.travel_type=p_travel_type
        AND p.travel_id=p_trip_id
        AND p.ended_at IS NULL
    ) INTO v_has_open_starvation;

    IF NOT v_has_open_starvation THEN
      INSERT INTO private.ship_food_starvation_periods(
        ship_id,travel_type,travel_id,started_at
      ) VALUES (p_ship_id,p_travel_type,p_trip_id,v_cursor);
    END IF;
  END IF;

  RETURN v_consumed;
END;
$function$;

CREATE OR REPLACE FUNCTION private.process_food_consumption_ticks(p_player_id uuid DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_tick_time timestamptz := COALESCE(
    NULLIF(current_setting('spacetica.game_event_as_of', true), '')::timestamptz,
    clock_timestamp()
  );
  v_trip record;
  v_effective_until timestamptz;
  v_elapsed_seconds numeric;
  v_food_due numeric(14,8);
  v_food_delta numeric(14,8);
  v_processed integer := 0;
BEGIN
  FOR v_trip IN
    SELECT t.id,t.ship_id,t.food_accounted_until,t.completed_at,t.arrives_at,
           t.food_crew_count,t.food_consumption_multiplier
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.food_accounted_until < LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id=p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    v_effective_until := LEAST(
      v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at
    );
    v_elapsed_seconds := GREATEST(
      0,EXTRACT(EPOCH FROM (v_effective_until-v_trip.food_accounted_until))::numeric
    );
    v_food_due := (
      v_elapsed_seconds/60*2*v_trip.food_crew_count*v_trip.food_consumption_multiplier
    )::numeric(14,8);
    v_food_delta := private.consume_ship_food_interval(
      v_trip.ship_id,v_trip.id,'planetary',v_trip.food_accounted_until,
      v_effective_until,v_food_due
    );

    UPDATE public.ship_planetary_travels
    SET food_consumed=food_consumed+v_food_delta,
        food_accounted_until=v_effective_until
    WHERE id=v_trip.id;
    v_processed := v_processed+1;
  END LOOP;

  FOR v_trip IN
    SELECT t.id,t.ship_id,t.food_accounted_until,t.completed_at,t.arrives_at,
           t.food_crew_count,t.food_consumption_multiplier
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.food_accounted_until < LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id=p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    v_effective_until := LEAST(
      v_tick_time,COALESCE(v_trip.completed_at,v_trip.arrives_at),v_trip.arrives_at
    );
    v_elapsed_seconds := GREATEST(
      0,EXTRACT(EPOCH FROM (v_effective_until-v_trip.food_accounted_until))::numeric
    );
    v_food_due := (
      v_elapsed_seconds/60*2*v_trip.food_crew_count*v_trip.food_consumption_multiplier
    )::numeric(14,8);
    v_food_delta := private.consume_ship_food_interval(
      v_trip.ship_id,v_trip.id,'interplanetary',v_trip.food_accounted_until,
      v_effective_until,v_food_due
    );

    UPDATE public.ship_interplanetary_travels
    SET food_consumed=food_consumed+v_food_delta,
        food_accounted_until=v_effective_until
    WHERE id=v_trip.id;
    v_processed := v_processed+1;
  END LOOP;

  RETURN v_processed;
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
SET search_path TO ''
AS $function$
DECLARE
  member_row record;
  segment_row record;
  unit_seconds integer;
  elapsed_seconds numeric;
  salary_rate bigint;
  base_salary_rate bigint;
  earned_credits bigint;
  ledger_id bigint;
  inserted_count integer := 0;
  starvation_multiplier integer;
BEGIN
  IF p_period_end <= p_period_start THEN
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
    base_salary_rate := private.crew_salary_per_flight_unit(member_row.level);

    FOR segment_row IN
      WITH points AS (
        SELECT p_period_start AS point_at
        UNION
        SELECT p_period_end
        UNION
        SELECT GREATEST(p_period_start, p.started_at)
        FROM private.ship_food_starvation_periods AS p
        WHERE p.travel_type=p_travel_type
          AND p.travel_id=p_trip_id
          AND p.started_at<p_period_end
          AND COALESCE(p.ended_at,p_period_end)>p_period_start
        UNION
        SELECT LEAST(p_period_end, COALESCE(p.ended_at,p_period_end))
        FROM private.ship_food_starvation_periods AS p
        WHERE p.travel_type=p_travel_type
          AND p.travel_id=p_trip_id
          AND p.started_at<p_period_end
          AND COALESCE(p.ended_at,p_period_end)>p_period_start
      ),
      ordered AS (
        SELECT point_at,lead(point_at) OVER (ORDER BY point_at) AS next_at
        FROM points
      )
      SELECT point_at,next_at
      FROM ordered
      WHERE next_at IS NOT NULL AND next_at>point_at
      ORDER BY point_at
    LOOP
      elapsed_seconds := EXTRACT(EPOCH FROM (segment_row.next_at-segment_row.point_at))::numeric;
      SELECT CASE WHEN EXISTS (
        SELECT 1
        FROM private.ship_food_starvation_periods AS p
        WHERE p.travel_type=p_travel_type
          AND p.travel_id=p_trip_id
          AND p.started_at<segment_row.next_at
          AND COALESCE(p.ended_at,p_period_end)>segment_row.point_at
      ) THEN 2 ELSE 1 END
      INTO starvation_multiplier;

      salary_rate := base_salary_rate * starvation_multiplier;
      earned_credits := round(salary_rate::numeric*elapsed_seconds/unit_seconds)::bigint;
      IF earned_credits<=0 THEN
        CONTINUE;
      END IF;

      ledger_id := NULL;
      INSERT INTO private.crew_payroll_ledger(
        crew_member_id,owner_player_id,ship_id,travel_type,travel_id,
        period_start,period_end,salary_rate_credits,amount_credits
      )
      VALUES(
        member_row.id,member_row.owner_player_id,p_ship_id,p_travel_type,p_trip_id,
        segment_row.point_at,segment_row.next_at,salary_rate,earned_credits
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
  END LOOP;

  RETURN inserted_count;
END;
$function$;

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
SET search_path TO ''
AS $function$
BEGIN
  PERFORM set_config('spacetica.game_event_as_of',p_scheduled_at::text,true);
  -- Food depletion must be resolved first so payroll can split the exact
  -- starvation interval and apply the double-salary rule without retroactivity.
  PERFORM private.process_food_consumption_ticks(p_player_id);
  PERFORM private.process_crew_payroll_ticks(p_player_id);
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

CREATE OR REPLACE FUNCTION private.prepare_ship_food_for_local_flight()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE;
  v_crew_count smallint;
  v_food_multiplier numeric(8,6);
  v_water_multiplier numeric(8,6);
  v_food_departure_charge numeric(14,8);
  v_water_departure_charge numeric(14,8);
  v_food_consumed numeric(14,8);
BEGIN
  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id=NEW.ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  IF v_ship.food<=0 THEN
    PERFORM private.load_next_ship_food(v_ship.id,NEW.departed_at);
    SELECT s.* INTO v_ship FROM public.ships AS s WHERE s.id=NEW.ship_id;
  END IF;

  v_crew_count := GREATEST(1,private.get_active_ship_crew_count(v_ship.id));
  v_food_multiplier := GREATEST(0,private.get_ship_food_consumption_multiplier(v_ship.id))::numeric(8,6);
  v_water_multiplier := GREATEST(0,private.get_ship_water_consumption_multiplier(v_ship.id))::numeric(8,6);

  v_food_departure_charge := LEAST(GREATEST(0,v_ship.food),v_food_multiplier);
  v_food_consumed := private.take_ship_food_units(v_ship.id,v_food_departure_charge,NEW.departed_at);
  v_water_departure_charge := LEAST(GREATEST(0,v_ship.water),v_water_multiplier);

  UPDATE public.ships
  SET water=GREATEST(0,water-v_water_departure_charge)
  WHERE id=v_ship.id;

  NEW.food_consumed := v_food_consumed;
  NEW.food_accounted_until := NEW.departed_at;
  NEW.food_crew_count := v_crew_count;
  NEW.food_consumption_multiplier := v_food_multiplier;
  NEW.water_consumed := v_water_departure_charge;
  NEW.water_accounted_until := NEW.departed_at;
  NEW.water_consumption_multiplier := v_water_multiplier;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.mount_ship_food(
  p_good_code text,
  p_max_items numeric DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_returned numeric(14,8) := 0;
  v_loaded numeric(14,8);
  v_food_added numeric(14,8);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;
  IF p_good_code IS NULL OR (p_max_items IS NOT NULL AND p_max_items<=0) THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE='22023';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);

  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error',v_preparation.error_code);
  END IF;

  PERFORM private.process_crew_payroll_ticks(v_user_id);

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id=v_preparation.ship_id
  FOR UPDATE;

  SELECT g.* INTO v_good
  FROM public.goods AS g
  WHERE g.code=p_good_code
    AND g.category='food'
    AND g.food_units_per_item IS NOT NULL
    AND g.food_units_per_item>0;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_IS_NOT_CONSUMABLE_FOOD' USING ERRCODE='22023';
  END IF;

  IF v_ship.mounted_food_good_code IS DISTINCT FROM p_good_code
     AND v_ship.mounted_food_good_code IS NOT NULL THEN
    v_returned := private.return_mounted_ship_food(v_ship.id);
    SELECT s.* INTO v_ship FROM public.ships AS s WHERE s.id=v_ship.id;
  END IF;

  v_loaded := private.load_ship_food_good(v_ship.id,p_good_code,p_max_items,clock_timestamp());
  IF v_loaded<=0 THEN
    IF v_ship.max_food-v_ship.food_legacy<=0 THEN
      RETURN jsonb_build_object('error','INSUFFICIENT_VENDING_FOOD_CAPACITY');
    END IF;
    RETURN jsonb_build_object('error','INSUFFICIENT_GOOD_INVENTORY');
  END IF;

  v_food_added := v_loaded*v_good.food_units_per_item;

  IF v_preparation.trip_id IS NOT NULL THEN
    PERFORM private.schedule_local_consumables_event(v_preparation.trip_id,v_preparation.travel_type);
  END IF;

  SELECT s.* INTO v_ship FROM public.ships AS s WHERE s.id=v_ship.id;
  RETURN jsonb_build_object(
    'good_code',p_good_code,
    'quantity_loaded',v_loaded,
    'food_added',v_food_added,
    'food',v_ship.food,
    'max_food',v_ship.max_food,
    'previous_quantity_returned',v_returned
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.unmount_ship_food()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_good_code text;
  v_returned numeric(14,8);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);
  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error',v_preparation.error_code);
  END IF;
  PERFORM private.process_crew_payroll_ticks(v_user_id);

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id=v_preparation.ship_id
  FOR UPDATE;

  v_good_code := v_ship.mounted_food_good_code;
  v_returned := private.return_mounted_ship_food(v_ship.id);

  IF v_preparation.trip_id IS NOT NULL AND v_ship.food_legacy<=0 THEN
    INSERT INTO private.ship_food_starvation_periods(
      ship_id,travel_type,travel_id,started_at
    )
    SELECT v_ship.id,v_preparation.travel_type,v_preparation.trip_id,clock_timestamp()
    WHERE NOT EXISTS (
      SELECT 1 FROM private.ship_food_starvation_periods AS p
      WHERE p.ship_id=v_ship.id
        AND p.travel_type=v_preparation.travel_type
        AND p.travel_id=v_preparation.trip_id
        AND p.ended_at IS NULL
    );
    PERFORM private.schedule_local_consumables_event(v_preparation.trip_id,v_preparation.travel_type);
  END IF;

  RETURN jsonb_build_object(
    'good_code',v_good_code,
    'quantity_returned',v_returned,
    'food',v_ship.food_legacy,
    'max_food',v_ship.max_food
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.reload_ship_food()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_preparation record;
  v_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_loaded numeric(14,8);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT * INTO v_preparation
  FROM private.prepare_ship_supply_refill(v_user_id);
  IF v_preparation.error_code IS NOT NULL THEN
    RETURN jsonb_build_object('error',v_preparation.error_code);
  END IF;
  PERFORM private.process_crew_payroll_ticks(v_user_id);

  SELECT s.* INTO v_ship
  FROM public.ships AS s
  WHERE s.id=v_preparation.ship_id
  FOR UPDATE;

  IF v_ship.mounted_food_good_code IS NULL THEN
    RETURN jsonb_build_object('error','NO_MOUNTED_FOOD_PRODUCT');
  END IF;

  SELECT g.* INTO v_good
  FROM public.goods AS g
  WHERE g.code=v_ship.mounted_food_good_code;

  v_loaded := private.load_ship_food_good(
    v_ship.id,v_ship.mounted_food_good_code,NULL,clock_timestamp()
  );

  IF v_loaded<=0 THEN
    RETURN jsonb_build_object('error','INSUFFICIENT_GOOD_INVENTORY');
  END IF;

  IF v_preparation.trip_id IS NOT NULL THEN
    PERFORM private.schedule_local_consumables_event(v_preparation.trip_id,v_preparation.travel_type);
  END IF;

  SELECT s.* INTO v_ship FROM public.ships AS s WHERE s.id=v_ship.id;
  RETURN jsonb_build_object(
    'good_code',v_good.code,
    'quantity_loaded',v_loaded,
    'food_added',v_loaded*v_good.food_units_per_item,
    'food',v_ship.food,
    'max_food',v_ship.max_food
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.unpack_ship_food(p_good_code text,p_quantity integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF p_quantity IS NULL OR p_quantity<=0 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE='22023';
  END IF;
  RETURN private.mount_ship_food(p_good_code,p_quantity::numeric);
END;
$function$;

-- Keep the original loadout contract and append product identity without duplicating its query.
ALTER FUNCTION public.get_ship_loadout() RENAME TO get_ship_loadout_base;

CREATE FUNCTION public.get_ship_loadout()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_payload jsonb;
  v_ship_id uuid;
  v_food_storage jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  v_payload := public.get_ship_loadout_base();

  SELECT s.id INTO v_ship_id
  FROM public.ships AS s
  WHERE s.player_id=auth.uid()
  LIMIT 1;

  SELECT jsonb_build_object(
    'legacy_food_units',s.food_legacy,
    'mounted_good_code',s.mounted_food_good_code,
    'mounted_good_name',g.name,
    'mounted_item_quantity',s.mounted_food_items,
    'mounted_food_units',s.mounted_food_items*COALESCE(g.food_units_per_item,0),
    'auto_priority',g.food_auto_priority
  ) INTO v_food_storage
  FROM public.ships AS s
  LEFT JOIN public.goods AS g ON g.code=s.mounted_food_good_code
  WHERE s.id=v_ship_id;

  RETURN jsonb_set(
    COALESCE(v_payload,'{}'::jsonb),
    '{food_storage}',
    COALESCE(v_food_storage,'{}'::jsonb),
    true
  );
END;
$function$;

CREATE FUNCTION public.mount_ship_food(p_good_code text)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT private.mount_ship_food(p_good_code,NULL);
$function$;

CREATE FUNCTION public.unmount_ship_food()
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT private.unmount_ship_food();
$function$;

CREATE FUNCTION public.reload_ship_food()
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT private.reload_ship_food();
$function$;

REVOKE ALL ON FUNCTION public.get_ship_loadout() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_ship_loadout() TO authenticated;
REVOKE ALL ON FUNCTION public.mount_ship_food(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mount_ship_food(text) TO authenticated;
REVOKE ALL ON FUNCTION public.unmount_ship_food() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.unmount_ship_food() TO authenticated;
REVOKE ALL ON FUNCTION public.reload_ship_food() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reload_ship_food() TO authenticated;

REVOKE ALL ON FUNCTION private.initialize_ship_food_legacy() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.load_ship_food_good(uuid,text,numeric,timestamp with time zone) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.load_next_ship_food(uuid,timestamp with time zone) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.return_mounted_ship_food(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.take_ship_food_units(uuid,numeric,timestamp with time zone) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.consume_ship_food_interval(uuid,uuid,text,timestamp with time zone,timestamp with time zone,numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.mount_ship_food(text,numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.unmount_ship_food() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.reload_ship_food() FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';
