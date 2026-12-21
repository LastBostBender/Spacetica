CREATE OR REPLACE FUNCTION private.ship_fabrication_job_capacity(p_ship_id uuid)
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT LEAST(
    1000,
    1 + COALESCE((
      SELECT SUM(
        CASE
          WHEN COALESCE(catalog.properties->>'additional_fabrication_jobs', '') ~ '^[0-9]{1,3}$'
            THEN LEAST((catalog.properties->>'additional_fabrication_jobs')::integer, 999)
          ELSE 0
        END
      )
      FROM public.ship_modules modules
      JOIN public.ship_module_catalog catalog
        ON catalog.module_code = modules.module_code
      WHERE modules.ship_id = p_ship_id
    ), 0)
  )::integer;
$function$;

REVOKE ALL ON FUNCTION private.ship_fabrication_job_capacity(uuid)
FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION private.ship_fabrication_job_capacity(uuid) IS
'Returns the ship workshop concurrent fabrication slots: one base slot plus the additional_fabrication_jobs property of each installed module. Improvement modules can add slots without changing fabrication orchestration.';

DROP INDEX IF EXISTS private.ship_fabrication_one_active_job_per_ship;

CREATE INDEX IF NOT EXISTS ship_fabrication_active_jobs_by_ship_idx
ON private.ship_fabrication_jobs (ship_id, started_at DESC)
WHERE status = 'processing';

DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.fabricate_ship_good(text,integer)'::regprocedure);

  v_old := $old$  v_job private.ship_fabrication_jobs%ROWTYPE;
  v_participant_count integer := 0;$old$;
  v_new := $new$  v_job private.ship_fabrication_jobs%ROWTYPE;
  v_active_job_count integer := 0;
  v_max_concurrent_jobs integer := 1;
  v_participant_count integer := 0;$new$;

  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate fabrication job declarations for capacity migration.';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$  IF EXISTS (
    SELECT 1
    FROM private.ship_fabrication_jobs jobs
    WHERE jobs.ship_id = v_ship.id
      AND jobs.status = 'processing'
  ) THEN
    RAISE EXCEPTION 'FABRICATION_ALREADY_RUNNING' USING ERRCODE = '55000';
  END IF;$old$;
  v_new := $new$  v_max_concurrent_jobs := private.ship_fabrication_job_capacity(v_ship.id);

  SELECT COUNT(*)::integer INTO v_active_job_count
  FROM private.ship_fabrication_jobs jobs
  WHERE jobs.ship_id = v_ship.id
    AND jobs.status = 'processing';

  IF v_active_job_count >= v_max_concurrent_jobs THEN
    RAISE EXCEPTION 'FABRICATION_CAPACITY_REACHED:%', v_max_concurrent_jobs
      USING ERRCODE = '55000';
  END IF;$new$;

  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate single-job check for capacity migration.';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.get_ship_fabrication()'::regprocedure);
  v_old := $old$    'server_now', v_now$old$;
  v_new := $new$    'server_now', v_now,
    'max_concurrent_jobs', private.ship_fabrication_job_capacity(v_ship.id)$new$;

  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate fabrication payload tail for capacity migration.';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END
$migration$;
