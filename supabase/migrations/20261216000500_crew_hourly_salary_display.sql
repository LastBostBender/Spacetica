-- Present crew compensation as a natural hourly rate while preserving
-- exact elapsed-time proration in the existing server-side payroll engine.
CREATE OR REPLACE FUNCTION private.crew_salary_per_hour(p_level smallint)
RETURNS bigint
LANGUAGE sql
STABLE
SET search_path = ''
AS $function$
  SELECT COALESCE(
    round(
      private.crew_salary_per_flight_unit(p_level)::numeric
      * 3600
      / GREATEST(1, COALESCE(c.flight_unit_seconds, 180))
    )::bigint,
    0
  )
  FROM private.crew_recruitment_config AS c
  WHERE c.singleton = true;
$function$;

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
        'salary_per_hour_credits',private.crew_salary_per_hour(m.level)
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
        'salary_per_hour_credits',
        private.crew_salary_per_hour((e.slot->>'level')::smallint)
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
    'payroll_debt_credits',debt_credits
  );

  RETURN result_json;
END;
$function$;
