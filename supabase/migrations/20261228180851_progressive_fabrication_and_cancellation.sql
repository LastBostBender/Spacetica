ALTER TABLE private.ship_fabrication_jobs
  ADD COLUMN IF NOT EXISTS waiting_for_resources boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS ingredients_prepaid boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS cancelled_at timestamptz;

ALTER TABLE private.ship_fabrication_jobs
  DROP CONSTRAINT IF EXISTS ship_fabrication_jobs_status_check,
  ADD CONSTRAINT ship_fabrication_jobs_status_check
    CHECK (status = ANY (ARRAY['processing'::text,'completed'::text,'cancelled'::text]));

ALTER TABLE private.ship_fabrication_jobs
  DROP CONSTRAINT IF EXISTS ship_fabrication_jobs_check1,
  ADD CONSTRAINT ship_fabrication_jobs_check1
    CHECK (
      (status='processing' AND completed_at IS NULL AND cancelled_at IS NULL)
      OR (status='completed' AND completed_at IS NOT NULL AND cancelled_at IS NULL)
      OR (status='cancelled' AND completed_at IS NULL AND cancelled_at IS NOT NULL)
    );

ALTER TABLE private.ship_fabrication_jobs
  ADD CONSTRAINT ship_fabrication_jobs_cancel_state_check
  CHECK ((status='cancelled') = (cancelled_at IS NOT NULL));

COMMENT ON COLUMN private.ship_fabrication_jobs.waiting_for_resources IS
  'True when the next unit is due but one or more snapshotted ingredients are unavailable. The job keeps its workshop slot and can resume automatically when stock returns.';
COMMENT ON COLUMN private.ship_fabrication_jobs.ingredients_prepaid IS
  'Legacy compatibility flag. Existing jobs had all ingredients deducted at creation; new jobs consume snapshotted ingredients one unit at a time.';
COMMENT ON COLUMN private.ship_fabrication_jobs.cancelled_at IS
  'Timestamp when an active fabrication job was cancelled.';

CREATE TABLE IF NOT EXISTS private.ship_fabrication_job_ingredients (
  job_id uuid NOT NULL REFERENCES private.ship_fabrication_jobs(id) ON DELETE CASCADE,
  good_code text NOT NULL REFERENCES public.goods(code) ON DELETE RESTRICT,
  storage_source text NOT NULL CHECK (storage_source IN ('cargo','reserve_tank')),
  total_quantity numeric(16,6) NOT NULL CHECK (total_quantity > 0),
  consumed_quantity numeric(16,6) NOT NULL DEFAULT 0
    CHECK (consumed_quantity >= 0 AND consumed_quantity <= total_quantity),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (job_id,good_code)
);
ALTER TABLE private.ship_fabrication_job_ingredients ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.ship_fabrication_job_ingredients FROM PUBLIC,anon,authenticated;
COMMENT ON TABLE private.ship_fabrication_job_ingredients IS
  'Immutable ingredient and storage-source snapshot per fabrication job. Quantities are consumed atomically one output unit at a time; unused quantities remain in ship storage after cancellation.';

DO $patch$
DECLARE
  v_definition text;
  v_replacement text;
BEGIN
  v_definition := pg_get_functiondef('private.fabricate_ship_good(text,integer)'::regprocedure);

  v_replacement := replace(v_definition,
$old$      IF v_available <= v_required THEN
        DELETE FROM public.ship_inventory
        WHERE ship_id = v_ship.id AND good_code = v_ingredient.good_code;
      ELSE
        UPDATE public.ship_inventory
        SET quantity = quantity - v_required,
            updated_at = clock_timestamp()
        WHERE ship_id = v_ship.id
          AND good_code = v_ingredient.good_code;
      END IF;$old$,
$new$      -- Validate and lock the ingredient, but leave it available until each unit is produced.$new$);
  IF v_replacement = v_definition THEN
    RAISE EXCEPTION 'FABRICATION_CARGO_INGREDIENT_DEBIT_PATCH_FAILED';
  END IF;
  v_definition := v_replacement;

  v_replacement := replace(v_definition,
$old$        v_take := LEAST(v_remaining, v_tank.quantity_l);
        v_tank_remaining := v_tank.quantity_l - v_take;

        IF v_tank_remaining <= 0.000001 THEN
          DELETE FROM private.ship_liquid_tank_contents
          WHERE ship_module_id = v_tank.ship_module_id;
        ELSE
          UPDATE private.ship_liquid_tank_contents
          SET quantity_l = v_tank_remaining,
              updated_at = clock_timestamp()
          WHERE ship_module_id = v_tank.ship_module_id;
        END IF;

        v_remaining := v_remaining - v_take;$old$,
$new$        v_take := LEAST(v_remaining, v_tank.quantity_l);
        v_remaining := v_remaining - v_take;$new$);
  IF v_replacement = v_definition THEN
    RAISE EXCEPTION 'FABRICATION_TANK_INGREDIENT_DEBIT_PATCH_FAILED';
  END IF;
  v_definition := v_replacement;

  v_replacement := replace(v_definition,
$old$  RETURNING * INTO v_job;

  IF v_output_good.physical_state='liquid' AND v_output_good.quantity_unit='L' THEN$old$,
$new$  RETURNING * INTO v_job;

  UPDATE private.ship_fabrication_jobs
  SET ingredients_prepaid=false
  WHERE id=v_job.id
  RETURNING * INTO v_job;

  INSERT INTO private.ship_fabrication_job_ingredients(
    job_id,good_code,storage_source,total_quantity,consumed_quantity
  )
  SELECT v_job.id,ingredients.good_code,ingredients.storage_source,
    round(ingredients.ingredient_quantity*p_quantity*(1-v_resource_reduction/100.0),6),0
  FROM private.ship_fabrication_recipe_ingredients ingredients
  WHERE ingredients.recipe_code=v_recipe.recipe_code;

  IF v_output_good.physical_state='liquid' AND v_output_good.quantity_unit='L' THEN$new$);
  IF v_replacement = v_definition THEN
    RAISE EXCEPTION 'FABRICATION_INGREDIENT_SNAPSHOT_PATCH_FAILED';
  END IF;
  EXECUTE v_replacement;
END;
$patch$;

CREATE OR REPLACE FUNCTION private.process_due_ship_fabrication_jobs(p_limit integer DEFAULT 100)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_candidate record;
  v_locked_ship_id uuid;
  v_job private.ship_fabrication_jobs%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_ingredient record;
  v_tank record;
  v_reservation record;
  v_event_id uuid;
  v_participant record;
  v_participant_count integer;
  v_remaining numeric(16,6);
  v_take numeric(16,6);
  v_available numeric(16,6);
  v_ingredient_take numeric(16,6);
  v_remaining_units integer;
  v_missing boolean;
  v_processed integer:=0;
BEGIN
  IF p_limit IS NULL OR p_limit<1 OR p_limit>1000 THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_PROCESS_LIMIT' USING ERRCODE='22023';
  END IF;

  FOR v_candidate IN
    SELECT jobs.id,jobs.ship_id
    FROM private.ship_fabrication_jobs jobs
    WHERE jobs.status='processing'
      AND jobs.paused_remaining_seconds IS NULL
      AND jobs.next_unit_at<=clock_timestamp()
    ORDER BY jobs.next_unit_at,jobs.started_at
    LIMIT p_limit
  LOOP
    SELECT ships.id INTO v_locked_ship_id
    FROM public.ships ships
    WHERE ships.id=v_candidate.ship_id
    FOR UPDATE;
    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    SELECT jobs.* INTO v_job
    FROM private.ship_fabrication_jobs jobs
    WHERE jobs.id=v_candidate.id
      AND jobs.status='processing'
      AND jobs.paused_remaining_seconds IS NULL
      AND jobs.next_unit_at<=clock_timestamp()
    FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    SELECT goods.* INTO v_good
    FROM public.goods goods
    WHERE goods.code=v_job.output_good_code;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'FABRICATION_OUTPUT_GOOD_NOT_FOUND' USING ERRCODE='P0002';
    END IF;

    IF NOT v_job.ingredients_prepaid THEN
      v_remaining_units:=v_job.total_units-v_job.produced_units;
      v_missing:=false;

      FOR v_ingredient IN
        SELECT ingredients.*
        FROM private.ship_fabrication_job_ingredients ingredients
        WHERE ingredients.job_id=v_job.id
        ORDER BY ingredients.good_code
      LOOP
        v_ingredient_take:=CASE
          WHEN v_remaining_units<=1 THEN v_ingredient.total_quantity-v_ingredient.consumed_quantity
          ELSE LEAST(
            round(v_ingredient.total_quantity/v_job.total_units,6),
            v_ingredient.total_quantity-v_ingredient.consumed_quantity
          )
        END;

        IF v_ingredient_take<=0 THEN
          CONTINUE;
        ELSIF v_ingredient.storage_source='cargo' THEN
          SELECT inventory.quantity INTO v_available
          FROM public.ship_inventory inventory
          WHERE inventory.ship_id=v_job.ship_id
            AND inventory.good_code=v_ingredient.good_code
          FOR UPDATE;
          v_available:=COALESCE(v_available,0);
        ELSIF v_ingredient.storage_source='reserve_tank' THEN
          PERFORM 1
          FROM private.ship_liquid_tank_contents contents
          JOIN public.ship_modules tank_module ON tank_module.id=contents.ship_module_id
          WHERE tank_module.ship_id=v_job.ship_id
            AND contents.good_code=v_ingredient.good_code
          ORDER BY tank_module.installed_at,tank_module.id
          FOR UPDATE OF contents;

          SELECT COALESCE(SUM(contents.quantity_l),0) INTO v_available
          FROM private.ship_liquid_tank_contents contents
          JOIN public.ship_modules tank_module ON tank_module.id=contents.ship_module_id
          WHERE tank_module.ship_id=v_job.ship_id
            AND contents.good_code=v_ingredient.good_code;
        ELSE
          RAISE EXCEPTION 'INVALID_FABRICATION_STORAGE_SOURCE' USING ERRCODE='22023';
        END IF;

        IF v_available+0.000001<v_ingredient_take THEN
          v_missing:=true;
          EXIT;
        END IF;
      END LOOP;

      IF v_missing THEN
        UPDATE private.ship_fabrication_jobs
        SET waiting_for_resources=true
        WHERE id=v_job.id;
        CONTINUE;
      END IF;

      FOR v_ingredient IN
        SELECT ingredients.*
        FROM private.ship_fabrication_job_ingredients ingredients
        WHERE ingredients.job_id=v_job.id
        ORDER BY ingredients.good_code
      LOOP
        v_ingredient_take:=CASE
          WHEN v_remaining_units<=1 THEN v_ingredient.total_quantity-v_ingredient.consumed_quantity
          ELSE LEAST(
            round(v_ingredient.total_quantity/v_job.total_units,6),
            v_ingredient.total_quantity-v_ingredient.consumed_quantity
          )
        END;

        IF v_ingredient_take<=0 THEN
          CONTINUE;
        ELSIF v_ingredient.storage_source='cargo' THEN
          SELECT inventory.quantity INTO v_available
          FROM public.ship_inventory inventory
          WHERE inventory.ship_id=v_job.ship_id
            AND inventory.good_code=v_ingredient.good_code
          FOR UPDATE;
          IF COALESCE(v_available,0)+0.000001<v_ingredient_take THEN
            RAISE EXCEPTION 'FABRICATION_INGREDIENT_CHANGED_DURING_PROCESSING:%',v_ingredient.good_code
              USING ERRCODE='23514';
          END IF;

          IF v_available-v_ingredient_take<=0.000001 THEN
            DELETE FROM public.ship_inventory
            WHERE ship_id=v_job.ship_id AND good_code=v_ingredient.good_code;
          ELSE
            UPDATE public.ship_inventory
            SET quantity=quantity-v_ingredient_take,updated_at=clock_timestamp()
            WHERE ship_id=v_job.ship_id AND good_code=v_ingredient.good_code;
          END IF;
        ELSE
          v_remaining:=v_ingredient_take;
          FOR v_tank IN
            SELECT contents.ship_module_id,contents.quantity_l
            FROM private.ship_liquid_tank_contents contents
            JOIN public.ship_modules tank_module ON tank_module.id=contents.ship_module_id
            WHERE tank_module.ship_id=v_job.ship_id
              AND contents.good_code=v_ingredient.good_code
            ORDER BY tank_module.installed_at,tank_module.id
            FOR UPDATE OF contents
          LOOP
            EXIT WHEN v_remaining<=0.000001;
            v_take:=LEAST(v_remaining,v_tank.quantity_l);
            IF v_tank.quantity_l-v_take<=0.000001 THEN
              DELETE FROM private.ship_liquid_tank_contents
              WHERE ship_module_id=v_tank.ship_module_id;
            ELSE
              UPDATE private.ship_liquid_tank_contents
              SET quantity_l=quantity_l-v_take,updated_at=clock_timestamp()
              WHERE ship_module_id=v_tank.ship_module_id;
            END IF;
            v_remaining:=v_remaining-v_take;
          END LOOP;
          IF v_remaining>0.000001 THEN
            RAISE EXCEPTION 'FABRICATION_INGREDIENT_CHANGED_DURING_PROCESSING:%',v_ingredient.good_code
              USING ERRCODE='23514';
          END IF;
        END IF;

        UPDATE private.ship_fabrication_job_ingredients
        SET consumed_quantity=consumed_quantity+v_ingredient_take
        WHERE job_id=v_job.id AND good_code=v_ingredient.good_code;
      END LOOP;
    END IF;

    UPDATE private.ship_fabrication_jobs jobs
    SET produced_units=jobs.produced_units+1,
      next_unit_at=CASE WHEN jobs.produced_units+1>=jobs.total_units THEN jobs.next_unit_at
        ELSE clock_timestamp()+make_interval(secs=>jobs.seconds_per_unit::double precision) END,
      status=CASE WHEN jobs.produced_units+1>=jobs.total_units THEN 'completed' ELSE 'processing' END,
      completed_at=CASE WHEN jobs.produced_units+1>=jobs.total_units THEN clock_timestamp() ELSE NULL END,
      waiting_for_resources=false
    WHERE jobs.id=v_job.id
    RETURNING jobs.* INTO v_job;

    IF v_good.physical_state='liquid' AND v_good.quantity_unit='L' THEN
      v_remaining:=v_job.output_quantity;
      FOR v_reservation IN
        SELECT r.ship_module_id,r.reserved_quantity_l,
          COALESCE(contents.quantity_l,0) AS quantity_l,contents.good_code AS existing_good_code
        FROM private.ship_fabrication_liquid_reservations r
        JOIN public.ship_modules m ON m.id=r.ship_module_id
        LEFT JOIN private.ship_liquid_tank_contents contents ON contents.ship_module_id=r.ship_module_id
        WHERE r.job_id=v_job.id AND r.good_code=v_good.code
        ORDER BY m.installed_at,m.id
        FOR UPDATE OF r,m
      LOOP
        EXIT WHEN v_remaining<=0.000001;
        v_take:=LEAST(v_remaining,v_reservation.reserved_quantity_l);
        v_available:=CASE WHEN v_reservation.existing_good_code IS NULL
          OR private.liquid_quantity_is_residual(v_reservation.quantity_l) THEN 0
          ELSE v_reservation.quantity_l END;
        INSERT INTO private.ship_liquid_tank_contents(ship_module_id,good_code,quantity_l)
        VALUES(v_reservation.ship_module_id,v_good.code,v_available+v_take)
        ON CONFLICT(ship_module_id) DO UPDATE
        SET good_code=EXCLUDED.good_code,quantity_l=EXCLUDED.quantity_l,updated_at=clock_timestamp();

        IF v_reservation.reserved_quantity_l-v_take<=0.000001 THEN
          DELETE FROM private.ship_fabrication_liquid_reservations
          WHERE job_id=v_job.id AND ship_module_id=v_reservation.ship_module_id;
        ELSE
          UPDATE private.ship_fabrication_liquid_reservations
          SET reserved_quantity_l=reserved_quantity_l-v_take
          WHERE job_id=v_job.id AND ship_module_id=v_reservation.ship_module_id;
        END IF;
        v_remaining:=v_remaining-v_take;
      END LOOP;
      IF v_remaining>0.000001 THEN
        RAISE EXCEPTION 'FABRICATION_LIQUID_RESERVATION_MISSING' USING ERRCODE='23514';
      END IF;
    ELSE
      INSERT INTO public.ship_inventory(ship_id,good_code,quantity,updated_at)
      VALUES(v_job.ship_id,v_job.output_good_code,v_job.output_quantity,clock_timestamp())
      ON CONFLICT(ship_id,good_code) DO UPDATE
      SET quantity=public.ship_inventory.quantity+EXCLUDED.quantity,updated_at=clock_timestamp();
    END IF;

    v_event_id:=gen_random_uuid();
    v_participant_count:=0;
    FOR v_participant IN
      SELECT participants.crew_member_id
      FROM private.ship_fabrication_job_participants participants
      WHERE participants.job_id=v_job.id
      ORDER BY participants.team_position
    LOOP
      PERFORM private.record_crew_fabrication(v_event_id,v_participant.crew_member_id,
        v_job.ship_id,v_job.output_good_code,v_job.output_quantity);
      v_participant_count:=v_participant_count+1;
    END LOOP;
    IF v_participant_count=0 THEN
      PERFORM private.record_crew_fabrication(v_event_id,v_job.crew_member_id,
        v_job.ship_id,v_job.output_good_code,v_job.output_quantity);
    END IF;

    v_processed:=v_processed+1;
  END LOOP;

  RETURN v_processed;
END;
$function$;

CREATE OR REPLACE FUNCTION private.cancel_ship_fabrication(p_job_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid:=auth.uid();
  v_ship_id uuid;
  v_job private.ship_fabrication_jobs%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;
  IF p_job_id IS NULL THEN
    RAISE EXCEPTION 'FABRICATION_JOB_ID_REQUIRED' USING ERRCODE='22023';
  END IF;

  SELECT ships.id INTO v_ship_id
  FROM public.ships ships
  WHERE ships.player_id=v_uid
  ORDER BY ships.created_at DESC
  LIMIT 1
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT jobs.* INTO v_job
  FROM private.ship_fabrication_jobs jobs
  WHERE jobs.id=p_job_id
    AND jobs.ship_id=v_ship_id
    AND jobs.owner_player_id=v_uid
    AND jobs.status='processing'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FABRICATION_JOB_NOT_ACTIVE' USING ERRCODE='55000';
  END IF;

  UPDATE private.ship_fabrication_jobs
  SET status='cancelled',
    cancelled_at=clock_timestamp(),
    paused_remaining_seconds=NULL,
    waiting_for_resources=false
  WHERE id=v_job.id
  RETURNING * INTO v_job;

  DELETE FROM private.ship_fabrication_liquid_reservations
  WHERE job_id=v_job.id;

  RETURN jsonb_build_object(
    'cancelled',true,
    'job_id',v_job.id,
    'produced_units',v_job.produced_units,
    'total_units',v_job.total_units,
    'remaining_units',v_job.total_units-v_job.produced_units,
    'legacy_prepaid',v_job.ingredients_prepaid
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_ship_fabrication(p_job_id uuid)
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
  SELECT private.cancel_ship_fabrication(p_job_id);
$function$;

REVOKE ALL ON FUNCTION private.cancel_ship_fabrication(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION private.cancel_ship_fabrication(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.cancel_ship_fabrication(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_ship_fabrication(uuid) TO authenticated;

DO $patch$
DECLARE
  v_definition text;
  v_replacement text;
BEGIN
  v_definition:=pg_get_functiondef('private.get_ship_fabrication()'::regprocedure);
  v_replacement:=replace(
    v_definition,
    '''paused_remaining_seconds'', jobs.paused_remaining_seconds,',
    '''paused_remaining_seconds'', jobs.paused_remaining_seconds,
        ''waiting_for_resources'', jobs.waiting_for_resources,'
  );
  IF v_replacement=v_definition THEN
    RAISE EXCEPTION 'FABRICATION_WAITING_STATE_PAYLOAD_PATCH_FAILED';
  END IF;
  EXECUTE v_replacement;
END;
$patch$;

NOTIFY pgrst,'reload schema';
