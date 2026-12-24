CREATE OR REPLACE FUNCTION private.assign_crew_member(p_crew_member_id uuid, p_assign_to_ship boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_row public.ships%ROWTYPE;
  member_row public.crew_members%ROWTYPE;
  jump_port_planet smallint;
  berth_capacity integer;
  onboard_count integer;
  new_status text;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_crew_member_id IS NULL OR p_assign_to_ship IS NULL THEN
    RAISE EXCEPTION 'INVALID_CREW_ASSIGNMENT' USING ERRCODE = '22023';
  END IF;

  SELECT s.* INTO ship_row
  FROM public.ships s
  WHERE s.player_id = uid
  ORDER BY s.created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF ship_row.space_x IS NOT NULL
     OR ship_row.space_y IS NOT NULL
     OR ship_row.local_zone_side IS NOT NULL
     OR ship_row.local_zone_coordinate IS NOT NULL
     OR ship_row.local_zone_trip_id IS NOT NULL
     OR EXISTS (
       SELECT 1 FROM public.ship_planetary_travels t
       WHERE t.ship_id = ship_row.id AND t.completed_at IS NULL
     )
     OR EXISTS (
       SELECT 1 FROM public.ship_interplanetary_travels t
       WHERE t.ship_id = ship_row.id AND t.completed_at IS NULL
     ) THEN
    RAISE EXCEPTION 'CREW_ASSIGNMENT_ONLY_WHILE_DOCKED' USING ERRCODE = '55000';
  END IF;

  SELECT sys.jump_port_planet
  INTO jump_port_planet
  FROM public.systems sys
  WHERE sys.x = ship_row.x
    AND sys.y = ship_row.y
    AND sys.z = ship_row.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_SYSTEM_NOT_FOUND' USING ERRCODE = '23503';
  END IF;

  IF ship_row.planet_number IS DISTINCT FROM jump_port_planet
     OR EXISTS (
       SELECT 1 FROM public.interstellar_carrier_reservations r
       WHERE r.ship_id = ship_row.id
         AND r.status IN ('boarded', 'in_transit')
     ) THEN
    RAISE EXCEPTION 'CREW_ASSIGNMENT_ONLY_AT_JUMP_PORT' USING ERRCODE = '55000';
  END IF;

  SELECT m.* INTO member_row
  FROM public.crew_members m
  WHERE m.id = p_crew_member_id
    AND m.owner_player_id = uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CREW_MEMBER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF p_assign_to_ship THEN
    IF member_row.status = 'onboard' AND member_row.assigned_ship_id = ship_row.id THEN
      RETURN jsonb_build_object('status', 'onboard', 'crew_member_id', member_row.id);
    END IF;

    SELECT COALESCE(sum(c.crew_capacity), 0)::integer INTO berth_capacity
    FROM public.ship_modules m
    JOIN public.ship_module_catalog c ON c.module_code = m.module_code
    WHERE m.ship_id = ship_row.id;

    onboard_count := private.get_active_ship_crew_count(ship_row.id);

    IF onboard_count >= berth_capacity THEN
      RAISE EXCEPTION 'CREW_BERTH_CAPACITY_REACHED' USING ERRCODE = '55000';
    END IF;

    UPDATE public.crew_members
    SET status = 'onboard', assigned_ship_id = ship_row.id
    WHERE id = member_row.id;

    new_status := 'onboard';
  ELSE
    IF member_row.status = 'reserve' AND member_row.assigned_ship_id IS NULL THEN
      RETURN jsonb_build_object('status', 'reserve', 'crew_member_id', member_row.id);
    END IF;

    IF member_row.assigned_ship_id IS DISTINCT FROM ship_row.id THEN
      RAISE EXCEPTION 'CREW_MEMBER_NOT_ASSIGNED_TO_SHIP' USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM private.ship_fabrication_job_participants participants
      JOIN private.ship_fabrication_jobs jobs ON jobs.id = participants.job_id
      WHERE participants.crew_member_id = member_row.id
        AND jobs.status = 'processing'
    ) OR EXISTS (
      SELECT 1
      FROM private.ship_fabrication_jobs jobs
      WHERE jobs.crew_member_id = member_row.id
        AND jobs.status = 'processing'
    ) THEN
      RAISE EXCEPTION 'CREW_FABRICATION_IN_PROGRESS' USING ERRCODE = '55000';
    END IF;

    UPDATE public.crew_members
    SET status = 'reserve', assigned_ship_id = NULL
    WHERE id = member_row.id;

    new_status := 'reserve';
  END IF;

  RETURN jsonb_build_object(
    'status', new_status,
    'crew_member_id', member_row.id,
    'berth_capacity', COALESCE(berth_capacity, 0),
    'onboard_count', private.get_active_ship_crew_count(ship_row.id)
  );
END;
$function$
;

CREATE OR REPLACE FUNCTION private.get_recruitment_agency()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_player_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_system public.systems%ROWTYPE;
  v_port_planet_name text;
  v_at_port boolean := false;
  v_capacity integer := 0;
  v_onboard_count smallint := 1;
  v_slots jsonb := '[]'::jsonb;
  v_members jsonb := '[]'::jsonb;
  v_owned_count integer := 0;
BEGIN
  IF v_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_player_id
  ORDER BY s.created_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT sys.*
  INTO v_system
  FROM public.systems AS sys
  WHERE sys.x = v_ship.x AND sys.y = v_ship.y AND sys.z = v_ship.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'RECRUITMENT_SYSTEM_NOT_FOUND';
  END IF;

  SELECT p.name
  INTO v_port_planet_name
  FROM public.planets AS p
  WHERE p.system_x = v_system.x
    AND p.system_y = v_system.y
    AND p.system_z = v_system.z
    AND p.planet_number = v_system.jump_port_planet;

  v_at_port := v_ship.planet_number = v_system.jump_port_planet
    AND v_ship.space_x IS NULL
    AND v_ship.space_y IS NULL
    AND v_ship.local_zone_side IS NULL
    AND v_ship.local_zone_coordinate IS NULL
    AND v_ship.local_zone_trip_id IS NULL
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_planetary_travels AS t
      WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_interplanetary_travels AS t
      WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.interstellar_carrier_reservations AS r
      WHERE r.ship_id = v_ship.id
        AND r.status IN ('boarded', 'in_transit')
    );

  IF v_at_port THEN
    PERFORM private.refresh_due_recruitment_slots(v_ship.x, v_ship.y, v_ship.z);

    SELECT COALESCE(
      jsonb_agg(
        jsonb_build_object(
          'class_code', a.class_code,
          'candidate_id', a.candidate_id,
          'professional_title', a.professional_title,
          'personal_name', a.personal_name,
          'level', a.level,
          'hiring_cost_credits', a.hiring_cost_credits,
          'restock_at', a.restock_at
        )
        ORDER BY CASE a.class_code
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
    INTO v_slots
    FROM public.recruitment_agency_slots AS a
    WHERE a.system_x = v_ship.x
      AND a.system_y = v_ship.y
      AND a.system_z = v_ship.z;
  END IF;

  SELECT COALESCE(sum(c.crew_capacity), 0)::integer
  INTO v_capacity
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = v_ship.id;

  v_onboard_count := private.get_active_ship_crew_count(v_ship.id);

  SELECT
    count(*)::integer,
    COALESCE(
      jsonb_agg(
        jsonb_build_object(
          'id', member.id,
          'class_code', member.class_code,
          'professional_title', member.professional_title,
          'personal_name', member.personal_name,
          'level', member.level,
          'status', member.status,
          'assigned_ship_id', member.assigned_ship_id,
          'hiring_cost_credits', member.hiring_cost_credits,
          'hired_at', member.hired_at
        )
        ORDER BY member.hired_at DESC
      ),
      '[]'::jsonb
    )
  INTO v_owned_count, v_members
  FROM public.crew_members AS member
  WHERE member.owner_player_id = v_player_id;

  RETURN jsonb_build_object(
    'system', jsonb_build_object(
      'x', v_system.x,
      'y', v_system.y,
      'z', v_system.z,
      'name', v_system.name,
      'jump_port_planet', v_system.jump_port_planet,
      'port_planet_name', v_port_planet_name
    ),
    'is_at_port', v_at_port,
    'credits', v_ship.credits,
    'berth_capacity', v_capacity,
    'onboard_count', v_onboard_count,
    'owned_count', v_owned_count,
    'slots', v_slots,
    'crew_members', v_members,
    'server_now', clock_timestamp()
  );
END;
$function$
;

CREATE OR REPLACE FUNCTION private.hire_recruitment_candidate(p_candidate_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_player_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_system public.systems%ROWTYPE;
  v_slot public.recruitment_agency_slots%ROWTYPE;
  v_member public.crew_members%ROWTYPE;
  v_port_planet_name text;
  v_at_port boolean := false;
  v_capacity integer := 0;
  v_onboard_count smallint := 1;
  v_new_status text;
  v_restock_interval interval;
  v_hired_at timestamptz := clock_timestamp();
  v_new_credits bigint;
BEGIN
  IF v_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_player_id
  ORDER BY s.created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT sys.*
  INTO v_system
  FROM public.systems AS sys
  WHERE sys.x = v_ship.x AND sys.y = v_ship.y AND sys.z = v_ship.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'RECRUITMENT_SYSTEM_NOT_FOUND';
  END IF;

  v_at_port := v_ship.planet_number = v_system.jump_port_planet
    AND v_ship.space_x IS NULL
    AND v_ship.space_y IS NULL
    AND v_ship.local_zone_side IS NULL
    AND v_ship.local_zone_coordinate IS NULL
    AND v_ship.local_zone_trip_id IS NULL
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_planetary_travels AS t
      WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_interplanetary_travels AS t
      WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.interstellar_carrier_reservations AS r
      WHERE r.ship_id = v_ship.id
        AND r.status IN ('boarded', 'in_transit')
    );

  IF NOT v_at_port THEN
    RAISE EXCEPTION 'RECRUITMENT_ONLY_AT_JUMP_PORT' USING ERRCODE = '22023';
  END IF;

  SELECT a.*
  INTO v_slot
  FROM public.recruitment_agency_slots AS a
  WHERE a.system_x = v_ship.x
    AND a.system_y = v_ship.y
    AND a.system_z = v_ship.z
    AND a.candidate_id = p_candidate_id
    AND a.restock_at IS NULL
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'RECRUITMENT_CANDIDATE_UNAVAILABLE' USING ERRCODE = 'P0002';
  END IF;

  IF v_ship.credits < v_slot.hiring_cost_credits THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '22023';
  END IF;

  SELECT COALESCE(sum(c.crew_capacity), 0)::integer
  INTO v_capacity
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = v_ship.id;

  v_onboard_count := private.get_active_ship_crew_count(v_ship.id);
  v_new_status := CASE WHEN v_onboard_count < v_capacity THEN 'onboard' ELSE 'reserve' END;

  UPDATE public.ships AS s
  SET credits = s.credits - v_slot.hiring_cost_credits
  WHERE s.id = v_ship.id
    AND s.credits >= v_slot.hiring_cost_credits
  RETURNING s.credits INTO v_new_credits;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.crew_members (
    owner_player_id,
    assigned_ship_id,
    class_code,
    professional_title,
    personal_name,
    level,
    experience_points,
    hiring_cost_credits,
    status,
    hired_system_x,
    hired_system_y,
    hired_system_z,
    hired_at
  )
  VALUES (
    v_player_id,
    CASE WHEN v_new_status = 'onboard' THEN v_ship.id ELSE NULL END,
    v_slot.class_code,
    v_slot.professional_title,
    v_slot.personal_name,
    v_slot.level,
    0,
    v_slot.hiring_cost_credits,
    v_new_status,
    v_ship.x,
    v_ship.y,
    v_ship.z,
    v_hired_at
  )
  RETURNING * INTO v_member;

  SELECT c.restock_interval
  INTO v_restock_interval
  FROM private.crew_recruitment_config AS c
  WHERE c.singleton = true;

  UPDATE public.recruitment_agency_slots AS a
  SET candidate_id = NULL,
      professional_title = NULL,
      personal_name = NULL,
      level = NULL,
      hiring_cost_credits = NULL,
      restock_at = v_hired_at + v_restock_interval,
      updated_at = v_hired_at
  WHERE a.system_x = v_ship.x
    AND a.system_y = v_ship.y
    AND a.system_z = v_ship.z
    AND a.class_code = v_slot.class_code
    AND a.candidate_id = p_candidate_id;

  RETURN jsonb_build_object(
    'crew_member', jsonb_build_object(
      'id', v_member.id,
      'class_code', v_member.class_code,
      'professional_title', v_member.professional_title,
      'personal_name', v_member.personal_name,
      'level', v_member.level,
      'status', v_member.status,
      'assigned_ship_id', v_member.assigned_ship_id,
      'hiring_cost_credits', v_member.hiring_cost_credits,
      'hired_at', v_member.hired_at
    ),
    'credits', v_new_credits,
    'restock_at', v_hired_at + v_restock_interval,
    'berth_capacity', v_capacity,
    'onboard_count', v_onboard_count + CASE WHEN v_new_status = 'onboard' THEN 1 ELSE 0 END
  );
END;
$function$
;

CREATE OR REPLACE FUNCTION private.prepare_ship_supply_refill(p_player_id uuid)
 RETURNS TABLE(ship_id uuid, trip_id uuid, travel_type text, refill_at timestamp with time zone, error_code text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_ship_id uuid;
  v_trip_id uuid;
  v_travel_type text;
  v_completed_at timestamptz;
  v_trip_status text;
  v_refill_at timestamptz;
  v_previous_game_event_as_of text;
  v_has_space_position boolean;
BEGIN
  IF auth.uid() IS NULL OR auth.uid() <> p_player_id THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('ship-supply-refill:' || p_player_id::text, 0)
  );

  SELECT t.id, s.id, 'planetary'::text
  INTO v_trip_id, v_ship_id, v_travel_type
  FROM public.ship_planetary_travels AS t
  JOIN public.ships AS s ON s.id = t.ship_id
  WHERE s.player_id = p_player_id
    AND t.completed_at IS NULL
  ORDER BY t.departed_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    SELECT t.id, s.id, 'interplanetary'::text
    INTO v_trip_id, v_ship_id, v_travel_type
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE s.player_id = p_player_id
      AND t.completed_at IS NULL
    ORDER BY t.departed_at DESC
    LIMIT 1;
  END IF;

  IF NOT FOUND THEN
    SELECT
      s.id,
      (
        (s.space_x IS NOT NULL AND s.space_y IS NOT NULL)
        OR (s.local_zone_side IS NOT NULL AND s.local_zone_coordinate IS NOT NULL)
      )
    INTO v_ship_id, v_has_space_position
    FROM public.ships AS s
    WHERE s.player_id = p_player_id
    LIMIT 1;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.interstellar_carrier_reservations AS r
      WHERE r.ship_id = v_ship_id
        AND (
          r.status IN ('boarded', 'in_transit')
        )
    ) THEN
      RETURN QUERY SELECT
        v_ship_id, NULL::uuid, NULL::text, clock_timestamp(),
        'SHIP_ON_INTERSTELLAR_CARRIER'::text;
      RETURN;
    END IF;

    IF private.market_ship_is_docked(v_ship_id) THEN
      RETURN QUERY SELECT
        v_ship_id, NULL::uuid, 'docked'::text, clock_timestamp(), NULL::text;
      RETURN;
    ELSIF COALESCE(v_has_space_position, false) THEN
      -- A stationary ship in orbital/interplanetary space can still transfer
      -- fuel from an installed liquid tank into its engine.
      RETURN QUERY SELECT
        v_ship_id, NULL::uuid, 'stationary'::text, clock_timestamp(), NULL::text;
      RETURN;
    ELSE
      RETURN QUERY SELECT
        v_ship_id, NULL::uuid, NULL::text, clock_timestamp(),
        'SHIP_NOT_DOCKED_AT_PLANET'::text;
    END IF;
    RETURN;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.interstellar_carrier_reservations AS r
    WHERE r.ship_id = v_ship_id
      AND r.status IN ('boarded', 'in_transit')
  ) THEN
    RETURN QUERY SELECT
      v_ship_id, NULL::uuid, NULL::text, clock_timestamp(),
      'SHIP_ON_INTERSTELLAR_CARRIER'::text;
    RETURN;
  END IF;

  -- Settle elapsed travel consumption before transferring fuel.
  PERFORM private.process_planetary_travel_ticks(p_player_id);
  PERFORM private.process_interplanetary_travel_ticks(p_player_id);

  v_refill_at := clock_timestamp();
  v_previous_game_event_as_of := current_setting('spacetica.game_event_as_of', true);
  PERFORM set_config('spacetica.game_event_as_of', v_refill_at::text, true);
  PERFORM private.process_food_consumption_ticks(p_player_id);
  PERFORM private.process_water_consumption_ticks(p_player_id);
  PERFORM set_config(
    'spacetica.game_event_as_of',
    COALESCE(v_previous_game_event_as_of, ''),
    true
  );

  -- Lock ship first, then its trip, matching rescue-expiry lock order.
  PERFORM 1 FROM public.ships AS s
  WHERE s.id = v_ship_id AND s.player_id = p_player_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;
  IF v_travel_type = 'planetary' THEN
    SELECT t.completed_at, t.status INTO v_completed_at, v_trip_status
    FROM public.ship_planetary_travels AS t
    WHERE t.id = v_trip_id AND t.ship_id = v_ship_id FOR UPDATE;
  ELSE
    SELECT t.completed_at, t.status INTO v_completed_at, v_trip_status
    FROM public.ship_interplanetary_travels AS t
    WHERE t.id = v_trip_id AND t.ship_id = v_ship_id FOR UPDATE;
  END IF;

  IF NOT FOUND OR v_completed_at IS NOT NULL THEN
    SELECT
      (
        (s.space_x IS NOT NULL AND s.space_y IS NOT NULL)
        OR (s.local_zone_side IS NOT NULL AND s.local_zone_coordinate IS NOT NULL)
      )
    INTO v_has_space_position
    FROM public.ships AS s
    WHERE s.id = v_ship_id
      AND s.player_id = p_player_id;

    IF v_trip_status = 'out_of_fuel'
       AND COALESCE(v_has_space_position, false) THEN
      -- Fuel depletion closes the trip and creates a rescue state. Allow
      -- manual engine refueling without reopening or resuming that trip.
      v_trip_id := NULL;
      v_travel_type := 'stationary';
    ELSIF private.market_ship_is_docked(v_ship_id) THEN
      v_trip_id := NULL;
      v_travel_type := 'docked';
    ELSE
      RETURN QUERY SELECT
        v_ship_id, NULL::uuid, v_travel_type, v_refill_at,
        'SHIP_NOT_IN_ACTIVE_LOCAL_FLIGHT'::text;
      RETURN;
    END IF;
  END IF;

  RETURN QUERY SELECT
    v_ship_id, v_trip_id, v_travel_type, v_refill_at, NULL::text;
END;
$function$
;
