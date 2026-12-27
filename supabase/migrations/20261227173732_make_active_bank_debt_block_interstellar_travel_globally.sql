CREATE OR REPLACE FUNCTION private.has_active_bank_debt(
  p_player_id uuid,
  p_system_x smallint,
  p_system_y smallint,
  p_system_z smallint
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.bank_loans l
    WHERE l.player_id = p_player_id
      AND l.status = 'active'
      AND l.principal_outstanding_credits + l.interest_outstanding_credits > 0
  );
$function$;
