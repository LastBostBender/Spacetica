-- Only the rescue probe is immobilized by an active discovery or tow.
CREATE OR REPLACE FUNCTION private.prevent_rescue_probe_detachment_while_towing()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_ship_id uuid;
  v_player_id uuid;
  v_probe_type text;
BEGIN
  IF TG_OP = 'UPDATE'
     AND OLD.module_id IS NOT DISTINCT FROM NEW.module_id
     AND OLD.probe_instance_id IS NOT DISTINCT FROM NEW.probe_instance_id THEN
    RETURN NEW;
  END IF;

  SELECT probes.ship_id, goods.probe_type
  INTO v_ship_id, v_probe_type
  FROM private.ship_probe_instances probes
  JOIN public.goods goods ON goods.code = probes.probe_code
  WHERE probes.id = OLD.probe_instance_id;

  IF v_ship_id IS NULL OR v_probe_type IS DISTINCT FROM 'rescue' THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;

  SELECT ships.player_id INTO v_player_id
  FROM public.ships ships
  WHERE ships.id = v_ship_id
  FOR UPDATE;

  IF EXISTS (
    SELECT 1 FROM public.ship_rescue_missions r
    WHERE r.status = 'accepted' AND r.rescuer_ship_id = v_ship_id
  ) OR EXISTS (
    SELECT 1 FROM public.planetary_npc_rescue_details d
    WHERE d.target_status = 'towed' AND d.towed_by_ship_id = v_ship_id
  ) OR EXISTS (
    SELECT 1
    FROM public.ship_rescue_mission_acceptances a
    JOIN public.ship_rescue_missions r ON r.id = a.mission_id
    WHERE a.player_id = v_player_id
      AND a.scanned_at IS NOT NULL
      AND r.status = 'available'
      AND r.stranded_at + interval '3 hours' > clock_timestamp()
  ) OR EXISTS (
    SELECT 1
    FROM public.planetary_npc_rescue_details d
    JOIN public.planetary_demand_missions m ON m.id = d.mission_id
    WHERE m.player_id = v_player_id
      AND m.mission_type = 'npc_rescue'
      AND m.status = 'accepted'
      AND d.target_status = 'available'
      AND d.scanned_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'RESCUE_PROBE_LOCKED_WHILE_TOWING'
      USING ERRCODE = '55000';
  END IF;

  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;
