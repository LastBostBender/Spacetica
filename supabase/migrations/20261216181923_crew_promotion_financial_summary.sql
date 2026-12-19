CREATE OR REPLACE FUNCTION public.get_crew_research()
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
  WITH research_payload AS MATERIALIZED (
    SELECT private.get_crew_research() AS payload
  )
  SELECT jsonb_set(
    research_payload.payload,
    '{crew_members}',
    COALESCE(
      (
        SELECT jsonb_agg(
          member.value || jsonb_build_object(
            'salary_per_hour_credits',
            private.crew_salary_per_hour((member.value ->> 'level')::smallint)
          )
        )
        FROM jsonb_array_elements(research_payload.payload -> 'crew_members') AS member(value)
      ),
      '[]'::jsonb
    ),
    true
  )
  FROM research_payload;
$function$;

NOTIFY pgrst, 'reload schema';
