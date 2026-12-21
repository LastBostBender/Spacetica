ALTER TABLE private.ship_fabrication_jobs
  ADD COLUMN IF NOT EXISTS paused_remaining_seconds numeric(8,3);

COMMENT ON COLUMN private.ship_fabrication_jobs.paused_remaining_seconds
  IS 'Remaining seconds in the current unit when fabrication is paused; NULL while running.';

ALTER TABLE private.ship_fabrication_jobs
  DROP CONSTRAINT IF EXISTS ship_fabrication_jobs_pause_state_check;

ALTER TABLE private.ship_fabrication_jobs
  ADD CONSTRAINT ship_fabrication_jobs_pause_state_check
  CHECK (
    paused_remaining_seconds IS NULL
    OR (paused_remaining_seconds >= 0 AND status = 'processing')
  );

CREATE OR REPLACE FUNCTION private.process_due_ship_fabrication_jobs(p_limit integer DEFAULT 100)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_job private.ship_fabrication_jobs%ROWTYPE;
  v_participant record;
  v_event_id uuid;
  v_participant_count integer;
  v_processed integer := 0;
BEGIN
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 1000 THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_PROCESS_LIMIT' USING ERRCODE = '22023';
  END IF;

  FOR v_job IN
    SELECT jobs.*
    FROM private.ship_fabrication_jobs jobs
    WHERE jobs.status = 'processing'
      AND jobs.paused_remaining_seconds IS NULL
      AND jobs.next_unit_at <= clock_timestamp()
    ORDER BY jobs.next_unit_at, jobs.started_at
    LIMIT p_limit
    FOR UPDATE SKIP LOCKED
  LOOP
    -- Commit exactly one unit per job per scheduler/API invocation.
    UPDATE private.ship_fabrication_jobs jobs
    SET produced_units = jobs.produced_units + 1,
        next_unit_at = CASE
          WHEN jobs.produced_units + 1 >= jobs.total_units THEN jobs.next_unit_at
          ELSE clock_timestamp() + make_interval(secs => jobs.seconds_per_unit::double precision)
        END,
        status = CASE
          WHEN jobs.produced_units + 1 >= jobs.total_units THEN 'completed'
          ELSE 'processing'
        END,
        completed_at = CASE
          WHEN jobs.produced_units + 1 >= jobs.total_units THEN clock_timestamp()
          ELSE NULL
        END
    WHERE jobs.id = v_job.id
    RETURNING jobs.* INTO v_job;

    INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
    VALUES (v_job.ship_id, v_job.output_good_code, v_job.output_quantity, clock_timestamp())
    ON CONFLICT (ship_id, good_code)
    DO UPDATE SET
      quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
      updated_at = clock_timestamp();

    v_event_id := gen_random_uuid();
    v_participant_count := 0;

    FOR v_participant IN
      SELECT participants.crew_member_id
      FROM private.ship_fabrication_job_participants participants
      WHERE participants.job_id = v_job.id
      ORDER BY participants.team_position
    LOOP
      PERFORM private.record_crew_fabrication(
        v_event_id,
        v_participant.crew_member_id,
        v_job.ship_id,
        v_job.output_good_code,
        v_job.output_quantity
      );
      v_participant_count := v_participant_count + 1;
    END LOOP;

    IF v_participant_count = 0 THEN
      PERFORM private.record_crew_fabrication(
        v_event_id,
        v_job.crew_member_id,
        v_job.ship_id,
        v_job.output_good_code,
        v_job.output_quantity
      );
    END IF;

    v_processed := v_processed + 1;
  END LOOP;

  RETURN v_processed;
END;
$function$;

CREATE OR REPLACE FUNCTION private.pause_ship_fabrication()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_ship_id uuid;
  v_job private.ship_fabrication_jobs%ROWTYPE;
  v_remaining numeric(8,3);
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  PERFORM private.process_due_ship_fabrication_jobs(1000);

  SELECT ships.id INTO v_ship_id
  FROM public.ships ships
  WHERE ships.player_id = v_uid
  ORDER BY ships.created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT jobs.* INTO v_job
  FROM private.ship_fabrication_jobs jobs
  WHERE jobs.ship_id = v_ship_id
    AND jobs.owner_player_id = v_uid
    AND jobs.status = 'processing'
  ORDER BY jobs.started_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'FABRICATION_JOB_NOT_RUNNING' USING ERRCODE = '55000';
  END IF;

  IF v_job.paused_remaining_seconds IS NOT NULL THEN
    RETURN jsonb_build_object(
      'job_id', v_job.id,
      'paused', true,
      'paused_remaining_seconds', v_job.paused_remaining_seconds,
      'produced_units', v_job.produced_units,
      'total_units', v_job.total_units
    );
  END IF;

  v_remaining := GREATEST(
    0::numeric,
    ROUND(EXTRACT(EPOCH FROM (v_job.next_unit_at - clock_timestamp()))::numeric, 3)
  );

  UPDATE private.ship_fabrication_jobs
  SET paused_remaining_seconds = v_remaining,
      next_unit_at = 'infinity'::timestamptz
  WHERE id = v_job.id
  RETURNING * INTO v_job;

  RETURN jsonb_build_object(
    'job_id', v_job.id,
    'paused', true,
    'paused_remaining_seconds', v_job.paused_remaining_seconds,
    'produced_units', v_job.produced_units,
    'total_units', v_job.total_units
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.resume_ship_fabrication()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_ship_id uuid;
  v_job private.ship_fabrication_jobs%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT ships.id INTO v_ship_id
  FROM public.ships ships
  WHERE ships.player_id = v_uid
  ORDER BY ships.created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT jobs.* INTO v_job
  FROM private.ship_fabrication_jobs jobs
  WHERE jobs.ship_id = v_ship_id
    AND jobs.owner_player_id = v_uid
    AND jobs.status = 'processing'
    AND jobs.paused_remaining_seconds IS NOT NULL
  ORDER BY jobs.started_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'FABRICATION_JOB_NOT_PAUSED' USING ERRCODE = '55000';
  END IF;

  UPDATE private.ship_fabrication_jobs
  SET next_unit_at = clock_timestamp()
        + make_interval(secs => v_job.paused_remaining_seconds::double precision),
      paused_remaining_seconds = NULL
  WHERE id = v_job.id
  RETURNING * INTO v_job;

  RETURN jsonb_build_object(
    'job_id', v_job.id,
    'paused', false,
    'produced_units', v_job.produced_units,
    'total_units', v_job.total_units,
    'next_unit_at', v_job.next_unit_at
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.get_ship_fabrication_pause_state()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_ship_id uuid;
  v_state jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT ships.id INTO v_ship_id
  FROM public.ships ships
  WHERE ships.player_id = v_uid
  ORDER BY ships.created_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT jsonb_build_object(
    'job_id', jobs.id,
    'paused', true,
    'paused_remaining_seconds', jobs.paused_remaining_seconds,
    'produced_units', jobs.produced_units,
    'total_units', jobs.total_units
  )
  INTO v_state
  FROM private.ship_fabrication_jobs jobs
  WHERE jobs.ship_id = v_ship_id
    AND jobs.owner_player_id = v_uid
    AND jobs.status = 'processing'
    AND jobs.paused_remaining_seconds IS NOT NULL
  ORDER BY jobs.started_at DESC
  LIMIT 1;

  RETURN v_state;
END;
$function$;

REVOKE ALL ON FUNCTION private.pause_ship_fabrication() FROM PUBLIC;
REVOKE ALL ON FUNCTION private.resume_ship_fabrication() FROM PUBLIC;
REVOKE ALL ON FUNCTION private.get_ship_fabrication_pause_state() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION private.pause_ship_fabrication() TO authenticated;
GRANT EXECUTE ON FUNCTION private.resume_ship_fabrication() TO authenticated;
GRANT EXECUTE ON FUNCTION private.get_ship_fabrication_pause_state() TO authenticated;
