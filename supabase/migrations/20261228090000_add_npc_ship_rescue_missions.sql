-- NPC ship rescues are a subtype of the existing optional mission board.
ALTER TABLE public.planetary_demand_missions
  ADD COLUMN mission_type text NOT NULL DEFAULT 'demand'
    CHECK (mission_type IN ('demand', 'npc_rescue')),
  ALTER COLUMN good_code DROP NOT NULL,
  ALTER COLUMN quantity SET DEFAULT 0;

ALTER TABLE public.planetary_demand_missions
  DROP CONSTRAINT planetary_demand_missions_quantity_check,
  DROP CONSTRAINT planetary_demand_missions_delivery_check,
  DROP CONSTRAINT planetary_demand_missions_status_check,
  DROP CONSTRAINT planetary_demand_missions_state_check,
  ADD CONSTRAINT planetary_demand_missions_quantity_by_type_check
    CHECK (
      (mission_type = 'demand' AND good_code IS NOT NULL AND quantity > 0)
      OR (mission_type = 'npc_rescue' AND good_code IS NULL AND quantity = 0 AND delivered_quantity = 0)
    ),
  ADD CONSTRAINT planetary_demand_missions_delivery_check
    CHECK (delivered_quantity >= 0 AND delivered_quantity <= quantity),
  ADD CONSTRAINT planetary_demand_missions_status_check
    CHECK (status IN ('available', 'accepted', 'completed')),
  ADD CONSTRAINT planetary_demand_missions_state_check
    CHECK (
      (
        mission_type = 'demand'
        AND (
          (status = 'available' AND player_id IS NULL AND accepted_at IS NULL
            AND delivered_quantity = 0 AND reward_reserved_credits = 0)
          OR
          (status = 'accepted' AND player_id IS NOT NULL AND accepted_at IS NOT NULL)
        )
      )
      OR
      (
        mission_type = 'npc_rescue'
        AND (
          (status = 'available' AND player_id IS NULL AND accepted_at IS NULL
            AND reward_reserved_credits = reward_credits)
          OR
          (status = 'accepted' AND player_id IS NOT NULL AND accepted_at IS NOT NULL
            AND reward_reserved_credits = reward_credits)
          OR
          (status = 'completed' AND player_id IS NOT NULL AND accepted_at IS NOT NULL
            AND reward_reserved_credits = 0)
        )
      )
    );

CREATE UNIQUE INDEX planetary_npc_rescue_one_available_per_system_idx
  ON public.planetary_demand_missions(system_x, system_y, system_z)
  WHERE mission_type = 'npc_rescue' AND status = 'available';

CREATE INDEX planetary_npc_rescue_active_player_idx
  ON public.planetary_demand_missions(player_id, accepted_at, id)
  WHERE mission_type = 'npc_rescue' AND status = 'accepted';

CREATE TABLE public.planetary_npc_rescue_details (
  mission_id uuid PRIMARY KEY
    REFERENCES public.planetary_demand_missions(id) ON DELETE CASCADE,
  ship_name text NOT NULL CHECK (btrim(ship_name) <> ''),
  generation smallint NOT NULL CHECK (generation BETWEEN 1 AND 5),
  hull_integrity numeric(5,2) NOT NULL CHECK (hull_integrity BETWEEN 0 AND 100),
  condition_class text NOT NULL CHECK (condition_class IN ('operational', 'damaged', 'critical')),
  reference_planet_number smallint NOT NULL,
  side text NOT NULL CHECK (side IN ('inner', 'outer')),
  coordinate text NOT NULL CHECK (coordinate ~ '^[A-F]([1-9]|1[0-2])$'),
  distance_multiplier numeric(3,2) NOT NULL CHECK (distance_multiplier IN (1.00, 1.25, 1.50)),
  condition_multiplier numeric(3,2) NOT NULL CHECK (condition_multiplier IN (1.00, 1.30, 1.60)),
  target_status text NOT NULL DEFAULT 'available'
    CHECK (target_status IN ('available', 'towed', 'rescued')),
  towed_by_ship_id uuid REFERENCES public.ships(id) ON DELETE SET NULL,
  towed_at timestamptz,
  rescue_trip_id uuid REFERENCES public.ship_interplanetary_travels(id) ON DELETE SET NULL,
  completed_at timestamptz,
  CONSTRAINT planetary_npc_rescue_reference_planet_fkey
    FOREIGN KEY (reference_planet_number)
    REFERENCES public.planets(planet_number) DEFERRABLE INITIALLY DEFERRED,
  CONSTRAINT planetary_npc_rescue_towing_state_check CHECK (
    (target_status = 'available' AND towed_by_ship_id IS NULL AND towed_at IS NULL
      AND rescue_trip_id IS NULL AND completed_at IS NULL)
    OR
    (target_status = 'towed' AND towed_by_ship_id IS NOT NULL AND towed_at IS NOT NULL
      AND completed_at IS NULL)
    OR
    (target_status = 'rescued' AND towed_by_ship_id IS NOT NULL AND towed_at IS NOT NULL
      AND completed_at IS NOT NULL)
  )
);

-- Replace the single-column planet reference above with a system-scoped FK.
ALTER TABLE public.planetary_npc_rescue_details
  DROP CONSTRAINT planetary_npc_rescue_reference_planet_fkey,
  ADD CONSTRAINT planetary_npc_rescue_reference_planet_fkey
    FOREIGN KEY (mission_id, reference_planet_number)
    REFERENCES public.planetary_demand_missions(id, destination_planet)
    DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE public.ship_interplanetary_travels
  ADD COLUMN npc_rescue_mission_id uuid
    REFERENCES public.planetary_demand_missions(id) ON DELETE SET NULL;

CREATE UNIQUE INDEX ship_interplanetary_travels_npc_rescue_mission_idx
  ON public.ship_interplanetary_travels(npc_rescue_mission_id)
  WHERE npc_rescue_mission_id IS NOT NULL;

CREATE OR REPLACE FUNCTION private.create_planetary_npc_rescue_mission(
  p_system_x smallint,
  p_system_y smallint,
  p_system_z smallint
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_treasury public.bank_treasuries%ROWTYPE;
  v_planet public.planets%ROWTYPE;
  v_mission_id uuid;
  v_generation smallint;
  v_hull_integrity numeric(5,2);
  v_condition text;
  v_condition_multiplier numeric(3,2);
  v_distance_multiplier numeric(3,2);
  v_roll double precision;
  v_column integer;
  v_row integer;
  v_steps integer;
  v_coordinate text;
  v_side text;
  v_base bigint;
  v_reward bigint;
  v_ship_name text;
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.planetary_demand_missions m
    WHERE m.system_x = p_system_x AND m.system_y = p_system_y
      AND m.system_z = p_system_z
      AND m.mission_type = 'npc_rescue' AND m.status = 'available'
  ) THEN
    RETURN NULL;
  END IF;

  SELECT t.* INTO v_treasury
  FROM public.bank_treasuries t
  WHERE t.system_x = p_system_x AND t.system_y = p_system_y
    AND t.system_z = p_system_z
  FOR UPDATE;
  IF NOT FOUND THEN RETURN NULL; END IF;

  SELECT p.* INTO v_planet
  FROM public.planets p
  WHERE p.system_x = p_system_x AND p.system_y = p_system_y
    AND p.system_z = p_system_z
  ORDER BY random()
  LIMIT 1;
  IF NOT FOUND THEN RETURN NULL; END IF;

  v_generation := (1 + floor(random() * 5))::smallint;
  v_roll := random();
  IF v_roll < 0.50 THEN
    v_condition := 'operational';
    v_hull_integrity := 100;
    v_condition_multiplier := 1.00;
  ELSIF v_roll < 0.85 THEN
    v_condition := 'damaged';
    v_hull_integrity := 55;
    v_condition_multiplier := 1.30;
  ELSE
    v_condition := 'critical';
    v_hull_integrity := 20;
    v_condition_multiplier := 1.60;
  END IF;

  v_column := floor(random() * 6)::integer + 1;
  v_row := floor(random() * 12)::integer + 1;
  v_coordinate := chr(64 + v_column) || v_row::text;
  v_side := CASE WHEN v_row <= 6 THEN 'inner' ELSE 'outer' END;
  v_steps := 1
    + LEAST(ABS(v_column - 3), ABS(v_column - 4))
    + LEAST(ABS(v_row - 6), ABS(v_row - 7));
  v_distance_multiplier := CASE
    WHEN v_steps <= 2 THEN 1.00
    WHEN v_steps = 3 THEN 1.25
    ELSE 1.50
  END;

  v_base := CASE v_generation
    WHEN 1 THEN 5000
    WHEN 2 THEN 12000
    WHEN 3 THEN 25000
    WHEN 4 THEN 50000
    ELSE 100000
  END;
  v_reward := round(
    v_base::numeric * v_distance_multiplier * v_condition_multiplier
  )::bigint;
  v_reward := GREATEST(
    round(v_base * 0.75)::bigint,
    LEAST(round(v_base * 2.40)::bigint, v_reward)
  );
  IF v_treasury.treasury_credits < v_reward THEN RETURN NULL; END IF;

  v_ship_name := (ARRAY[
    'Carguero Nébula', 'Mercante Orfeo', 'Nave de prospección Ícaro',
    'Transporte Calíope', 'Remolcador Atlas', 'Explorador Náyade'
  ])[1 + floor(random() * 6)::integer];

  UPDATE public.bank_treasuries
  SET treasury_credits = treasury_credits - v_reward,
      updated_at = clock_timestamp()
  WHERE system_x = p_system_x AND system_y = p_system_y
    AND system_z = p_system_z;

  INSERT INTO public.planetary_demand_missions (
    system_x, system_y, system_z, destination_planet, good_code,
    mission_name, description, quantity, reward_credits, status,
    reward_reserved_credits, mission_type
  )
  VALUES (
    p_system_x, p_system_y, p_system_z, v_planet.planet_number, NULL,
    'Rescate de ' || v_ship_name,
    'Una nave NPC de generación ' || v_generation
      || ' ha quedado varada en el espacio interplanetario. Localízala con la sonda de exploración y rescate, acóplala y remólcala hasta un planeta.',
    0, v_reward, 'available', v_reward, 'npc_rescue'
  )
  RETURNING id INTO v_mission_id;

  INSERT INTO public.planetary_npc_rescue_details (
    mission_id, ship_name, generation, hull_integrity, condition_class,
    reference_planet_number, side, coordinate,
    distance_multiplier, condition_multiplier
  )
  VALUES (
    v_mission_id, v_ship_name, v_generation, v_hull_integrity, v_condition,
    v_planet.planet_number, v_side, v_coordinate,
    v_distance_multiplier, v_condition_multiplier
  );

  INSERT INTO private.system_credit_supply_ledger (
    system_x, system_y, system_z, event_type, channel,
    quantity, gross_credits, treasury_delta_credits, player_delta_credits,
    escrow_delta_credits, credits_created, credits_destroyed, occurred_at, metadata
  )
  VALUES (
    p_system_x, p_system_y, p_system_z, 'npc_rescue_reward_reserved', 'bank',
    0, 0, -v_reward, 0, v_reward, 0, 0, clock_timestamp(),
    jsonb_build_object(
      'mission_id', v_mission_id,
      'generation', v_generation,
      'distance_multiplier', v_distance_multiplier,
      'condition_multiplier', v_condition_multiplier,
      'escrow_account', 'planetary_npc_rescue'
    )
  );

  RETURN v_mission_id;
END;
$function$;

CREATE OR REPLACE FUNCTION private.seed_planetary_npc_rescue_board_after_planet_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_expected smallint;
  v_inserted integer;
BEGIN
  SELECT s.planet_count INTO v_expected
  FROM public.systems s
  WHERE s.x = NEW.system_x AND s.y = NEW.system_y AND s.z = NEW.system_z;
  IF NOT FOUND THEN RETURN NEW; END IF;

  SELECT count(*)::integer INTO v_inserted
  FROM public.planets p
  WHERE p.system_x = NEW.system_x AND p.system_y = NEW.system_y
    AND p.system_z = NEW.system_z;
  IF v_inserted < v_expected THEN RETURN NEW; END IF;

  PERFORM private.create_planetary_npc_rescue_mission(
    NEW.system_x, NEW.system_y, NEW.system_z
  );
  RETURN NEW;
END;
$function$;

CREATE TRIGGER planets_seed_planetary_npc_rescue_board
AFTER INSERT ON public.planets
FOR EACH ROW
EXECUTE FUNCTION private.seed_planetary_npc_rescue_board_after_planet_insert();

CREATE OR REPLACE FUNCTION private.has_functional_rescue_probe(p_ship_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.ship_mdas_probe_slots slots
    JOIN private.ship_probe_instances probes ON probes.id = slots.probe_instance_id
    JOIN public.goods g ON g.code = probes.probe_code
    JOIN public.ship_modules modules ON modules.id = slots.module_id
    WHERE modules.ship_id = p_ship_id
      AND g.probe_type = 'rescue'
      AND probes.status = 'integrated'
      AND probes.remaining_life_cycles > 0
  );
$function$;

CREATE OR REPLACE FUNCTION private.get_planetary_npc_rescue_mission_board()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_system public.systems%ROWTYPE;
  v_has_probe boolean;
  v_at_port boolean;
  v_available jsonb;
  v_active jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.* INTO v_ship FROM public.ships s WHERE s.player_id = v_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT s.* INTO v_system FROM public.systems s
  WHERE s.x = v_ship.x AND s.y = v_ship.y AND s.z = v_ship.z;
  IF NOT FOUND THEN RAISE EXCEPTION 'CURRENT_SYSTEM_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  v_has_probe := private.has_functional_rescue_probe(v_ship.id);
  v_at_port := v_ship.planet_number = v_system.jump_port_planet
    AND private.market_ship_is_docked(v_ship.id);

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', m.id,
    'mission_name', m.mission_name,
    'description', m.description,
    'ship_name', d.ship_name,
    'generation', d.generation,
    'hull_integrity', d.hull_integrity,
    'condition_class', d.condition_class,
    'reference_planet_number', d.reference_planet_number,
    'reference_planet_name', p.name,
    'coordinate', CASE WHEN v_has_probe THEN d.coordinate ELSE NULL END,
    'side', d.side,
    'reward_credits', m.reward_credits,
    'accepted_at', m.accepted_at,
    'towing', d.target_status = 'towed',
    'returning', EXISTS (
      SELECT 1 FROM public.ship_interplanetary_travels t
      WHERE t.npc_rescue_mission_id = m.id AND t.completed_at IS NULL
    ),
    'can_dock', (
      m.status = 'accepted' AND d.target_status = 'available'
      AND v_has_probe
      AND v_ship.planet_number = d.reference_planet_number
      AND v_ship.local_zone_side = d.side
      AND v_ship.local_zone_coordinate = d.coordinate
      AND v_ship.local_zone_trip_id IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels t
        WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.ship_planetary_travels t
        WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
      )
    )
  ) ORDER BY m.created_at, m.id), '[]'::jsonb)
  INTO v_available
  FROM public.planetary_demand_missions m
  JOIN public.planetary_npc_rescue_details d ON d.mission_id = m.id
  JOIN public.planets p
    ON p.system_x = m.system_x AND p.system_y = m.system_y
    AND p.system_z = m.system_z AND p.planet_number = d.reference_planet_number
  WHERE m.mission_type = 'npc_rescue' AND m.status = 'available'
    AND m.system_x = v_ship.x AND m.system_y = v_ship.y AND m.system_z = v_ship.z
    AND v_at_port;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', m.id,
    'mission_name', m.mission_name,
    'description', m.description,
    'ship_name', d.ship_name,
    'generation', d.generation,
    'hull_integrity', d.hull_integrity,
    'condition_class', d.condition_class,
    'reference_planet_number', d.reference_planet_number,
    'reference_planet_name', p.name,
    'coordinate', CASE WHEN v_has_probe THEN d.coordinate ELSE NULL END,
    'side', d.side,
    'reward_credits', m.reward_credits,
    'accepted_at', m.accepted_at,
    'towing', d.target_status = 'towed',
    'returning', EXISTS (
      SELECT 1 FROM public.ship_interplanetary_travels t
      WHERE t.npc_rescue_mission_id = m.id AND t.completed_at IS NULL
    ),
    'can_dock', (
      d.target_status = 'available' AND v_has_probe
      AND v_ship.planet_number = d.reference_planet_number
      AND v_ship.local_zone_side = d.side
      AND v_ship.local_zone_coordinate = d.coordinate
      AND v_ship.local_zone_trip_id IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM public.ship_interplanetary_travels t
        WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.ship_planetary_travels t
        WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
      )
    )
  ) ORDER BY m.accepted_at, m.id), '[]'::jsonb)
  INTO v_active
  FROM public.planetary_demand_missions m
  JOIN public.planetary_npc_rescue_details d ON d.mission_id = m.id
  JOIN public.planets p
    ON p.system_x = m.system_x AND p.system_y = m.system_y
    AND p.system_z = m.system_z AND p.planet_number = d.reference_planet_number
  WHERE m.mission_type = 'npc_rescue' AND m.status = 'accepted'
    AND m.player_id = v_user_id;

  RETURN jsonb_build_object(
    'available_npc_rescue_missions', v_available,
    'active_npc_rescue_missions', v_active
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.get_planetary_npc_rescue_targets()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
BEGIN
  SELECT s.* INTO v_ship FROM public.ships s WHERE s.player_id = v_user_id;
  IF NOT FOUND OR NOT private.has_functional_rescue_probe(v_ship.id) THEN
    RETURN '[]'::jsonb;
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'id', m.id,
      'coordinate', d.coordinate,
      'side', d.side,
      'reference_planet_number', d.reference_planet_number,
      'mission_type', 'npc_rescue'
    ) ORDER BY m.accepted_at, m.id)
    FROM public.planetary_demand_missions m
    JOIN public.planetary_npc_rescue_details d ON d.mission_id = m.id
    WHERE m.mission_type = 'npc_rescue' AND m.status = 'accepted'
      AND m.player_id = v_user_id AND d.target_status = 'available'
      AND m.system_x = v_ship.x AND m.system_y = v_ship.y AND m.system_z = v_ship.z
  ), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION private.accept_planetary_npc_rescue_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship_reference public.ships%ROWTYPE;
  v_ship public.ships%ROWTYPE;
  v_system public.systems%ROWTYPE;
  v_treasury public.bank_treasuries%ROWTYPE;
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_active_count integer;
  v_now timestamptz := clock_timestamp();
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_mission_id IS NULL THEN
    RAISE EXCEPTION 'MISSION_NOT_AVAILABLE' USING ERRCODE = '22023';
  END IF;

  SELECT s.* INTO v_ship_reference
  FROM public.ships s WHERE s.player_id = v_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  -- Keep the same treasury -> ship -> mission lock order as cargo contracts.
  SELECT t.* INTO v_treasury
  FROM public.bank_treasuries t
  WHERE t.system_x = v_ship_reference.x AND t.system_y = v_ship_reference.y
    AND t.system_z = v_ship_reference.z
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT s.* INTO v_ship
  FROM public.ships s
  WHERE s.id = v_ship_reference.id AND s.player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;
  IF (v_ship.x, v_ship.y, v_ship.z) IS DISTINCT FROM
     (v_ship_reference.x, v_ship_reference.y, v_ship_reference.z) THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE = '40001';
  END IF;

  SELECT s.* INTO v_system
  FROM public.systems s
  WHERE s.x = v_ship.x AND s.y = v_ship.y AND s.z = v_ship.z;
  IF NOT FOUND OR v_ship.planet_number <> v_system.jump_port_planet
    OR NOT private.market_ship_is_docked(v_ship.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_AT_JUMP_PORT' USING ERRCODE = '55000';
  END IF;

  SELECT count(*)::integer INTO v_active_count
  FROM public.planetary_demand_missions m
  WHERE m.player_id = v_user_id AND m.status = 'accepted';
  IF v_active_count >= 5 THEN
    RAISE EXCEPTION 'MISSION_ACTIVE_LIMIT_REACHED' USING ERRCODE = '55000';
  END IF;

  SELECT m.* INTO v_mission
  FROM public.planetary_demand_missions m
  WHERE m.id = p_mission_id AND m.mission_type = 'npc_rescue'
    AND m.status = 'available'
    AND m.system_x = v_ship.x AND m.system_y = v_ship.y AND m.system_z = v_ship.z
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'MISSION_NOT_AVAILABLE' USING ERRCODE = '55000'; END IF;

  UPDATE public.planetary_demand_missions
  SET status = 'accepted', player_id = v_user_id, accepted_at = v_now,
      destination_planet = v_ship.planet_number
  WHERE id = v_mission.id;

  -- The replacement offer is created transactionally if the treasury can fund it.
  PERFORM private.create_planetary_npc_rescue_mission(v_ship.x, v_ship.y, v_ship.z);

  RETURN jsonb_build_object(
    'mission_id', v_mission.id,
    'mission_name', v_mission.mission_name,
    'reward_credits', v_mission.reward_credits,
    'active_missions_count', v_active_count + 1
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.dock_planetary_npc_rescue_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_detail public.planetary_npc_rescue_details%ROWTYPE;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000'; END IF;

  SELECT s.* INTO v_ship FROM public.ships s
  WHERE s.player_id = v_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;

  SELECT m.* INTO v_mission FROM public.planetary_demand_missions m
  WHERE m.id = p_mission_id AND m.mission_type = 'npc_rescue'
    AND m.status = 'accepted' AND m.player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED' USING ERRCODE = '55000'; END IF;

  SELECT d.* INTO v_detail FROM public.planetary_npc_rescue_details d
  WHERE d.mission_id = v_mission.id FOR UPDATE;
  IF NOT FOUND OR v_detail.target_status <> 'available' THEN
    RAISE EXCEPTION 'NPC_RESCUE_TARGET_NOT_AVAILABLE' USING ERRCODE = '55000';
  END IF;

  IF NOT private.has_functional_rescue_probe(v_ship.id) THEN
    RAISE EXCEPTION 'RESCUE_PROBE_REQUIRED' USING ERRCODE = '55000';
  END IF;
  IF (v_ship.x, v_ship.y, v_ship.z) IS DISTINCT FROM
     (v_mission.system_x, v_mission.system_y, v_mission.system_z)
    OR v_ship.planet_number <> v_detail.reference_planet_number
    OR v_ship.local_zone_side IS DISTINCT FROM v_detail.side
    OR v_ship.local_zone_coordinate IS DISTINCT FROM v_detail.coordinate
    OR v_ship.local_zone_trip_id IS NULL THEN
    RAISE EXCEPTION 'RESCUE_COORDINATE_NOT_REACHED' USING ERRCODE = '55000';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.ship_interplanetary_travels t
    WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
  ) OR EXISTS (
    SELECT 1 FROM public.ship_planetary_travels t
    WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'SHIP_ALREADY_IN_TRANSIT' USING ERRCODE = '55000';
  END IF;

  UPDATE public.planetary_npc_rescue_details
  SET target_status = 'towed', towed_by_ship_id = v_ship.id,
      towed_at = clock_timestamp()
  WHERE mission_id = v_mission.id;

  RETURN jsonb_build_object('mission_id', v_mission.id, 'target_status', 'towed');
END;
$function$;

CREATE OR REPLACE FUNCTION private.apply_planetary_npc_tow_travel_modifier()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_mission_id uuid;
BEGIN
  v_mission_id := NULLIF(current_setting('spacetica.npc_rescue_mission_id', true), '')::uuid;
  IF v_mission_id IS NOT NULL AND NEW.direction = 'returning' THEN
    NEW.npc_rescue_mission_id := v_mission_id;
    NEW.arrives_at := NEW.departed_at
      + make_interval(secs => (
        EXTRACT(EPOCH FROM (NEW.arrives_at - NEW.departed_at)) / 0.75
      )::double precision);
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER ship_interplanetary_travels_apply_planetary_npc_tow_modifier
BEFORE INSERT ON public.ship_interplanetary_travels
FOR EACH ROW
EXECUTE FUNCTION private.apply_planetary_npc_tow_travel_modifier();

CREATE OR REPLACE FUNCTION private.start_planetary_npc_rescue_return(p_mission_id uuid)
RETURNS public.ship_interplanetary_travels
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship_id uuid;
  v_ship public.ships%ROWTYPE;
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_detail public.planetary_npc_rescue_details%ROWTYPE;
  v_trip public.ship_interplanetary_travels%ROWTYPE;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000'; END IF;

  v_ship_id := private.lock_authenticated_player_ship_for_navigation();
  SELECT s.* INTO v_ship FROM public.ships s WHERE s.id = v_ship_id;
  IF NOT FOUND OR v_ship.player_id <> v_user_id THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT m.* INTO v_mission FROM public.planetary_demand_missions m
  WHERE m.id = p_mission_id AND m.mission_type = 'npc_rescue'
    AND m.status = 'accepted' AND m.player_id = v_user_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'RESCUE_NOT_READY_TO_RETURN' USING ERRCODE = '55000'; END IF;

  SELECT d.* INTO v_detail FROM public.planetary_npc_rescue_details d
  WHERE d.mission_id = v_mission.id FOR UPDATE;
  IF NOT FOUND OR v_detail.target_status <> 'towed'
    OR v_detail.towed_by_ship_id <> v_ship.id THEN
    RAISE EXCEPTION 'RESCUE_NOT_READY_TO_RETURN' USING ERRCODE = '55000';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.ships s WHERE s.id = v_ship.id AND s.fuel > 0) THEN
    RAISE EXCEPTION 'NO_FUEL_TO_MOVE' USING ERRCODE = '55000';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.interstellar_carrier_reservations r
    WHERE r.ship_id = v_ship.id AND r.status IN ('boarded', 'in_transit')
  ) OR EXISTS (
    SELECT 1 FROM public.interstellar_carrier_walkup_queue q
    WHERE q.ship_id = v_ship.id AND q.status = 'waiting'
  ) THEN
    RAISE EXCEPTION 'SHIP_ON_INTERSTELLAR_CARRIER' USING ERRCODE = '55000';
  END IF;

  PERFORM set_config('spacetica.npc_rescue_mission_id', v_mission.id::text, true);
  v_trip := private.start_interplanetary_return();
  PERFORM set_config('spacetica.npc_rescue_mission_id', '', true);

  IF v_trip.npc_rescue_mission_id IS DISTINCT FROM v_mission.id THEN
    RAISE EXCEPTION 'NPC_RESCUE_TOW_TRAVEL_NOT_ATTACHED' USING ERRCODE = '55000';
  END IF;

  UPDATE public.planetary_npc_rescue_details
  SET rescue_trip_id = v_trip.id
  WHERE mission_id = v_mission.id;

  SELECT t.* INTO v_trip FROM public.ship_interplanetary_travels t WHERE t.id = v_trip.id;
  RETURN v_trip;
END;
$function$;

CREATE OR REPLACE FUNCTION private.complete_planetary_npc_rescue_on_arrival()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_detail public.planetary_npc_rescue_details%ROWTYPE;
  v_ship public.ships%ROWTYPE;
  v_now timestamptz := clock_timestamp();
  v_reward bigint;
BEGIN
  IF NEW.status <> 'arrived' OR NEW.npc_rescue_mission_id IS NULL
    OR OLD.status = 'arrived' THEN
    RETURN NEW;
  END IF;

  SELECT m.* INTO v_mission
  FROM public.planetary_demand_missions m
  WHERE m.id = NEW.npc_rescue_mission_id
    AND m.mission_type = 'npc_rescue' AND m.status = 'accepted'
  FOR UPDATE;
  IF NOT FOUND THEN RETURN NEW; END IF;

  SELECT d.* INTO v_detail FROM public.planetary_npc_rescue_details d
  WHERE d.mission_id = v_mission.id FOR UPDATE;
  IF NOT FOUND OR v_detail.target_status <> 'towed'
    OR v_detail.towed_by_ship_id <> NEW.ship_id
    OR v_detail.rescue_trip_id <> NEW.id THEN
    RETURN NEW;
  END IF;

  SELECT s.* INTO v_ship FROM public.ships s WHERE s.id = NEW.ship_id FOR UPDATE;
  IF NOT FOUND OR v_ship.planet_number <> v_mission.destination_planet THEN
    RETURN NEW;
  END IF;

  v_reward := v_mission.reward_reserved_credits;
  IF v_reward <> v_mission.reward_credits THEN
    RAISE EXCEPTION 'NPC_RESCUE_REWARD_NOT_RESERVED' USING ERRCODE = '23514';
  END IF;

  UPDATE public.ships
  SET credits = credits + v_reward
  WHERE id = v_ship.id;

  UPDATE public.planetary_demand_missions
  SET status = 'completed', reward_reserved_credits = 0
  WHERE id = v_mission.id;

  UPDATE public.planetary_npc_rescue_details
  SET target_status = 'rescued', completed_at = v_now
  WHERE mission_id = v_mission.id;

  INSERT INTO public.bank_transactions (
    system_x, system_y, system_z, player_id, ship_id, event_type,
    amount_credits, treasury_delta_credits, ship_delta_credits, metadata, created_at
  )
  VALUES (
    v_mission.system_x, v_mission.system_y, v_mission.system_z,
    v_mission.player_id, v_ship.id, 'mission_reward',
    v_reward, 0, v_reward,
    jsonb_build_object(
      'source', 'npc_ship_rescue',
      'mission_id', v_mission.id,
      'ship_name', v_detail.ship_name,
      'generation', v_detail.generation,
      'funding_source', 'system_treasury_reserved'
    ), v_now
  );

  INSERT INTO private.system_credit_supply_ledger (
    system_x, system_y, system_z, event_type, channel,
    player_id, ship_id, quantity, gross_credits,
    treasury_delta_credits, player_delta_credits, escrow_delta_credits,
    credits_created, credits_destroyed, occurred_at, metadata
  )
  VALUES (
    v_mission.system_x, v_mission.system_y, v_mission.system_z,
    'npc_rescue_reward_paid', 'bank',
    v_mission.player_id, v_ship.id, 0, 0,
    0, v_reward, -v_reward, 0, 0, v_now,
    jsonb_build_object(
      'mission_id', v_mission.id,
      'escrow_account', 'planetary_npc_rescue'
    )
  );

  RETURN NEW;
END;
$function$;

CREATE TRIGGER complete_planetary_npc_rescue_on_arrival
AFTER UPDATE OF status ON public.ship_interplanetary_travels
FOR EACH ROW
EXECUTE FUNCTION private.complete_planetary_npc_rescue_on_arrival();

-- The general cargo-contract endpoints must not accept or cancel an NPC rescue subtype.
CREATE OR REPLACE FUNCTION public.accept_planetary_demand_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.planetary_demand_missions m
    WHERE m.id = p_mission_id AND m.mission_type = 'demand'
  ) THEN
    RAISE EXCEPTION 'MISSION_NOT_AVAILABLE' USING ERRCODE = '55000';
  END IF;
  RETURN private.accept_planetary_demand_mission(p_mission_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_planetary_demand_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.planetary_demand_missions m
    WHERE m.id = p_mission_id AND m.mission_type = 'demand'
  ) THEN
    RAISE EXCEPTION 'MISSION_NOT_FOUND_OR_NOT_OWNED' USING ERRCODE = 'P0002';
  END IF;
  RETURN private.cancel_planetary_demand_mission(p_mission_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_planetary_demand_board()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_board jsonb;
  v_npc_board jsonb;
BEGIN
  v_board := private.get_planetary_demand_board();
  v_npc_board := private.get_planetary_npc_rescue_mission_board();
  RETURN v_board || v_npc_board || jsonb_build_object(
    'active_missions_count',
    jsonb_array_length(COALESCE(v_board->'active_missions', '[]'::jsonb))
      + jsonb_array_length(COALESCE(v_npc_board->'active_npc_rescue_missions', '[]'::jsonb))
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_ship_rescue_missions_board()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_board jsonb;
BEGIN
  v_board := private.get_ship_rescue_missions_board();
  RETURN jsonb_set(
    v_board,
    '{rescue_targets}',
    COALESCE(v_board->'rescue_targets', '[]'::jsonb)
      || private.get_planetary_npc_rescue_targets(),
    true
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.accept_planetary_npc_rescue_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT private.accept_planetary_npc_rescue_mission(p_mission_id);
$function$;

CREATE OR REPLACE FUNCTION public.dock_planetary_npc_rescue_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT private.dock_planetary_npc_rescue_mission(p_mission_id);
$function$;

CREATE OR REPLACE FUNCTION public.start_planetary_npc_rescue_return(p_mission_id uuid)
RETURNS public.ship_interplanetary_travels
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT private.start_planetary_npc_rescue_return(p_mission_id);
$function$;

REVOKE ALL ON FUNCTION private.create_planetary_npc_rescue_mission(smallint,smallint,smallint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.seed_planetary_npc_rescue_board_after_planet_insert() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.has_functional_rescue_probe(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.get_planetary_npc_rescue_mission_board() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.get_planetary_npc_rescue_targets() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.accept_planetary_npc_rescue_mission(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.dock_planetary_npc_rescue_mission(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.apply_planetary_npc_tow_travel_modifier() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.start_planetary_npc_rescue_return(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.complete_planetary_npc_rescue_on_arrival() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.accept_planetary_npc_rescue_mission(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dock_planetary_npc_rescue_mission(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.start_planetary_npc_rescue_return(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_planetary_npc_rescue_mission(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dock_planetary_npc_rescue_mission(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_planetary_npc_rescue_return(uuid) TO authenticated;

-- Seed one persistent, fully funded NPC rescue offer per existing system.
DO $seed$
DECLARE
  v_system record;
BEGIN
  FOR v_system IN
    SELECT x, y, z FROM public.systems ORDER BY x, y, z
  LOOP
    PERFORM private.create_planetary_npc_rescue_mission(
      v_system.x, v_system.y, v_system.z
    );
  END LOOP;
END;
$seed$;
