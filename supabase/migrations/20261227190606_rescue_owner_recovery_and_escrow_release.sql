-- Refuelling the stranded ship cancels an unfunded/public rescue and returns
-- any reserved reward from escrow to the system treasury.
CREATE OR REPLACE FUNCTION private.recover_ship_rescue_mission_when_owner_refuels()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF OLD.fuel <= 0 AND NEW.fuel > 0 THEN
    UPDATE public.ship_rescue_missions
    SET status = 'recovered',
        recovered_at = clock_timestamp()
    WHERE ship_id = NEW.id
      AND status IN ('pending_funding', 'available', 'recovery_window');
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS recover_ship_rescue_mission_when_owner_refuels ON public.ships;
CREATE TRIGGER recover_ship_rescue_mission_when_owner_refuels
AFTER UPDATE OF fuel ON public.ships
FOR EACH ROW
WHEN (OLD.fuel <= 0 AND NEW.fuel > 0)
EXECUTE FUNCTION private.recover_ship_rescue_mission_when_owner_refuels();
CREATE OR REPLACE FUNCTION private.fund_pending_ship_rescue_missions()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_candidate record;
  v_treasury public.bank_treasuries%ROWTYPE;
  v_stranded_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
  v_now timestamptz := clock_timestamp();
  v_processed integer := 0;
BEGIN
  FOR v_candidate IN
    SELECT r.id, r.ship_id, r.system_x, r.system_y, r.system_z, r.reward_credits, r.stranded_at
    FROM public.ship_rescue_missions r
    WHERE r.status = 'pending_funding'
    ORDER BY r.stranded_at, r.id
    LIMIT 100
  LOOP
    IF v_candidate.stranded_at + interval '3 hours' <= v_now THEN
      UPDATE public.ship_rescue_missions
      SET status = 'available'
      WHERE id = v_candidate.id AND status = 'pending_funding';
      PERFORM private.process_expired_ship_rescue_missions();
      CONTINUE;
    END IF;

    IF v_candidate.reward_credits > 0 THEN
      SELECT * INTO v_treasury
      FROM public.bank_treasuries
      WHERE system_x = v_candidate.system_x
        AND system_y = v_candidate.system_y
        AND system_z = v_candidate.system_z
      FOR UPDATE;
      IF NOT FOUND OR v_treasury.treasury_credits < v_candidate.reward_credits THEN
        CONTINUE;
      END IF;
    END IF;

    SELECT * INTO v_stranded_ship
    FROM public.ships
    WHERE id = v_candidate.ship_id
    FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    IF v_stranded_ship.fuel > 0 THEN
      UPDATE public.ship_rescue_missions
      SET status = 'recovered', recovered_at = v_now
      WHERE id = v_candidate.id AND status = 'pending_funding';
      CONTINUE;
    END IF;

    SELECT * INTO v_mission
    FROM public.ship_rescue_missions
    WHERE id = v_candidate.id
      AND status = 'pending_funding'
      AND stranded_at + interval '3 hours' > v_now
    FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    IF v_mission.reward_credits > 0 THEN
      UPDATE public.bank_treasuries
      SET treasury_credits = treasury_credits - v_mission.reward_credits,
          updated_at = v_now
      WHERE system_x = v_mission.system_x
        AND system_y = v_mission.system_y
        AND system_z = v_mission.system_z;

      INSERT INTO private.system_credit_supply_ledger (
        system_x, system_y, system_z, event_type, channel,
        quantity, gross_credits, treasury_delta_credits, player_delta_credits,
        escrow_delta_credits, credits_created, credits_destroyed, occurred_at, metadata
      )
      VALUES (
        v_mission.system_x, v_mission.system_y, v_mission.system_z,
        'ship_rescue_reward_reserved', 'bank', 0, 0,
        -v_mission.reward_credits, 0, v_mission.reward_credits,
        0, 0, v_now,
        jsonb_build_object('mission_id', v_mission.id, 'escrow_account', 'ship_rescue')
      );
    END IF;

    UPDATE public.ship_rescue_missions
    SET status = 'available',
        reward_reserved_credits = reward_credits
    WHERE id = v_mission.id;

    v_processed := v_processed + 1;
  END LOOP;

  RETURN v_processed;
END;
$function$;


CREATE OR REPLACE FUNCTION private.release_drifted_ship_rescue_reserves()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_candidate record;
  v_treasury public.bank_treasuries%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
  v_now timestamptz := clock_timestamp();
  v_processed integer := 0;
BEGIN
  FOR v_candidate IN
    SELECT r.id, r.system_x, r.system_y, r.system_z
    FROM public.ship_rescue_missions r
    WHERE r.status IN ('drifted', 'recovered') AND r.reward_reserved_credits > 0
    ORDER BY r.drifted_at, r.id
    LIMIT 100
  LOOP
    SELECT * INTO v_treasury
    FROM public.bank_treasuries
    WHERE system_x = v_candidate.system_x
      AND system_y = v_candidate.system_y
      AND system_z = v_candidate.system_z
    FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    SELECT * INTO v_mission
    FROM public.ship_rescue_missions
    WHERE id = v_candidate.id
      AND status IN ('drifted', 'recovered')
      AND reward_reserved_credits > 0
    FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;

    UPDATE public.bank_treasuries
    SET treasury_credits = treasury_credits + v_mission.reward_reserved_credits,
        updated_at = v_now
    WHERE system_x = v_mission.system_x
      AND system_y = v_mission.system_y
      AND system_z = v_mission.system_z;

    INSERT INTO private.system_credit_supply_ledger (
      system_x, system_y, system_z, event_type, channel,
      quantity, gross_credits, treasury_delta_credits, player_delta_credits,
      escrow_delta_credits, credits_created, credits_destroyed, occurred_at, metadata
    )
    VALUES (
      v_mission.system_x, v_mission.system_y, v_mission.system_z,
      'ship_rescue_reward_released', 'bank', 0, 0,
      v_mission.reward_reserved_credits, 0, -v_mission.reward_reserved_credits,
      0, 0, v_now,
      jsonb_build_object('mission_id', v_mission.id, 'escrow_account', 'ship_rescue')
    );

    UPDATE public.ship_rescue_missions
    SET reward_reserved_credits = 0
    WHERE id = v_mission.id;

    v_processed := v_processed + 1;
  END LOOP;
  RETURN v_processed;
END;
$function$;


REVOKE ALL ON FUNCTION private.recover_ship_rescue_mission_when_owner_refuels() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.fund_pending_ship_rescue_missions() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.release_drifted_ship_rescue_reserves() FROM PUBLIC, anon, authenticated;
