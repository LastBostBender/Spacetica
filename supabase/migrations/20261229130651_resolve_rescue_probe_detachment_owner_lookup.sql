CREATE OR REPLACE FUNCTION private.prevent_active_npc_rescue_probe_detachment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_ship_id uuid;
  v_player_id uuid;
BEGIN
  IF TG_OP = 'UPDATE'
     AND OLD.module_id IS NOT DISTINCT FROM NEW.module_id
     AND OLD.probe_instance_id IS NOT DISTINCT FROM NEW.probe_instance_id THEN
    RETURN NEW;
  END IF;

  SELECT probes.ship_id
  INTO v_ship_id
  FROM private.ship_probe_instances AS probes
  WHERE probes.id = OLD.probe_instance_id;

  IF v_ship_id IS NULL THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;

  SELECT ships.player_id
  INTO v_player_id
  FROM public.ships AS ships
  WHERE ships.id = v_ship_id;

  IF EXISTS (
    SELECT 1
    FROM public.goods AS goods
    JOIN public.planetary_demand_missions AS missions
      ON missions.mission_type = 'npc_rescue'
     AND missions.status = 'accepted'
     AND missions.player_id = v_player_id
    JOIN public.planetary_npc_rescue_details AS details
      ON details.mission_id = missions.id
     AND details.target_status IN ('available', 'towed')
    WHERE goods.code = OLD.probe_code
      AND goods.probe_type = 'rescue'
  ) THEN
    RAISE EXCEPTION 'NPC_RESCUE_PROBE_LOCKED'
      USING ERRCODE = '55000';
  END IF;

  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;
