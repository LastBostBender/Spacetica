CREATE OR REPLACE FUNCTION private.guard_ship_module_crew_capacity_before_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_module_crew_capacity integer := 0;
  v_remaining_crew_capacity integer := 0;
  v_occupied_crew integer := 1;
BEGIN
  SELECT COALESCE(c.crew_capacity, 0)
  INTO v_module_crew_capacity
  FROM public.ship_module_catalog AS c
  WHERE c.module_code = OLD.module_code;

  IF v_module_crew_capacity <= 0 THEN
    RETURN OLD;
  END IF;

  SELECT GREATEST(0, COALESCE(SUM(c.crew_capacity), 0))::integer
  INTO v_remaining_crew_capacity
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c
    ON c.module_code = m.module_code
  WHERE m.ship_id = OLD.ship_id
    AND m.id <> OLD.id;

  SELECT 1 + COUNT(*)::integer
  INTO v_occupied_crew
  FROM public.crew_members AS crew
  WHERE crew.assigned_ship_id = OLD.ship_id
    AND crew.status = 'onboard';

  IF v_occupied_crew > v_remaining_crew_capacity THEN
    RAISE EXCEPTION 'MODULE_CREW_CAPACITY_IN_USE'
      USING ERRCODE = '23514';
  END IF;

  RETURN OLD;
END;
$function$;

DROP TRIGGER IF EXISTS guard_ship_module_crew_capacity_before_delete
  ON public.ship_modules;

CREATE TRIGGER guard_ship_module_crew_capacity_before_delete
BEFORE DELETE ON public.ship_modules
FOR EACH ROW
EXECUTE FUNCTION private.guard_ship_module_crew_capacity_before_delete();
