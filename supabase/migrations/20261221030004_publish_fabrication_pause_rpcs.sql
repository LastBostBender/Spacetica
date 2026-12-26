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

CREATE OR REPLACE FUNCTION public.pause_ship_fabrication()
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$
  SELECT private.pause_ship_fabrication();
$function$;

CREATE OR REPLACE FUNCTION public.resume_ship_fabrication()
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$
  SELECT private.resume_ship_fabrication();
$function$;

CREATE OR REPLACE FUNCTION public.get_ship_fabrication_pause_state()
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$
  SELECT private.get_ship_fabrication_pause_state();
$function$;

REVOKE ALL ON FUNCTION public.pause_ship_fabrication() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.resume_ship_fabrication() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_ship_fabrication_pause_state() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.pause_ship_fabrication() TO authenticated;
GRANT EXECUTE ON FUNCTION public.resume_ship_fabrication() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_ship_fabrication_pause_state() TO authenticated;
