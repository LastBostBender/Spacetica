DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.get_ship_fabrication()'::regprocedure);
  v_old := $old$  v_active_job jsonb;$old$;
  v_new := $new$  v_active_job jsonb;
  v_active_jobs jsonb;$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate active job declaration.';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $oldjob$  SELECT jsonb_build_object(
    'job_id', jobs.id,
    'recipe_code', jobs.recipe_code,
    'output_name', output_good.name,
    'total_units', jobs.total_units,
    'produced_units', jobs.produced_units,
    'remaining_units', jobs.total_units - jobs.produced_units,
    'output_quantity', jobs.output_quantity,
    'output_quantity_unit', output_good.quantity_unit,
    'seconds_per_unit', jobs.seconds_per_unit,
    'started_at', jobs.started_at,
    'next_unit_at', jobs.next_unit_at,
    'team_class_code', jobs.team_class_code,
    'team_size', jobs.team_size,
    'team_highest_level', jobs.team_highest_level,
    'team_lowest_level', jobs.team_lowest_level,
    'team_level_gap', jobs.team_level_gap,
    'time_reduction_percent', jobs.time_reduction_percent,
    'resource_reduction_percent', jobs.resource_reduction_percent,
    'team_members', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'id', participants.crew_member_id,
          'personal_name', participants.personal_name,
          'level', participants.level_snapshot,
          'position', participants.team_position,
          'time_contribution_percent', participants.time_contribution_percent,
          'resource_contribution_percent', participants.resource_contribution_percent
        )
        ORDER BY participants.team_position
      )
      FROM private.ship_fabrication_job_participants participants
      WHERE participants.job_id = jobs.id
    ), '[]'::jsonb)
  )
  INTO v_active_job
  FROM private.ship_fabrication_jobs jobs
  JOIN public.goods output_good ON output_good.code = jobs.output_good_code
  WHERE jobs.ship_id = v_ship.id
    AND jobs.status = 'processing'
  ORDER BY jobs.started_at DESC
  LIMIT 1;

$oldjob$;

  v_new := $newjob$  SELECT COALESCE(
    jsonb_agg(active_jobs.payload ORDER BY active_jobs.started_at DESC),
    '[]'::jsonb
  )
  INTO v_active_jobs
  FROM (
    SELECT
      jobs.started_at,
      jsonb_build_object(
        'job_id', jobs.id,
        'recipe_code', jobs.recipe_code,
        'output_name', output_good.name,
        'total_units', jobs.total_units,
        'produced_units', jobs.produced_units,
        'remaining_units', jobs.total_units - jobs.produced_units,
        'output_quantity', jobs.output_quantity,
        'output_quantity_unit', output_good.quantity_unit,
        'seconds_per_unit', jobs.seconds_per_unit,
        'started_at', jobs.started_at,
        'next_unit_at', jobs.next_unit_at,
        'paused', jobs.paused_remaining_seconds IS NOT NULL,
        'paused_remaining_seconds', jobs.paused_remaining_seconds,
        'team_class_code', jobs.team_class_code,
        'team_size', jobs.team_size,
        'team_highest_level', jobs.team_highest_level,
        'team_lowest_level', jobs.team_lowest_level,
        'team_level_gap', jobs.team_level_gap,
        'time_reduction_percent', jobs.time_reduction_percent,
        'resource_reduction_percent', jobs.resource_reduction_percent,
        'team_members', COALESCE((
          SELECT jsonb_agg(
            jsonb_build_object(
              'id', participants.crew_member_id,
              'personal_name', participants.personal_name,
              'level', participants.level_snapshot,
              'position', participants.team_position,
              'time_contribution_percent', participants.time_contribution_percent,
              'resource_contribution_percent', participants.resource_contribution_percent
            )
            ORDER BY participants.team_position
          )
          FROM private.ship_fabrication_job_participants participants
          WHERE participants.job_id = jobs.id
        ), '[]'::jsonb)
      ) AS payload
    FROM private.ship_fabrication_jobs jobs
    JOIN public.goods output_good ON output_good.code = jobs.output_good_code
    WHERE jobs.ship_id = v_ship.id
      AND jobs.status = 'processing'
  ) active_jobs;

  v_active_job := v_active_jobs->0;

$newjob$;

  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate single active job query.';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $oldreturn$    'recipes', COALESCE(v_recipes, '[]'::jsonb),
    'active_job', v_active_job,
    'cargo_free_m3', v_free_cargo,
    'cargo_capacity_m3', v_ship.cargo_capacity_m3,
    'server_now', v_now,
    'max_concurrent_jobs', private.ship_fabrication_job_capacity(v_ship.id)$oldreturn$;
  v_new := $newreturn$    'recipes', COALESCE(v_recipes, '[]'::jsonb),
    'active_jobs', COALESCE(v_active_jobs, '[]'::jsonb),
    'active_job', v_active_job,
    'active_job_count', jsonb_array_length(COALESCE(v_active_jobs, '[]'::jsonb)),
    'cargo_free_m3', v_free_cargo,
    'cargo_capacity_m3', v_ship.cargo_capacity_m3,
    'server_now', v_now,
    'max_concurrent_jobs', private.ship_fabrication_job_capacity(v_ship.id)$newreturn$;

  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate fabrication result payload.';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.pause_ship_fabrication()'::regprocedure);
  v_old := 'CREATE OR REPLACE FUNCTION private.pause_ship_fabrication()';
  v_new := 'CREATE OR REPLACE FUNCTION private.pause_ship_fabrication(p_job_id uuid)';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate pause function signature.';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := $oldpause$    AND jobs.status = 'processing'$oldpause$;
  v_new := $newpause$    AND jobs.status = 'processing'
    AND (p_job_id IS NULL OR jobs.id = p_job_id)$newpause$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate pause job selector.';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.resume_ship_fabrication()'::regprocedure);
  v_old := 'CREATE OR REPLACE FUNCTION private.resume_ship_fabrication()';
  v_new := 'CREATE OR REPLACE FUNCTION private.resume_ship_fabrication(p_job_id uuid)';
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate resume function signature.';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := $oldresume$    AND jobs.status = 'processing'
    AND jobs.paused_remaining_seconds IS NOT NULL$oldresume$;
  v_new := $newresume$    AND jobs.status = 'processing'
    AND jobs.paused_remaining_seconds IS NOT NULL
    AND (p_job_id IS NULL OR jobs.id = p_job_id)$newresume$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Could not locate resume job selector.';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END
$migration$;

CREATE OR REPLACE FUNCTION public.pause_ship_fabrication(p_job_id uuid)
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
  SELECT private.pause_ship_fabrication(p_job_id);
$function$;

CREATE OR REPLACE FUNCTION public.resume_ship_fabrication(p_job_id uuid)
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
  SELECT private.resume_ship_fabrication(p_job_id);
$function$;

REVOKE ALL ON FUNCTION private.pause_ship_fabrication(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.resume_ship_fabrication(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.pause_ship_fabrication(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.resume_ship_fabrication(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.pause_ship_fabrication(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.resume_ship_fabrication(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.pause_ship_fabrication(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.resume_ship_fabrication(uuid) TO authenticated;
