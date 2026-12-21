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
          'position', participants.team_position,
          'time_contribution_percent', participants.time_contribution_percent,
          'resource_contribution_percent', participants.resource_contribution_percent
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
