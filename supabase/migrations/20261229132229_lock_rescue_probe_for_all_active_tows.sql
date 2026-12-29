
CREATE OR REPLACE FUNCTION private.prevent_active_npc_rescue_probe_detachment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_ship_id uuid;
BEGIN
  IF TG_OP = 'UPDATE'
     AND OLD.module_id IS NOT DISTINCT FROM NEW.module_id
     AND OLD.probe_instance_id IS NOT DISTINCT FROM NEW.probe_instance_id THEN
    RETURN NEW;
  END IF;

  SELECT probes.ship_id INTO v_ship_id
  FROM private.ship_probe_instances probes
  WHERE probes.id = OLD.probe_instance_id;

  IF v_ship_id IS NULL THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ship_rescue_missions missions
    WHERE missions.status = 'accepted'
      AND missions.rescuer_ship_id = v_ship_id
      AND missions.rescue_return_travel_id IS NULL
  ) OR EXISTS (
    SELECT 1 FROM public.planetary_npc_rescue_details details
    WHERE details.target_status = 'towed'
      AND details.towed_by_ship_id = v_ship_id
  ) THEN
    RAISE EXCEPTION 'RESCUE_PROBE_LOCKED_WHILE_TOWING'
      USING ERRCODE = '55000';
  END IF;

  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;
