-- Keep travel food consumption in whole units without making tick frequency affect the debit.
ALTER TABLE public.ship_planetary_travels
  ADD COLUMN IF NOT EXISTS food_consumption_remainder numeric(14,8) NOT NULL DEFAULT 0;
ALTER TABLE public.ship_interplanetary_travels
  ADD COLUMN IF NOT EXISTS food_consumption_remainder numeric(14,8) NOT NULL DEFAULT 0;

ALTER TABLE public.ship_planetary_travels
  DROP CONSTRAINT IF EXISTS ship_planetary_travels_food_consumption_remainder_check;
ALTER TABLE public.ship_planetary_travels
  ADD CONSTRAINT ship_planetary_travels_food_consumption_remainder_check
  CHECK (food_consumption_remainder >= 0 AND food_consumption_remainder < 1);

ALTER TABLE public.ship_interplanetary_travels
  DROP CONSTRAINT IF EXISTS ship_interplanetary_travels_food_consumption_remainder_check;
ALTER TABLE public.ship_interplanetary_travels
  ADD CONSTRAINT ship_interplanetary_travels_food_consumption_remainder_check
  CHECK (food_consumption_remainder >= 0 AND food_consumption_remainder < 1);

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

  -- p_food_due is now an integer number of units; spread its depletion across this interval.
  v_rate := v_remaining / v_elapsed;

  WHILE v_remaining >= 1 AND v_iterations < 100 LOOP
    v_iterations := v_iterations + 1;

    SELECT s.* INTO v_ship
    FROM public.ships AS s
    WHERE s.id = p_ship_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
    END IF;

    -- Fractional legacy residue is retained but is not a consumable whole unit.
    IF v_ship.food_legacy >= 1 THEN
      v_take := LEAST(v_remaining, trunc(v_ship.food_legacy));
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
      v_take := LEAST(v_remaining, trunc(v_available));
      IF v_take < 1 THEN
        EXIT;
      END IF;
      v_items_after := GREATEST(0, v_ship.mounted_food_items - v_take / v_units_per_item);

      UPDATE public.ships
      SET mounted_food_good_code = CASE WHEN v_items_after <= 0.00000001 THEN NULL ELSE mounted_food_good_code END,
          mounted_food_items = CASE WHEN v_items_after <= 0.00000001 THEN 0 ELSE v_items_after END,
          food = food_legacy + CASE WHEN v_items_after <= 0.00000001 THEN 0 ELSE v_items_after * v_units_per_item END
      WHERE id = p_ship_id;
    END IF;

    IF v_take < 1 THEN
      EXIT;
    END IF;

    v_consumed := v_consumed + v_take;
    v_remaining := GREATEST(0, v_remaining - v_take);
    v_cursor := LEAST(
      p_period_end,
      v_cursor + make_interval(secs => (v_take / v_rate)::double precision)
    );

    IF v_remaining >= 1 THEN
      SELECT s.* INTO v_ship
      FROM public.ships AS s
      WHERE s.id = p_ship_id;

      IF trunc(v_ship.food_legacy) < 1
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
  WHERE s.id = p_ship_id;

  IF trunc(v_ship.food_legacy) < 1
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
  END IF;

  RETURN v_consumed;
END;
$function$;

CREATE OR REPLACE FUNCTION private.process_food_consumption_ticks(p_player_id uuid DEFAULT NULL::uuid)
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
  v_exact_food_due numeric(24,12);
  v_food_due integer;
  v_food_delta numeric(14,8);
  v_remainder numeric(14,8);
  v_processed integer := 0;
BEGIN
  FOR v_trip IN
    SELECT t.id,t.ship_id,t.food_accounted_until,t.completed_at,t.arrives_at,
           t.food_crew_count,t.food_consumption_multiplier,t.food_consumption_remainder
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
    v_exact_food_due := (
      v_elapsed_seconds/60*2*v_trip.food_crew_count*v_trip.food_consumption_multiplier
      + v_trip.food_consumption_remainder
    );
    v_food_due := floor(v_exact_food_due)::integer;
    v_remainder := (v_exact_food_due-v_food_due)::numeric(14,8);
    v_food_delta := private.consume_ship_food_interval(
      v_trip.ship_id,v_trip.id,'planetary',v_trip.food_accounted_until,
      v_effective_until,v_food_due
    );

    UPDATE public.ship_planetary_travels
    SET food_consumed=food_consumed+v_food_delta,
        food_accounted_until=v_effective_until,
        food_consumption_remainder=v_remainder
    WHERE id=v_trip.id;
    v_processed := v_processed+1;
  END LOOP;

  FOR v_trip IN
    SELECT t.id,t.ship_id,t.food_accounted_until,t.completed_at,t.arrives_at,
           t.food_crew_count,t.food_consumption_multiplier,t.food_consumption_remainder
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
    v_exact_food_due := (
      v_elapsed_seconds/60*2*v_trip.food_crew_count*v_trip.food_consumption_multiplier
      + v_trip.food_consumption_remainder
    );
    v_food_due := floor(v_exact_food_due)::integer;
    v_remainder := (v_exact_food_due-v_food_due)::numeric(14,8);
    v_food_delta := private.consume_ship_food_interval(
      v_trip.ship_id,v_trip.id,'interplanetary',v_trip.food_accounted_until,
      v_effective_until,v_food_due
    );

    UPDATE public.ship_interplanetary_travels
    SET food_consumed=food_consumed+v_food_delta,
        food_accounted_until=v_effective_until,
        food_consumption_remainder=v_remainder
    WHERE id=v_trip.id;
    v_processed := v_processed+1;
  END LOOP;

  RETURN v_processed;
END;
$function$;
