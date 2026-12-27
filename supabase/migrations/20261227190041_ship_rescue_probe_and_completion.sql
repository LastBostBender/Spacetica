-- Rescue probe, probe disposal/removal, funded rescue contracts and towing completion.

-- Preserve acquisition cost on module instances. Legacy instances remain NULL unless
-- their original purchase can be matched unambiguously to a transaction.
ALTER TABLE public.ship_modules
  ADD COLUMN IF NOT EXISTS acquisition_price_credits bigint,
  ADD COLUMN IF NOT EXISTS upgrade_acquisition_price_credits bigint NOT NULL DEFAULT 0
    CHECK (upgrade_acquisition_price_credits >= 0);

ALTER TABLE public.ship_module_inventory
  ADD COLUMN IF NOT EXISTS acquisition_price_credits bigint,
  ADD COLUMN IF NOT EXISTS upgrade_acquisition_price_credits bigint NOT NULL DEFAULT 0
    CHECK (upgrade_acquisition_price_credits >= 0);

UPDATE public.ship_module_inventory i
SET acquisition_price_credits = (t.metadata->>'unit_price_credits')::bigint
FROM public.bank_transactions t
WHERE t.event_type = 'ship_module_purchase'
  AND t.ship_id = i.ship_id
  AND t.metadata->>'module_code' = i.module_code
  AND t.metadata->>'packaged' = 'true'
  AND i.acquisition_price_credits IS NULL
  AND abs(extract(epoch FROM (i.packaged_at - t.created_at))) < 5;

UPDATE public.ship_modules m
SET acquisition_price_credits = (t.metadata->>'unit_price_credits')::bigint
FROM public.bank_transactions t
WHERE t.event_type = 'ship_module_purchase'
  AND t.ship_id = m.ship_id
  AND t.metadata->>'module_code' = m.module_code
  AND t.metadata->>'installed' = 'true'
  AND m.acquisition_price_credits IS NULL
  AND abs(extract(epoch FROM (m.installed_at - t.created_at))) < 5;

CREATE OR REPLACE FUNCTION private.preserve_ship_module_acquisition_value()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_price bigint;
  v_upgrade bigint;
BEGIN
  IF NEW.acquisition_price_credits IS NOT NULL THEN
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'ship_modules' THEN
    SELECT i.acquisition_price_credits, i.upgrade_acquisition_price_credits
    INTO v_price, v_upgrade
    FROM public.ship_module_inventory i
    WHERE i.id = NEW.id AND i.ship_id = NEW.ship_id;
  ELSE
    SELECT m.acquisition_price_credits, m.upgrade_acquisition_price_credits
    INTO v_price, v_upgrade
    FROM public.ship_modules m
    WHERE m.id = NEW.id AND m.ship_id = NEW.ship_id;
  END IF;

  NEW.acquisition_price_credits := v_price;
  NEW.upgrade_acquisition_price_credits := COALESCE(v_upgrade, NEW.upgrade_acquisition_price_credits, 0);
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS preserve_ship_module_value_on_install ON public.ship_modules;
CREATE TRIGGER preserve_ship_module_value_on_install
BEFORE INSERT ON public.ship_modules
FOR EACH ROW EXECUTE FUNCTION private.preserve_ship_module_acquisition_value();

DROP TRIGGER IF EXISTS preserve_ship_module_value_on_package ON public.ship_module_inventory;
CREATE TRIGGER preserve_ship_module_value_on_package
BEFORE INSERT ON public.ship_module_inventory
FOR EACH ROW EXECUTE FUNCTION private.preserve_ship_module_acquisition_value();

CREATE OR REPLACE FUNCTION private.record_ship_module_purchase_value()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_code text;
  v_price bigint;
BEGIN
  IF NEW.event_type <> 'ship_module_purchase' THEN
    RETURN NEW;
  END IF;

  v_code := NEW.metadata->>'module_code';
  v_price := COALESCE(
    NULLIF(NEW.metadata->>'unit_price_credits', '')::bigint,
    NEW.amount_credits::bigint
  );

  IF v_code IS NULL OR v_price IS NULL OR v_price <= 0 THEN
    RETURN NEW;
  END IF;

  IF COALESCE((NEW.metadata->>'installed')::boolean, false) THEN
    UPDATE public.ship_modules m
    SET acquisition_price_credits = v_price
    WHERE m.id = (
      SELECT candidate.id
      FROM public.ship_modules candidate
      WHERE candidate.ship_id = NEW.ship_id
        AND candidate.module_code = v_code
        AND candidate.acquisition_price_credits IS NULL
      ORDER BY candidate.installed_at DESC, candidate.id DESC
      LIMIT 1
    );
  ELSE
    UPDATE public.ship_module_inventory i
    SET acquisition_price_credits = v_price
    WHERE i.id = (
      SELECT candidate.id
      FROM public.ship_module_inventory candidate
      WHERE candidate.ship_id = NEW.ship_id
        AND candidate.module_code = v_code
        AND candidate.acquisition_price_credits IS NULL
      ORDER BY candidate.packaged_at DESC, candidate.id DESC
      LIMIT 1
    );
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS record_ship_module_purchase_value ON public.bank_transactions;
CREATE TRIGGER record_ship_module_purchase_value
AFTER INSERT ON public.bank_transactions
FOR EACH ROW EXECUTE FUNCTION private.record_ship_module_purchase_value();

-- A generation-I rescue probe uses the existing MDAS instance model. Its acquisition
-- price matches the existing generation-I analysis probe (30,000 reference credits).
INSERT INTO public.goods (
  code, name, branch, cargo_volume_m3, reference_price_credits, functional_type,
  fuel_type, sales_channel, category, food_units_per_item, water_units_per_item,
  generation, physical_state, quantity_unit, bulk_density_kg_m3, probe_type,
  discovery_class, market_buyable, food_auto_priority, mineral_rarity
)
SELECT
  'rescue_probe', 'Sonda de exploración y rescate', branch, cargo_volume_m3,
  30000, functional_type, fuel_type, sales_channel, category,
  food_units_per_item, water_units_per_item, generation, physical_state,
  quantity_unit, bulk_density_kg_m3, 'rescue', NULL, market_buyable,
  food_auto_priority, mineral_rarity
FROM public.goods
WHERE code = 'analysis_probe'
ON CONFLICT (code) DO UPDATE
SET name = EXCLUDED.name,
    branch = EXCLUDED.branch,
    cargo_volume_m3 = EXCLUDED.cargo_volume_m3,
    reference_price_credits = EXCLUDED.reference_price_credits,
    functional_type = EXCLUDED.functional_type,
    fuel_type = EXCLUDED.fuel_type,
    sales_channel = EXCLUDED.sales_channel,
    category = EXCLUDED.category,
    generation = EXCLUDED.generation,
    physical_state = EXCLUDED.physical_state,
    quantity_unit = EXCLUDED.quantity_unit,
    probe_type = EXCLUDED.probe_type,
    market_buyable = EXCLUDED.market_buyable;

INSERT INTO private.probe_specifications (
  probe_code, life_capacity_cycles, payload_capacity_m3, sampling_interval_seconds
)
VALUES ('rescue_probe', 50, 2, 180)
ON CONFLICT (probe_code) DO UPDATE
SET life_capacity_cycles = EXCLUDED.life_capacity_cycles,
    payload_capacity_m3 = EXCLUDED.payload_capacity_m3,
    sampling_interval_seconds = EXCLUDED.sampling_interval_seconds,
    updated_at = clock_timestamp();

UPDATE public.ship_module_catalog c
SET properties = jsonb_set(
  c.properties,
  '{supported_probe_types}',
  CASE
    WHEN COALESCE(c.properties->'supported_probe_types', '[]'::jsonb) ? 'rescue'
      THEN COALESCE(c.properties->'supported_probe_types', '[]'::jsonb)
    ELSE COALESCE(c.properties->'supported_probe_types', '[]'::jsonb) || '["rescue"]'::jsonb
  END,
  true
)
WHERE c.family = 'mdas';

-- Rescue probe is a locator, not a sampling probe; deployment is prohibited server-side.
CREATE OR REPLACE FUNCTION private.prevent_rescue_probe_deployment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF NEW.status = 'deployed'
     AND EXISTS (
       SELECT 1 FROM public.goods g
       WHERE g.code = NEW.probe_code AND g.probe_type = 'rescue'
     ) THEN
    RAISE EXCEPTION 'RESCUE_PROBE_CANNOT_BE_DEPLOYED' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS prevent_rescue_probe_deployment ON private.ship_probe_instances;
CREATE TRIGGER prevent_rescue_probe_deployment
BEFORE INSERT OR UPDATE OF status ON private.ship_probe_instances
FOR EACH ROW EXECUTE FUNCTION private.prevent_rescue_probe_deployment();

-- Explicit disposal destroys probe contents; it never transfers them to ship inventory.
CREATE OR REPLACE FUNCTION private.discard_probe_contents(p_probe_instance_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_probe private.ship_probe_instances%ROWTYPE;
  v_discarded integer;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_probe
  FROM private.ship_probe_instances
  WHERE id = p_probe_instance_id
    AND ship_id = v_ship.id
    AND status IN ('integrated', 'stored')
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PROBE_MUST_BE_RECOVERED_BEFORE_DISCARD' USING ERRCODE = '23514';
  END IF;

  DELETE FROM private.ship_probe_contents
  WHERE probe_instance_id = v_probe.id;
  GET DIAGNOSTICS v_discarded = ROW_COUNT;

  RETURN jsonb_build_object(
    'probe_instance_id', v_probe.id,
    'discarded_content_entries', v_discarded,
    'contents_destroyed', true
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.uninstall_probe_from_mdas(p_probe_instance_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_probe private.ship_probe_instances%ROWTYPE;
  v_module_id uuid;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT p.* INTO v_probe
  FROM private.ship_probe_instances p
  JOIN public.ship_mdas_probe_slots slots ON slots.probe_instance_id = p.id
  JOIN public.ship_modules modules ON modules.id = slots.module_id
  WHERE p.id = p_probe_instance_id
    AND p.ship_id = v_ship.id
    AND p.status = 'integrated'
    AND modules.ship_id = v_ship.id
  FOR UPDATE OF p;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'INTEGRATED_PROBE_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_probe.remaining_life_cycles > 0
     AND EXISTS (
       SELECT 1 FROM private.ship_probe_contents contents
       WHERE contents.probe_instance_id = v_probe.id
     ) THEN
    RAISE EXCEPTION 'PROBE_MUST_BE_EMPTY_OR_BROKEN_TO_UNINSTALL'
      USING ERRCODE = '23514';
  END IF;

  SELECT slots.module_id INTO v_module_id
  FROM public.ship_mdas_probe_slots slots
  WHERE slots.probe_instance_id = v_probe.id;

  DELETE FROM public.ship_mdas_probe_slots
  WHERE probe_instance_id = v_probe.id;

  UPDATE private.ship_probe_instances
  SET status = 'stored',
      updated_at = clock_timestamp()
  WHERE id = v_probe.id;

  RETURN jsonb_build_object(
    'probe_instance_id', v_probe.id,
    'module_id', v_module_id,
    'status', 'stored'
  );
END;
$function$;

-- A rescue contract is not published until its reward is funded by the system treasury.
ALTER TABLE public.ship_rescue_missions
  ADD COLUMN IF NOT EXISTS reward_reserved_credits bigint NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS rescuer_ship_id uuid REFERENCES public.ships(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS rescue_return_travel_id uuid REFERENCES public.ship_interplanetary_travels(id) ON DELETE SET NULL,
  ADD CONSTRAINT ship_rescue_missions_reward_reserve_check
    CHECK (reward_reserved_credits >= 0 AND reward_reserved_credits <= reward_credits);

ALTER TABLE public.ship_interplanetary_travels
  ADD COLUMN IF NOT EXISTS rescue_mission_id uuid REFERENCES public.ship_rescue_missions(id) ON DELETE SET NULL;

ALTER TABLE public.ship_rescue_missions
  DROP CONSTRAINT ship_rescue_missions_resolution_state,
  ADD CONSTRAINT ship_rescue_missions_resolution_state CHECK (
    (
      (accepted_by_player_id IS NULL AND accepted_at IS NULL)
      OR (accepted_by_player_id IS NOT NULL AND accepted_at IS NOT NULL)
    )
    AND (
      (
        status IN ('available', 'pending_funding', 'recovery_window')
        AND accepted_by_player_id IS NULL
        AND rescued_at IS NULL
        AND rescued_by_player_id IS NULL
        AND drifted_at IS NULL
        AND drifted_planet_number IS NULL
        AND recovered_at IS NULL
      )
      OR (
        status = 'accepted'
        AND accepted_by_player_id IS NOT NULL
        AND rescued_at IS NULL
        AND rescued_by_player_id IS NULL
        AND drifted_at IS NULL
        AND drifted_planet_number IS NULL
        AND recovered_at IS NULL
      )
      OR (
        status = 'rescued'
        AND accepted_by_player_id IS NOT NULL
        AND rescued_at IS NOT NULL
        AND rescued_by_player_id IS NOT NULL
        AND drifted_at IS NULL
        AND drifted_planet_number IS NULL
        AND recovered_at IS NULL
      )
      OR (
        status = 'drifted'
        AND rescued_at IS NULL
        AND rescued_by_player_id IS NULL
        AND drifted_at IS NOT NULL
        AND drifted_planet_number IS NOT NULL
        AND recovered_at IS NULL
      )
      OR (
        status = 'recovered'
        AND rescued_at IS NULL
        AND rescued_by_player_id IS NULL
        AND drifted_at IS NULL
        AND drifted_planet_number IS NULL
        AND recovered_at IS NOT NULL
      )
    )
  );

CREATE OR REPLACE FUNCTION private.prepare_ship_rescue_reward()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_installed_value numeric := 0;
BEGIN
  IF NEW.status <> 'available' THEN
    RETURN NEW;
  END IF;

  SELECT COALESCE(SUM(
    COALESCE(m.acquisition_price_credits, 0)
    + COALESCE(m.upgrade_acquisition_price_credits, 0)
  ), 0)
  INTO v_installed_value
  FROM public.ship_modules m
  WHERE m.ship_id = NEW.ship_id;

  NEW.reward_credits := round(v_installed_value * 0.30)::bigint;
  NEW.reward_reserved_credits := 0;
  NEW.status := 'pending_funding';
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS prepare_ship_rescue_reward ON public.ship_rescue_missions;
CREATE TRIGGER prepare_ship_rescue_reward
BEFORE INSERT ON public.ship_rescue_missions
FOR EACH ROW EXECUTE FUNCTION private.prepare_ship_rescue_reward();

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
    WHERE r.status = 'drifted' AND r.reward_reserved_credits > 0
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
      AND status = 'drifted'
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

CREATE OR REPLACE FUNCTION private.dock_ship_rescue_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.ship_mdas_probe_slots slots
    JOIN private.ship_probe_instances probes ON probes.id = slots.probe_instance_id
    JOIN public.goods g ON g.code = probes.probe_code
    JOIN public.ship_modules modules ON modules.id = slots.module_id
    WHERE modules.ship_id = v_ship.id
      AND g.probe_type = 'rescue'
      AND probes.status = 'integrated'
  ) THEN
    RAISE EXCEPTION 'RESCUE_PROBE_REQUIRED' USING ERRCODE = '55000';
  END IF;

  SELECT * INTO v_mission
  FROM public.ship_rescue_missions
  WHERE id = p_mission_id
    AND status = 'available'
    AND system_x = v_ship.x
    AND system_y = v_ship.y
    AND system_z = v_ship.z
    AND reference_planet_number = v_ship.planet_number
    AND stranded_player_id <> v_user_id
    AND stranded_at + interval '3 hours' > clock_timestamp()
    AND EXISTS (
      SELECT 1 FROM public.ship_rescue_mission_acceptances a
      WHERE a.mission_id = p_mission_id AND a.player_id = v_user_id
    )
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESCUE_MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED' USING ERRCODE = '55000';
  END IF;

  IF v_ship.local_zone_side IS DISTINCT FROM v_mission.side
     OR v_ship.local_zone_coordinate IS DISTINCT FROM v_mission.coordinate
     OR v_ship.local_zone_trip_id IS NULL
     OR EXISTS (
       SELECT 1 FROM public.ship_interplanetary_travels t
       WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
     )
     OR EXISTS (
       SELECT 1 FROM public.ship_planetary_travels t
       WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
     ) THEN
    RAISE EXCEPTION 'RESCUE_COORDINATE_NOT_REACHED' USING ERRCODE = '55000';
  END IF;

  UPDATE public.ship_rescue_missions
  SET status = 'accepted',
      accepted_by_player_id = v_user_id,
      accepted_at = clock_timestamp(),
      rescuer_ship_id = v_ship.id
  WHERE id = v_mission.id;

  RETURN jsonb_build_object(
    'mission_id', v_mission.id,
    'rescuer_ship_id', v_ship.id,
    'towing', true
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.start_ship_rescue_return(p_mission_id uuid)
RETURNS public.ship_interplanetary_travels
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
  v_trip public.ship_interplanetary_travels%ROWTYPE;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_mission
  FROM public.ship_rescue_missions
  WHERE id = p_mission_id
    AND status = 'accepted'
    AND accepted_by_player_id = v_user_id
    AND rescuer_ship_id = v_ship.id
    AND rescue_return_travel_id IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESCUE_NOT_READY_TO_RETURN' USING ERRCODE = '55000';
  END IF;

  v_trip := private.start_interplanetary_return();

  UPDATE public.ship_interplanetary_travels
  SET rescue_mission_id = v_mission.id
  WHERE id = v_trip.id
  RETURNING * INTO v_trip;

  UPDATE public.ship_rescue_missions
  SET rescue_return_travel_id = v_trip.id
  WHERE id = v_mission.id;

  RETURN v_trip;
END;
$function$;

CREATE OR REPLACE FUNCTION private.complete_ship_rescue_on_arrival()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_mission public.ship_rescue_missions%ROWTYPE;
  v_rescuer public.ships%ROWTYPE;
  v_now timestamptz := clock_timestamp();
  v_reward bigint;
BEGIN
  IF NEW.status <> 'arrived'
     OR NEW.rescue_mission_id IS NULL
     OR OLD.status = 'arrived' THEN
    RETURN NEW;
  END IF;

  SELECT * INTO v_mission
  FROM public.ship_rescue_missions
  WHERE id = NEW.rescue_mission_id
    AND status = 'accepted'
    AND rescuer_ship_id = NEW.ship_id
    AND rescue_return_travel_id = NEW.id
  FOR UPDATE;
  IF NOT FOUND THEN
    RETURN NEW;
  END IF;

  SELECT * INTO v_rescuer
  FROM public.ships
  WHERE id = NEW.ship_id;
  IF NOT FOUND THEN
    RETURN NEW;
  END IF;

  v_reward := v_mission.reward_reserved_credits;

  UPDATE public.ships
  SET x = v_rescuer.x,
      y = v_rescuer.y,
      z = v_rescuer.z,
      planet_number = v_rescuer.planet_number,
      space_x = NULL,
      space_y = NULL,
      local_zone_side = NULL,
      local_zone_coordinate = NULL,
      local_zone_trip_id = NULL
  WHERE id = v_mission.ship_id;

  UPDATE public.ship_rescue_missions
  SET status = 'rescued',
      rescued_at = v_now,
      rescued_by_player_id = v_mission.accepted_by_player_id,
      reward_reserved_credits = 0
  WHERE id = v_mission.id;

  IF v_reward > 0 THEN
    UPDATE public.ships
    SET credits = credits + v_reward
    WHERE id = NEW.ship_id;

    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id, event_type,
      amount_credits, treasury_delta_credits, ship_delta_credits, metadata, created_at
    )
    VALUES (
      v_rescuer.x, v_rescuer.y, v_rescuer.z,
      v_mission.accepted_by_player_id, v_rescuer.id, 'mission_reward',
      v_reward, 0, v_reward,
      jsonb_build_object('source', 'ship_rescue', 'mission_id', v_mission.id),
      v_now
    );

    INSERT INTO private.system_credit_supply_ledger (
      system_x, system_y, system_z, event_type, channel,
      player_id, ship_id, quantity, gross_credits,
      treasury_delta_credits, player_delta_credits, escrow_delta_credits,
      credits_created, credits_destroyed, occurred_at, metadata
    )
    VALUES (
      v_rescuer.x, v_rescuer.y, v_rescuer.z, 'ship_rescue_reward_paid', 'bank',
      v_mission.accepted_by_player_id, v_rescuer.id, 0, 0,
      0, v_reward, -v_reward, 0, 0, v_now,
      jsonb_build_object('mission_id', v_mission.id, 'escrow_account', 'ship_rescue')
    );
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS complete_ship_rescue_on_arrival ON public.ship_interplanetary_travels;
CREATE TRIGGER complete_ship_rescue_on_arrival
AFTER UPDATE OF status ON public.ship_interplanetary_travels
FOR EACH ROW EXECUTE FUNCTION private.complete_ship_rescue_on_arrival();

CREATE OR REPLACE FUNCTION private.get_ship_rescue_missions_board()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_has_rescue_probe boolean := false;
  v_available jsonb;
  v_active jsonb;
  v_targets jsonb;
  v_stranded_ship_position jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE player_id = v_user_id
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.ship_mdas_probe_slots slots
    JOIN private.ship_probe_instances probes ON probes.id = slots.probe_instance_id
    JOIN public.goods g ON g.code = probes.probe_code
    JOIN public.ship_modules modules ON modules.id = slots.module_id
    WHERE modules.ship_id = v_ship.id
      AND g.probe_type = 'rescue'
      AND probes.status = 'integrated'
  ) INTO v_has_rescue_probe;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'ship_name', stranded_ship.name,
    'captain_name', COALESCE(NULLIF(btrim(stranded_captain.username), ''), 'Capitán'),
    'reference_planet_number', r.reference_planet_number,
    'reference_planet_name', reference_planet.name,
    'coordinate', r.coordinate,
    'side', r.side,
    'stranded_at', r.stranded_at,
    'deadline_at', r.stranded_at + interval '3 hours',
    'reward_credits', r.reward_credits
  ) ORDER BY r.stranded_at, r.id), '[]'::jsonb)
  INTO v_available
  FROM public.ship_rescue_missions r
  JOIN public.ships stranded_ship ON stranded_ship.id = r.ship_id
  LEFT JOIN public.profiles stranded_captain ON stranded_captain.id = r.stranded_player_id
  JOIN public.planets reference_planet
    ON reference_planet.system_x = r.system_x
   AND reference_planet.system_y = r.system_y
   AND reference_planet.system_z = r.system_z
   AND reference_planet.planet_number = r.reference_planet_number
  WHERE r.status = 'available'
    AND r.stranded_player_id <> v_user_id
    AND r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
    AND r.stranded_at + interval '3 hours' > clock_timestamp()
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_rescue_mission_acceptances a
      WHERE a.mission_id = r.id AND a.player_id = v_user_id
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_rescue_mission_rejections x
      WHERE x.mission_id = r.id AND x.player_id = v_user_id
    );

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'ship_name', stranded_ship.name,
    'captain_name', COALESCE(NULLIF(btrim(stranded_captain.username), ''), 'Capitán'),
    'reference_planet_number', r.reference_planet_number,
    'reference_planet_name', reference_planet.name,
    'coordinate', r.coordinate,
    'side', r.side,
    'stranded_at', r.stranded_at,
    'deadline_at', r.stranded_at + interval '3 hours',
    'reward_credits', r.reward_credits,
    'accepted_at', a.accepted_at,
    'can_dock', (
      r.status = 'available'
      AND v_has_rescue_probe
      AND v_ship.planet_number = r.reference_planet_number
      AND v_ship.local_zone_side = r.side
      AND v_ship.local_zone_coordinate = r.coordinate
      AND v_ship.local_zone_trip_id IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM public.ship_interplanetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
      AND NOT EXISTS (SELECT 1 FROM public.ship_planetary_travels t WHERE t.ship_id=v_ship.id AND t.completed_at IS NULL)
    ),
    'towing', r.status = 'accepted'
  ) ORDER BY COALESCE(a.accepted_at, r.accepted_at), r.stranded_at, r.id), '[]'::jsonb)
  INTO v_active
  FROM public.ship_rescue_missions r
  JOIN public.ships stranded_ship ON stranded_ship.id = r.ship_id
  LEFT JOIN public.profiles stranded_captain ON stranded_captain.id = r.stranded_player_id
  JOIN public.planets reference_planet
    ON reference_planet.system_x = r.system_x
   AND reference_planet.system_y = r.system_y
   AND reference_planet.system_z = r.system_z
   AND reference_planet.planet_number = r.reference_planet_number
  LEFT JOIN public.ship_rescue_mission_acceptances a
    ON a.mission_id = r.id AND a.player_id = v_user_id
  WHERE r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
    AND r.stranded_player_id <> v_user_id
    AND r.stranded_at + interval '3 hours' > clock_timestamp()
    AND (
      (r.status = 'available' AND a.mission_id IS NOT NULL)
      OR (r.status = 'accepted' AND r.accepted_by_player_id = v_user_id)
    );

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'coordinate', r.coordinate,
    'side', r.side,
    'reference_planet_number', r.reference_planet_number
  ) ORDER BY r.stranded_at, r.id), '[]'::jsonb)
  INTO v_targets
  FROM public.ship_rescue_missions r
  JOIN public.ship_rescue_mission_acceptances a
    ON a.mission_id = r.id AND a.player_id = v_user_id
  WHERE v_has_rescue_probe
    AND r.status = 'available'
    AND r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
    AND r.stranded_at + interval '3 hours' > clock_timestamp();

  IF v_ship.fuel <= 0 THEN
    SELECT jsonb_build_object(
      'reference_planet_number', r.reference_planet_number,
      'reference_planet_name', reference_planet.name,
      'coordinate', r.coordinate,
      'side', r.side,
      'stranded_at', r.stranded_at,
      'deadline_at', r.stranded_at + interval '3 hours'
    )
    INTO v_stranded_ship_position
    FROM public.ship_rescue_missions r
    JOIN public.planets reference_planet
      ON reference_planet.system_x = r.system_x
     AND reference_planet.system_y = r.system_y
     AND reference_planet.system_z = r.system_z
     AND reference_planet.planet_number = r.reference_planet_number
    WHERE r.ship_id = v_ship.id
      AND r.stranded_player_id = v_user_id
      AND r.system_x = v_ship.x AND r.system_y = v_ship.y AND r.system_z = v_ship.z
      AND r.status IN ('available', 'pending_funding', 'recovery_window')
      AND r.rescued_at IS NULL AND r.drifted_at IS NULL AND r.recovered_at IS NULL
      AND r.stranded_at + interval '3 hours' > clock_timestamp()
    ORDER BY r.stranded_at DESC, r.id DESC
    LIMIT 1;
  END IF;

  RETURN jsonb_build_object(
    'available_rescue_missions', v_available,
    'active_rescue_missions', v_active,
    'rescue_probe_installed', v_has_rescue_probe,
    'rescue_targets', v_targets,
    'stranded_ship_position', v_stranded_ship_position
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.start_ship_rescue_return(p_mission_id uuid)
RETURNS public.ship_interplanetary_travels
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_mission public.ship_rescue_missions%ROWTYPE;
  v_trip public.ship_interplanetary_travels%ROWTYPE;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO v_ship FROM public.ships WHERE player_id = v_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT * INTO v_mission
  FROM public.ship_rescue_missions
  WHERE id = p_mission_id
    AND status = 'accepted'
    AND accepted_by_player_id = v_user_id
    AND rescuer_ship_id = v_ship.id
    AND rescue_return_travel_id IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'RESCUE_NOT_READY_TO_RETURN' USING ERRCODE = '55000'; END IF;

  v_trip := private.start_interplanetary_return();

  UPDATE public.ship_interplanetary_travels
  SET rescue_mission_id = v_mission.id
  WHERE id = v_trip.id
  RETURNING * INTO v_trip;

  UPDATE public.ship_rescue_missions
  SET rescue_return_travel_id = v_trip.id
  WHERE id = v_mission.id;

  RETURN v_trip;
END;
$function$;

CREATE OR REPLACE FUNCTION public.discard_probe_contents(p_probe_instance_id uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$ SELECT private.discard_probe_contents(p_probe_instance_id); $function$;

CREATE OR REPLACE FUNCTION public.uninstall_probe_from_mdas(p_probe_instance_id uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$ SELECT private.uninstall_probe_from_mdas(p_probe_instance_id); $function$;

CREATE OR REPLACE FUNCTION public.dock_ship_rescue_mission(p_mission_id uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$ SELECT private.dock_ship_rescue_mission(p_mission_id); $function$;

CREATE OR REPLACE FUNCTION public.start_ship_rescue_return(p_mission_id uuid)
RETURNS public.ship_interplanetary_travels LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$ SELECT private.start_ship_rescue_return(p_mission_id); $function$;

REVOKE ALL ON FUNCTION private.preserve_ship_module_acquisition_value() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.record_ship_module_purchase_value() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.prevent_rescue_probe_deployment() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.prepare_ship_rescue_reward() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.fund_pending_ship_rescue_missions() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.release_drifted_ship_rescue_reserves() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.discard_probe_contents(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.uninstall_probe_from_mdas(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.dock_ship_rescue_mission(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.start_ship_rescue_return(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.complete_ship_rescue_on_arrival() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.get_ship_rescue_missions_board() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.discard_probe_contents(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.uninstall_probe_from_mdas(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dock_ship_rescue_mission(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.start_ship_rescue_return(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.discard_probe_contents(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.uninstall_probe_from_mdas(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dock_ship_rescue_mission(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_ship_rescue_return(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_ship_rescue_missions_board() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_ship_rescue_missions_board() TO authenticated;

SELECT cron.unschedule(jobid)
FROM cron.job
WHERE jobname IN (
  'spacetica-fund-ship-rescue-missions',
  'spacetica-release-ship-rescue-reserves'
);

SELECT cron.schedule(
  'spacetica-fund-ship-rescue-missions',
  '5 seconds',
  'SELECT private.fund_pending_ship_rescue_missions();'
);

SELECT cron.schedule(
  'spacetica-release-ship-rescue-reserves',
  '5 seconds',
  'SELECT private.release_drifted_ship_rescue_reserves();'
);
