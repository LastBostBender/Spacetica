ALTER TABLE private.ship_fabrication_jobs
  ADD COLUMN IF NOT EXISTS team_class_code text,
  ADD COLUMN IF NOT EXISTS team_size smallint NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS team_highest_level smallint,
  ADD COLUMN IF NOT EXISTS team_lowest_level smallint,
  ADD COLUMN IF NOT EXISTS team_level_gap smallint NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS time_reduction_percent numeric(5,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS resource_reduction_percent numeric(5,2) NOT NULL DEFAULT 0;

ALTER TABLE private.ship_fabrication_jobs
  DROP CONSTRAINT IF EXISTS ship_fabrication_jobs_seconds_per_unit_check;
ALTER TABLE private.ship_fabrication_jobs
  ALTER COLUMN seconds_per_unit TYPE numeric(8,3)
  USING seconds_per_unit::numeric(8,3);
ALTER TABLE private.ship_fabrication_jobs
  ADD CONSTRAINT ship_fabrication_jobs_seconds_per_unit_check
  CHECK (seconds_per_unit > 0 AND seconds_per_unit <= 6);

CREATE TABLE IF NOT EXISTS private.ship_fabrication_job_participants (
  job_id uuid NOT NULL REFERENCES private.ship_fabrication_jobs(id) ON DELETE CASCADE,
  crew_member_id uuid NOT NULL REFERENCES public.crew_members(id) ON DELETE RESTRICT,
  owner_player_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  class_code text NOT NULL,
  personal_name text NOT NULL,
  level_snapshot smallint NOT NULL CHECK (level_snapshot BETWEEN 1 AND 6),
  team_position smallint NOT NULL CHECK (team_position > 0),
  time_contribution_percent numeric(5,2) NOT NULL DEFAULT 0,
  resource_contribution_percent numeric(5,2) NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (job_id, crew_member_id),
  UNIQUE (job_id, team_position)
);

CREATE INDEX IF NOT EXISTS ship_fabrication_job_participants_crew_idx
  ON private.ship_fabrication_job_participants (crew_member_id, job_id);

ALTER TABLE private.ship_fabrication_job_participants ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.ship_fabrication_job_participants FROM PUBLIC, anon, authenticated;

UPDATE private.ship_fabrication_jobs jobs
SET team_class_code = member.class_code,
    team_size = 1,
    team_highest_level = member.level,
    team_lowest_level = member.level,
    team_level_gap = 0
FROM public.crew_members member
WHERE member.id = jobs.crew_member_id
  AND jobs.status = 'processing';

INSERT INTO private.ship_fabrication_job_participants (
  job_id, crew_member_id, owner_player_id, class_code, personal_name,
  level_snapshot, team_position, time_contribution_percent, resource_contribution_percent
)
SELECT jobs.id, member.id, member.owner_player_id, member.class_code, member.personal_name,
       member.level, 1, 0, 0
FROM private.ship_fabrication_jobs jobs
JOIN public.crew_members member ON member.id = jobs.crew_member_id
WHERE jobs.status = 'processing'
ON CONFLICT (job_id, crew_member_id) DO NOTHING;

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
         AND r.status IN ('reserved', 'boarded', 'in_transit')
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

CREATE OR REPLACE FUNCTION private.fabricate_ship_good(p_recipe_code text, p_quantity integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_recipe private.ship_fabrication_recipe_catalog%ROWTYPE;
  v_output_good public.goods%ROWTYPE;
  v_specialist public.crew_members%ROWTYPE;
  v_team jsonb;
  v_team_member record;
  v_team_size smallint;
  v_team_highest_level smallint;
  v_team_lowest_level smallint;
  v_team_level_gap smallint;
  v_time_reduction numeric(5,2) := 0;
  v_resource_reduction numeric(5,2) := 0;
  v_seconds_per_unit numeric(8,3);
  v_class_code text;
  v_ingredient record;
  v_tank record;
  v_available numeric(16,6);
  v_required numeric(16,6);
  v_remaining numeric(16,6);
  v_take numeric(16,6);
  v_tank_remaining numeric(16,6);
  v_free_cargo numeric(16,9);
  v_job private.ship_fabrication_jobs%ROWTYPE;
  v_participant_count integer := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_recipe_code IS NULL OR btrim(p_recipe_code) = ''
     OR p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 10000 THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT ships.* INTO v_ship
  FROM public.ships ships
  WHERE ships.player_id = v_uid
  ORDER BY ships.created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM private.ship_fabrication_jobs jobs
    WHERE jobs.ship_id = v_ship.id
      AND jobs.status = 'processing'
  ) THEN
    RAISE EXCEPTION 'FABRICATION_ALREADY_RUNNING' USING ERRCODE = '55000';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.ship_modules modules
    JOIN public.ship_module_catalog catalog ON catalog.module_code = modules.module_code
    WHERE modules.ship_id = v_ship.id
      AND catalog.family = 'fabrication'
  ) THEN
    RAISE EXCEPTION 'FABRICATION_MODULE_NOT_INSTALLED' USING ERRCODE = '55000';
  END IF;

  SELECT recipe.* INTO v_recipe
  FROM private.ship_fabrication_recipe_catalog recipe
  WHERE recipe.recipe_code = p_recipe_code
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'FABRICATION_RECIPE_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  -- The most advanced eligible knowledge holder defines which profession team is assigned.
  SELECT member.* INTO v_specialist
  FROM public.crew_members member
  JOIN private.crew_member_knowledge knowledge ON knowledge.crew_member_id = member.id
  WHERE member.owner_player_id = v_uid
    AND member.assigned_ship_id = v_ship.id
    AND member.status = 'onboard'
    AND knowledge.knowledge_type = 'recipe'
    AND knowledge.knowledge_code = v_recipe.recipe_code
    AND (
      v_recipe.recipe_code <> 'cobrelite_bar'
      OR (
        member.class_code = 'science'
        AND knowledge.source_class_code = 'science'
        AND knowledge.source_rank = 1
        AND knowledge.source_node_index = 1
      )
    )
  ORDER BY member.level DESC, member.hired_at, member.id
  LIMIT 1
  FOR UPDATE OF member;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'FABRICATION_RECIPE_NOT_UNLOCKED' USING ERRCODE = '55000';
  END IF;

  v_class_code := v_specialist.class_code;

  SELECT item.value INTO v_team
  FROM jsonb_array_elements(private.get_crew_profession_synergy(v_ship.id)) item(value)
  WHERE item.value->>'class_code' = v_class_code
  LIMIT 1;

  IF v_team IS NULL OR jsonb_array_length(COALESCE(v_team->'members', '[]'::jsonb)) = 0 THEN
    RAISE EXCEPTION 'CREW_TEAM_NOT_AVAILABLE' USING ERRCODE = '55000';
  END IF;

  v_team_size := (v_team->>'crew_count')::smallint;
  v_team_highest_level := (v_team->>'highest_level')::smallint;
  v_team_lowest_level := (v_team->>'lowest_level')::smallint;
  v_team_level_gap := (v_team->>'level_gap')::smallint;
  v_time_reduction := COALESCE((v_team->>'time_reduction_percent')::numeric, 0);
  v_resource_reduction := COALESCE((v_team->>'resource_reduction_percent')::numeric, 0);
  v_seconds_per_unit := GREATEST(
    0.001,
    round(6.0 * (1 - v_time_reduction / 100.0), 3)
  );

  SELECT goods.* INTO v_output_good
  FROM public.goods goods
  WHERE goods.code = v_recipe.output_good_code
  FOR SHARE;

  IF NOT FOUND
     OR v_output_good.physical_state = 'liquid'
     OR v_output_good.quantity_unit = 'L' THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_OUTPUT' USING ERRCODE = '22023';
  END IF;

  FOR v_ingredient IN
    SELECT ingredients.good_code, ingredients.ingredient_quantity, ingredients.storage_source
    FROM private.ship_fabrication_recipe_ingredients ingredients
    WHERE ingredients.recipe_code = v_recipe.recipe_code
    ORDER BY ingredients.good_code
  LOOP
    v_required := round(
      v_ingredient.ingredient_quantity *
      p_quantity *
      (1 - v_resource_reduction / 100.0),
      6
    );
    v_remaining := v_required;

    IF v_ingredient.storage_source = 'cargo' THEN
      SELECT inventory.quantity INTO v_available
      FROM public.ship_inventory inventory
      WHERE inventory.ship_id = v_ship.id
        AND inventory.good_code = v_ingredient.good_code
      FOR UPDATE;

      IF COALESCE(v_available, 0) + 0.000001 < v_required THEN
        RAISE EXCEPTION 'INSUFFICIENT_RECIPE_INGREDIENT:%', v_ingredient.good_code
          USING ERRCODE = '23514';
      END IF;

      IF v_available <= v_required THEN
        DELETE FROM public.ship_inventory
        WHERE ship_id = v_ship.id AND good_code = v_ingredient.good_code;
      ELSE
        UPDATE public.ship_inventory
        SET quantity = quantity - v_required,
            updated_at = clock_timestamp()
        WHERE ship_id = v_ship.id
          AND good_code = v_ingredient.good_code;
      END IF;

    ELSIF v_ingredient.storage_source = 'reserve_tank' THEN
      FOR v_tank IN
        SELECT contents.ship_module_id, contents.quantity_l
        FROM private.ship_liquid_tank_contents contents
        JOIN public.ship_modules tank_module ON tank_module.id = contents.ship_module_id
        WHERE tank_module.ship_id = v_ship.id
          AND contents.good_code = v_ingredient.good_code
        ORDER BY tank_module.installed_at, tank_module.id
        FOR UPDATE OF contents
      LOOP
        EXIT WHEN v_remaining <= 0.000001;

        v_take := LEAST(v_remaining, v_tank.quantity_l);
        v_tank_remaining := v_tank.quantity_l - v_take;

        IF v_tank_remaining <= 0.000001 THEN
          DELETE FROM private.ship_liquid_tank_contents
          WHERE ship_module_id = v_tank.ship_module_id;
        ELSE
          UPDATE private.ship_liquid_tank_contents
          SET quantity_l = v_tank_remaining,
              updated_at = clock_timestamp()
          WHERE ship_module_id = v_tank.ship_module_id;
        END IF;

        v_remaining := v_remaining - v_take;
      END LOOP;

      IF v_remaining > 0.000001 THEN
        RAISE EXCEPTION 'INSUFFICIENT_RECIPE_INGREDIENT:%', v_ingredient.good_code
          USING ERRCODE = '23514';
      END IF;
    ELSE
      RAISE EXCEPTION 'INVALID_FABRICATION_STORAGE_SOURCE' USING ERRCODE = '22023';
    END IF;
  END LOOP;

  v_free_cargo := v_ship.cargo_capacity_m3 - private.ship_used_cargo_volume(v_ship.id);

  IF v_free_cargo + 0.000000001 <
     v_recipe.output_quantity * p_quantity * v_output_good.cargo_volume_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;

  INSERT INTO private.ship_fabrication_jobs (
    owner_player_id, ship_id, crew_member_id, recipe_code, output_good_code,
    output_quantity, total_units, seconds_per_unit, next_unit_at,
    team_class_code, team_size, team_highest_level, team_lowest_level, team_level_gap,
    time_reduction_percent, resource_reduction_percent
  )
  VALUES (
    v_uid, v_ship.id, v_specialist.id, v_recipe.recipe_code, v_output_good.code,
    v_recipe.output_quantity, p_quantity, v_seconds_per_unit,
    clock_timestamp() + make_interval(secs => v_seconds_per_unit::double precision),
    v_class_code, v_team_size, v_team_highest_level, v_team_lowest_level, v_team_level_gap,
    v_time_reduction, v_resource_reduction
  )
  RETURNING * INTO v_job;

  INSERT INTO private.ship_fabrication_job_participants (
    job_id, crew_member_id, owner_player_id, class_code, personal_name,
    level_snapshot, team_position, time_contribution_percent, resource_contribution_percent
  )
  SELECT
    v_job.id,
    member.id,
    member.owner_player_id,
    member.class_code,
    member.personal_name,
    member.level,
    (team_member.value->>'position')::smallint,
    COALESCE((team_member.value->>'time_contribution_percent')::numeric, 0),
    COALESCE((team_member.value->>'resource_contribution_percent')::numeric, 0)
  FROM jsonb_array_elements(v_team->'members') team_member(value)
  JOIN public.crew_members member
    ON member.id = (team_member.value->>'id')::uuid
  WHERE member.assigned_ship_id = v_ship.id
    AND member.status = 'onboard'
  ORDER BY (team_member.value->>'position')::integer;

  GET DIAGNOSTICS v_participant_count = ROW_COUNT;

  IF v_participant_count <> v_team_size THEN
    RAISE EXCEPTION 'CREW_TEAM_CHANGED_DURING_FABRICATION' USING ERRCODE = '55000';
  END IF;

  RETURN jsonb_build_object(
    'started', true,
    'job_id', v_job.id,
    'recipe_code', v_job.recipe_code,
    'output_good_code', v_job.output_good_code,
    'total_units', v_job.total_units,
    'produced_units', v_job.produced_units,
    'seconds_per_unit', v_job.seconds_per_unit,
    'started_at', v_job.started_at,
    'next_unit_at', v_job.next_unit_at,
    'specialist_name', v_specialist.personal_name,
    'team_class_code', v_class_code,
    'team_size', v_team_size,
    'team_highest_level', v_team_highest_level,
    'team_lowest_level', v_team_lowest_level,
    'team_level_gap', v_team_level_gap,
    'time_reduction_percent', v_time_reduction,
    'resource_reduction_percent', v_resource_reduction,
    'team_members', v_team->'members'
  );
END;
$function$

CREATE OR REPLACE FUNCTION private.get_crew_profession_synergy(p_ship_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH ordered AS (
    SELECT
      m.id,
      m.personal_name,
      m.class_code,
      m.level,
      row_number() OVER (
        PARTITION BY m.class_code
        ORDER BY m.level DESC, m.hired_at, m.id
      ) AS team_position,
      max(m.level) OVER (PARTITION BY m.class_code) AS highest_level,
      min(m.level) OVER (PARTITION BY m.class_code) AS lowest_level,
      count(*) OVER (PARTITION BY m.class_code) AS crew_count
    FROM public.crew_members m
    WHERE m.assigned_ship_id = p_ship_id
      AND m.status = 'onboard'
  ),
  marginal(team_position, time_points, resource_points) AS (
    VALUES
      (2, 15.0::numeric, 10.0::numeric),
      (3, 7.5::numeric, 5.0::numeric),
      (4, 3.75::numeric, 2.5::numeric),
      (5, 1.875::numeric, 1.25::numeric)
  ),
  contributions AS (
    SELECT
      o.*,
      round((
        COALESCE(m.time_points, 0) *
        CASE o.highest_level - o.level
          WHEN 0 THEN 1.00
          WHEN 1 THEN 0.85
          WHEN 2 THEN 0.70
          WHEN 3 THEN 0.55
          WHEN 4 THEN 0.40
          ELSE 0.25
        END
      )::numeric, 2) AS time_contribution_percent,
      round((
        COALESCE(m.resource_points, 0) *
        CASE o.highest_level - o.level
          WHEN 0 THEN 1.00
          WHEN 1 THEN 0.85
          WHEN 2 THEN 0.70
          WHEN 3 THEN 0.55
          WHEN 4 THEN 0.40
          ELSE 0.25
        END
      )::numeric, 2) AS resource_contribution_percent
    FROM ordered o
    LEFT JOIN marginal m ON m.team_position = o.team_position
  ),
  totals AS (
    SELECT
      class_code,
      max(crew_count)::integer AS crew_count,
      max(highest_level)::smallint AS highest_level,
      min(lowest_level)::smallint AS lowest_level,
      (max(highest_level) - min(lowest_level))::smallint AS level_gap,
      round(sum(time_contribution_percent), 2) AS time_reduction_percent,
      round(sum(resource_contribution_percent), 2) AS resource_reduction_percent
    FROM contributions
    GROUP BY class_code
  )
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'class_code', t.class_code,
        'crew_count', t.crew_count,
        'highest_level', t.highest_level,
        'lowest_level', t.lowest_level,
        'level_gap', t.level_gap,
        'time_reduction_percent', t.time_reduction_percent,
        'resource_reduction_percent', t.resource_reduction_percent,
        'members', member_data.members
      )
      ORDER BY t.class_code
    ),
    '[]'::jsonb
  )
  FROM totals t
  CROSS JOIN LATERAL (
    SELECT COALESCE(
      jsonb_agg(
        jsonb_build_object(
          'id', c.id,
          'personal_name', c.personal_name,
          'level', c.level,
          'position', c.team_position,
          'time_contribution_percent', c.time_contribution_percent,
          'resource_contribution_percent', c.resource_contribution_percent
        )
        ORDER BY c.team_position
      ),
      '[]'::jsonb
    ) AS members
    FROM contributions c
    WHERE c.class_code = t.class_code
  ) member_data;
$function$

CREATE OR REPLACE FUNCTION private.get_ship_fabrication()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_free_cargo numeric(16,9);
  v_recipes jsonb;
  v_active_job jsonb;
  v_synergy jsonb;
  v_now timestamptz;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  PERFORM private.process_due_ship_fabrication_jobs(200);
  v_now := clock_timestamp();

  SELECT ships.* INTO v_ship
  FROM public.ships ships
  WHERE ships.player_id = v_uid
  ORDER BY ships.created_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.ship_modules modules
    JOIN public.ship_module_catalog catalog ON catalog.module_code = modules.module_code
    WHERE modules.ship_id = v_ship.id
      AND catalog.family = 'fabrication'
  ) THEN
    RAISE EXCEPTION 'FABRICATION_MODULE_NOT_INSTALLED' USING ERRCODE = '55000';
  END IF;

  v_free_cargo := GREATEST(
    0,
    v_ship.cargo_capacity_m3 - private.ship_used_cargo_volume(v_ship.id)
  );
  v_synergy := private.get_crew_profession_synergy(v_ship.id);

  SELECT jsonb_build_object(
    'job_id', jobs.id,
    'recipe_code', jobs.recipe_code,
    'output_name', output_good.name,
    'total_units', jobs.total_units,
    'produced_units', jobs.produced_units,
    'remaining_units', jobs.total_units - jobs.produced_units,
    'output_quantity', jobs.output_quantity,
    'output_quantity_unit', output_good.quantity_unit,
    'seconds_per_unit', jobs.seconds_per_unit,
    'started_at', jobs.started_at,
    'next_unit_at', jobs.next_unit_at,
    'team_class_code', jobs.team_class_code,
    'team_size', jobs.team_size,
    'team_highest_level', jobs.team_highest_level,
    'team_lowest_level', jobs.team_lowest_level,
    'team_level_gap', jobs.team_level_gap,
    'time_reduction_percent', jobs.time_reduction_percent,
    'resource_reduction_percent', jobs.resource_reduction_percent,
    'team_members', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'id', participants.crew_member_id,
          'personal_name', participants.personal_name,
          'level', participants.level_snapshot,
          'position', participants.team_position
        )
        ORDER BY participants.team_position
      )
      FROM private.ship_fabrication_job_participants participants
      WHERE participants.job_id = jobs.id
    ), '[]'::jsonb)
  )
  INTO v_active_job
  FROM private.ship_fabrication_jobs jobs
  JOIN public.goods output_good ON output_good.code = jobs.output_good_code
  WHERE jobs.ship_id = v_ship.id
    AND jobs.status = 'processing'
  ORDER BY jobs.started_at DESC
  LIMIT 1;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'recipe_code', r.recipe_code,
        'output_good_code', output_good.code,
        'output_name', output_good.name,
        'output_quantity', r.output_quantity,
        'output_quantity_unit', output_good.quantity_unit,
        'output_reference_price_credits', output_good.reference_price_credits,
        'description', r.description,
        'unlocked', qualified.class_code IS NOT NULL,
        'specialist_name', qualified.personal_name,
        'team_class_code', qualified.class_code,
        'team_size', COALESCE((team.synergy->>'crew_count')::integer, 0),
        'team_highest_level', NULLIF(team.synergy->>'highest_level', '')::smallint,
        'team_lowest_level', NULLIF(team.synergy->>'lowest_level', '')::smallint,
        'team_level_gap', COALESCE((team.synergy->>'level_gap')::smallint, 0),
        'time_reduction_percent', COALESCE((team.synergy->>'time_reduction_percent')::numeric, 0),
        'resource_reduction_percent', COALESCE((team.synergy->>'resource_reduction_percent')::numeric, 0),
        'team_members', COALESCE(team.synergy->'members', '[]'::jsonb),
        'seconds_per_unit', round(
          6.0 * (1 - COALESCE((team.synergy->>'time_reduction_percent')::numeric, 0) / 100.0),
          3
        ),
        'ingredients', ingredient_data.payload,
        'max_batches', GREATEST(
          0,
          LEAST(
            ingredient_data.max_batches,
            FLOOR(v_free_cargo / (output_good.cargo_volume_m3 * r.output_quantity))::integer
          )
        )
      )
      ORDER BY output_good.name
    ),
    '[]'::jsonb
  )
  INTO v_recipes
  FROM private.ship_fabrication_recipe_catalog r
  JOIN public.goods output_good ON output_good.code = r.output_good_code
  LEFT JOIN LATERAL (
    SELECT member.class_code, member.personal_name
    FROM private.crew_member_knowledge knowledge
    JOIN public.crew_members member ON member.id = knowledge.crew_member_id
    WHERE member.owner_player_id = v_uid
      AND member.assigned_ship_id = v_ship.id
      AND member.status = 'onboard'
      AND knowledge.knowledge_type = 'recipe'
      AND knowledge.knowledge_code = r.recipe_code
      AND (
        r.recipe_code <> 'cobrelite_bar'
        OR (
          member.class_code = 'science'
          AND knowledge.source_class_code = 'science'
          AND knowledge.source_rank = 1
          AND knowledge.source_node_index = 1
        )
      )
    ORDER BY member.level DESC, member.hired_at, member.id
    LIMIT 1
  ) qualified ON true
  LEFT JOIN LATERAL (
    SELECT item.value AS synergy
    FROM jsonb_array_elements(v_synergy) item(value)
    WHERE item.value->>'class_code' = qualified.class_code
    LIMIT 1
  ) team ON true
  CROSS JOIN LATERAL (
    SELECT
      COALESCE(
        jsonb_agg(
          jsonb_build_object(
            'good_code', available.good_code,
            'name', available.good_name,
            'quantity_required', round(
              available.ingredient_quantity *
              (1 - COALESCE((team.synergy->>'resource_reduction_percent')::numeric, 0) / 100.0),
              6
            ),
            'quantity_unit', available.quantity_unit,
            'storage_source', available.storage_source,
            'available_quantity', available.available_quantity
          )
          ORDER BY available.good_name
        ),
        '[]'::jsonb
      ) AS payload,
      COALESCE(
        MIN(
          FLOOR(
            available.available_quantity /
            NULLIF(
              available.ingredient_quantity *
              (1 - COALESCE((team.synergy->>'resource_reduction_percent')::numeric, 0) / 100.0),
              0
            )
          )
        ),
        0
      )::integer AS max_batches
    FROM (
      SELECT
        ingredient.good_code,
        ingredient.ingredient_quantity,
        ingredient.storage_source,
        input_good.name AS good_name,
        input_good.quantity_unit,
        CASE ingredient.storage_source
          WHEN 'cargo' THEN COALESCE((
            SELECT inventory.quantity
            FROM public.ship_inventory inventory
            WHERE inventory.ship_id = v_ship.id
              AND inventory.good_code = ingredient.good_code
          ), 0)
          ELSE COALESCE((
            SELECT SUM(contents.quantity_l)
            FROM private.ship_liquid_tank_contents contents
            JOIN public.ship_modules tank_module ON tank_module.id = contents.ship_module_id
            WHERE tank_module.ship_id = v_ship.id
              AND contents.good_code = ingredient.good_code
          ), 0)
        END AS available_quantity
      FROM private.ship_fabrication_recipe_ingredients ingredient
      JOIN public.goods input_good ON input_good.code = ingredient.good_code
      WHERE ingredient.recipe_code = r.recipe_code
    ) available
  ) ingredient_data;

  RETURN jsonb_build_object(
    'recipes', COALESCE(v_recipes, '[]'::jsonb),
    'active_job', v_active_job,
    'cargo_free_m3', v_free_cargo,
    'cargo_capacity_m3', v_ship.cargo_capacity_m3,
    'server_now', v_now
  );
END;
$function$

CREATE OR REPLACE FUNCTION private.process_due_ship_fabrication_jobs(p_limit integer DEFAULT 100)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_job private.ship_fabrication_jobs%ROWTYPE;
  v_participant record;
  v_event_id uuid;
  v_participant_count integer;
  v_processed integer := 0;
BEGIN
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 1000 THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_PROCESS_LIMIT' USING ERRCODE = '22023';
  END IF;

  FOR v_job IN
    SELECT jobs.*
    FROM private.ship_fabrication_jobs jobs
    WHERE jobs.status = 'processing'
      AND jobs.next_unit_at <= clock_timestamp()
    ORDER BY jobs.next_unit_at, jobs.started_at
    LIMIT p_limit
    FOR UPDATE SKIP LOCKED
  LOOP
    WHILE v_job.status = 'processing'
      AND v_job.produced_units < v_job.total_units
      AND v_job.next_unit_at <= clock_timestamp()
    LOOP
      UPDATE private.ship_fabrication_jobs jobs
      SET produced_units = jobs.produced_units + 1,
          next_unit_at = jobs.next_unit_at + make_interval(secs => jobs.seconds_per_unit::double precision),
          status = CASE
            WHEN jobs.produced_units + 1 >= jobs.total_units THEN 'completed'
            ELSE 'processing'
          END,
          completed_at = CASE
            WHEN jobs.produced_units + 1 >= jobs.total_units THEN clock_timestamp()
            ELSE NULL
          END
      WHERE jobs.id = v_job.id
      RETURNING jobs.* INTO v_job;

      INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
      VALUES (v_job.ship_id, v_job.output_good_code, v_job.output_quantity, clock_timestamp())
      ON CONFLICT (ship_id, good_code)
      DO UPDATE SET
        quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
        updated_at = clock_timestamp();

      v_event_id := gen_random_uuid();
      v_participant_count := 0;

      FOR v_participant IN
        SELECT participants.crew_member_id
        FROM private.ship_fabrication_job_participants participants
        WHERE participants.job_id = v_job.id
        ORDER BY participants.team_position
      LOOP
        PERFORM private.record_crew_fabrication(
          v_event_id,
          v_participant.crew_member_id,
          v_job.ship_id,
          v_job.output_good_code,
          v_job.output_quantity
        );
        v_participant_count := v_participant_count + 1;
      END LOOP;

      -- Defensive fallback for legacy or manually repaired jobs without a participant snapshot.
      IF v_participant_count = 0 THEN
        PERFORM private.record_crew_fabrication(
          v_event_id,
          v_job.crew_member_id,
          v_job.ship_id,
          v_job.output_good_code,
          v_job.output_quantity
        );
      END IF;

      v_processed := v_processed + 1;
    END LOOP;
  END LOOP;

  RETURN v_processed;
END;
$function$
