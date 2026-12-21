
-- Correct refined bar measurement and the first fabrication recipes.
UPDATE public.goods
SET physical_state='solid',
    quantity_unit='kg',
    bulk_density_kg_m3=666.6667,
    cargo_volume_m3=0.001500000,
    reference_price_credits=120
WHERE code='cobrelite_bar';

UPDATE private.ship_fabrication_recipe_ingredients
SET ingredient_quantity=CASE
  WHEN recipe_code='cobrelite_bar' AND good_code='copper_ore' THEN 1.000
  WHEN recipe_code='cobrelite_bar' AND good_code='petreoro' THEN 0.125
  WHEN recipe_code='freeze_dried_protein' AND good_code='spatial_viscosity' THEN 2.000
  WHEN recipe_code='freeze_dried_protein' AND good_code='water' THEN 1.000
  ELSE ingredient_quantity
END
WHERE (recipe_code,good_code) IN (
  ('cobrelite_bar','copper_ore'),('cobrelite_bar','petreoro'),
  ('freeze_dried_protein','spatial_viscosity'),('freeze_dried_protein','water')
);

CREATE TABLE private.ship_fabrication_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_player_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  crew_member_id uuid NOT NULL REFERENCES public.crew_members(id) ON DELETE RESTRICT,
  recipe_code text NOT NULL REFERENCES private.ship_fabrication_recipe_catalog(recipe_code) ON DELETE RESTRICT,
  output_good_code text NOT NULL REFERENCES public.goods(code) ON DELETE RESTRICT,
  output_quantity integer NOT NULL CHECK(output_quantity>0),
  total_units integer NOT NULL CHECK(total_units>0),
  produced_units integer NOT NULL DEFAULT 0 CHECK(produced_units>=0 AND produced_units<=total_units),
  seconds_per_unit smallint NOT NULL DEFAULT 6 CHECK(seconds_per_unit=6),
  started_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  next_unit_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'processing' CHECK(status IN ('processing','completed')),
  completed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK((status='processing' AND completed_at IS NULL) OR (status='completed' AND completed_at IS NOT NULL))
);
ALTER TABLE private.ship_fabrication_jobs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.ship_fabrication_jobs FROM PUBLIC,anon,authenticated;
CREATE UNIQUE INDEX ship_fabrication_one_active_job_per_ship
  ON private.ship_fabrication_jobs(ship_id) WHERE status='processing';
CREATE INDEX ship_fabrication_due_jobs_idx
  ON private.ship_fabrication_jobs(next_unit_at,started_at) WHERE status='processing';

CREATE OR REPLACE FUNCTION private.ship_used_cargo_volume(p_ship_id uuid)
 RETURNS numeric
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT
    COALESCE((
      SELECT SUM(i.quantity*g.cargo_volume_m3)
      FROM public.ship_inventory i
      JOIN public.goods g ON g.code=i.good_code
      WHERE i.ship_id=p_ship_id AND g.probe_type IS NULL
        AND NOT(g.physical_state='liquid' AND g.quantity_unit='L')
    ),0)
    + COALESCE((
      SELECT SUM(i.quantity*g.cargo_volume_m3)
      FROM public.ship_probe_inventory i
      JOIN public.goods g ON g.code=i.probe_code
      WHERE i.ship_id=p_ship_id
    ),0)
    + COALESCE((
      SELECT SUM(g.cargo_volume_m3)
      FROM private.ship_probe_instances instances
      JOIN public.goods g ON g.code=instances.probe_code
      WHERE instances.ship_id=p_ship_id AND instances.status='stored'
    ),0)
    + COALESCE((
      SELECT SUM(c.packaged_volume_m3)
      FROM public.ship_module_inventory i
      JOIN public.ship_module_catalog c ON c.module_code=i.module_code
      WHERE i.ship_id=p_ship_id
        AND NOT(
          c.family='cargo_bay'
          AND NOT EXISTS(
            SELECT 1 FROM public.ship_modules installed
            JOIN public.ship_module_catalog ic ON ic.module_code=installed.module_code
            WHERE installed.ship_id=p_ship_id AND ic.family='cargo_bay'
          )
          AND i.id=(
            SELECT recovery.id FROM public.ship_module_inventory recovery
            JOIN public.ship_module_catalog rc ON rc.module_code=recovery.module_code
            WHERE recovery.ship_id=p_ship_id AND rc.family='cargo_bay'
            ORDER BY recovery.packaged_at,recovery.id LIMIT 1
          )
        )
    ),0)
    + COALESCE((
      SELECT SUM(
        (jobs.total_units-jobs.produced_units)
        * jobs.output_quantity
        * output_good.cargo_volume_m3
      )
      FROM private.ship_fabrication_jobs jobs
      JOIN public.goods output_good ON output_good.code=jobs.output_good_code
      WHERE jobs.ship_id=p_ship_id AND jobs.status='processing'
    ),0);
$function$

CREATE OR REPLACE FUNCTION private.process_due_ship_fabrication_jobs(p_limit integer DEFAULT 100)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_job private.ship_fabrication_jobs%ROWTYPE;
  v_processed integer:=0;
BEGIN
  IF p_limit IS NULL OR p_limit<1 OR p_limit>1000 THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_PROCESS_LIMIT' USING ERRCODE='22023';
  END IF;

  FOR v_job IN
    SELECT jobs.*
    FROM private.ship_fabrication_jobs jobs
    WHERE jobs.status='processing' AND jobs.next_unit_at<=clock_timestamp()
    ORDER BY jobs.next_unit_at,jobs.started_at
    LIMIT p_limit
    FOR UPDATE SKIP LOCKED
  LOOP
    WHILE v_job.status='processing'
      AND v_job.produced_units<v_job.total_units
      AND v_job.next_unit_at<=clock_timestamp()
    LOOP
      UPDATE private.ship_fabrication_jobs jobs
      SET produced_units=jobs.produced_units+1,
          next_unit_at=jobs.next_unit_at+make_interval(secs=>jobs.seconds_per_unit),
          status=CASE WHEN jobs.produced_units+1>=jobs.total_units THEN 'completed' ELSE 'processing' END,
          completed_at=CASE WHEN jobs.produced_units+1>=jobs.total_units THEN clock_timestamp() ELSE NULL END
      WHERE jobs.id=v_job.id
      RETURNING jobs.* INTO v_job;

      INSERT INTO public.ship_inventory(ship_id,good_code,quantity,updated_at)
      VALUES(v_job.ship_id,v_job.output_good_code,v_job.output_quantity,clock_timestamp())
      ON CONFLICT(ship_id,good_code)
      DO UPDATE SET quantity=public.ship_inventory.quantity+EXCLUDED.quantity,
                    updated_at=clock_timestamp();

      PERFORM private.record_crew_fabrication(
        gen_random_uuid(),
        v_job.crew_member_id,
        v_job.ship_id,
        v_job.output_good_code,
        v_job.output_quantity
      );
      v_processed:=v_processed+1;
    END LOOP;
  END LOOP;
  RETURN v_processed;
END;
$function$

CREATE OR REPLACE FUNCTION private.fabricate_ship_good(p_recipe_code text, p_quantity integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid:=auth.uid();
  v_ship public.ships%ROWTYPE;
  v_recipe private.ship_fabrication_recipe_catalog%ROWTYPE;
  v_output_good public.goods%ROWTYPE;
  v_specialist public.crew_members%ROWTYPE;
  v_ingredient record;
  v_tank record;
  v_available numeric(16,6);
  v_required numeric(16,6);
  v_remaining numeric(16,6);
  v_take numeric(16,6);
  v_tank_remaining numeric(16,6);
  v_free_cargo numeric(16,9);
  v_job private.ship_fabrication_jobs%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;
  IF p_recipe_code IS NULL OR btrim(p_recipe_code)=''
     OR p_quantity IS NULL OR p_quantity<=0 OR p_quantity>10000 THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_QUANTITY' USING ERRCODE='22023';
  END IF;

  SELECT ships.* INTO v_ship
  FROM public.ships ships
  WHERE ships.player_id=v_uid
  ORDER BY ships.created_at DESC
  LIMIT 1
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  IF EXISTS(
    SELECT 1 FROM private.ship_fabrication_jobs jobs
    WHERE jobs.ship_id=v_ship.id AND jobs.status='processing'
  ) THEN
    RAISE EXCEPTION 'FABRICATION_ALREADY_RUNNING' USING ERRCODE='55000';
  END IF;

  IF NOT EXISTS(
    SELECT 1 FROM public.ship_modules modules
    JOIN public.ship_module_catalog catalog ON catalog.module_code=modules.module_code
    WHERE modules.ship_id=v_ship.id AND catalog.family='fabrication'
  ) THEN
    RAISE EXCEPTION 'FABRICATION_MODULE_NOT_INSTALLED' USING ERRCODE='55000';
  END IF;

  SELECT recipe.* INTO v_recipe
  FROM private.ship_fabrication_recipe_catalog recipe
  WHERE recipe.recipe_code=p_recipe_code
  FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FABRICATION_RECIPE_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT member.* INTO v_specialist
  FROM public.crew_members member
  JOIN private.crew_member_knowledge knowledge ON knowledge.crew_member_id=member.id
  WHERE member.owner_player_id=v_uid
    AND member.assigned_ship_id=v_ship.id
    AND member.status='onboard'
    AND knowledge.knowledge_type='recipe'
    AND knowledge.knowledge_code=v_recipe.recipe_code
  ORDER BY member.hired_at,member.id
  LIMIT 1
  FOR UPDATE OF member;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FABRICATION_RECIPE_NOT_UNLOCKED' USING ERRCODE='55000';
  END IF;

  SELECT goods.* INTO v_output_good
  FROM public.goods goods
  WHERE goods.code=v_recipe.output_good_code
  FOR SHARE;
  IF NOT FOUND OR v_output_good.physical_state='liquid' OR v_output_good.quantity_unit='L' THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_OUTPUT' USING ERRCODE='22023';
  END IF;

  FOR v_ingredient IN
    SELECT ingredients.good_code,ingredients.ingredient_quantity,ingredients.storage_source
    FROM private.ship_fabrication_recipe_ingredients ingredients
    WHERE ingredients.recipe_code=v_recipe.recipe_code
    ORDER BY ingredients.good_code
  LOOP
    v_required:=v_ingredient.ingredient_quantity*p_quantity;
    v_remaining:=v_required;

    IF v_ingredient.storage_source='cargo' THEN
      SELECT inventory.quantity INTO v_available
      FROM public.ship_inventory inventory
      WHERE inventory.ship_id=v_ship.id AND inventory.good_code=v_ingredient.good_code
      FOR UPDATE;
      IF COALESCE(v_available,0)+0.000001<v_required THEN
        RAISE EXCEPTION 'INSUFFICIENT_RECIPE_INGREDIENT:%',v_ingredient.good_code USING ERRCODE='23514';
      END IF;
      IF v_available<=v_required THEN
        DELETE FROM public.ship_inventory WHERE ship_id=v_ship.id AND good_code=v_ingredient.good_code;
      ELSE
        UPDATE public.ship_inventory
        SET quantity=quantity-v_required,updated_at=clock_timestamp()
        WHERE ship_id=v_ship.id AND good_code=v_ingredient.good_code;
      END IF;

    ELSIF v_ingredient.storage_source='reserve_tank' THEN
      FOR v_tank IN
        SELECT contents.ship_module_id,contents.quantity_l
        FROM private.ship_liquid_tank_contents contents
        JOIN public.ship_modules tank_module ON tank_module.id=contents.ship_module_id
        WHERE tank_module.ship_id=v_ship.id AND contents.good_code=v_ingredient.good_code
        ORDER BY tank_module.installed_at,tank_module.id
        FOR UPDATE OF contents
      LOOP
        EXIT WHEN v_remaining<=0.000001;
        v_take:=LEAST(v_remaining,v_tank.quantity_l);
        v_tank_remaining:=v_tank.quantity_l-v_take;
        IF v_tank_remaining<=0.000001 THEN
          DELETE FROM private.ship_liquid_tank_contents WHERE ship_module_id=v_tank.ship_module_id;
        ELSE
          UPDATE private.ship_liquid_tank_contents
          SET quantity_l=v_tank_remaining,updated_at=clock_timestamp()
          WHERE ship_module_id=v_tank.ship_module_id;
        END IF;
        v_remaining:=v_remaining-v_take;
      END LOOP;
      IF v_remaining>0.000001 THEN
        RAISE EXCEPTION 'INSUFFICIENT_RECIPE_INGREDIENT:%',v_ingredient.good_code USING ERRCODE='23514';
      END IF;
    ELSE
      RAISE EXCEPTION 'INVALID_FABRICATION_STORAGE_SOURCE' USING ERRCODE='22023';
    END IF;
  END LOOP;

  v_free_cargo:=v_ship.cargo_capacity_m3-private.ship_used_cargo_volume(v_ship.id);
  IF v_free_cargo+0.000000001 < v_recipe.output_quantity*p_quantity*v_output_good.cargo_volume_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE='23514';
  END IF;

  INSERT INTO private.ship_fabrication_jobs(
    owner_player_id,ship_id,crew_member_id,recipe_code,output_good_code,
    output_quantity,total_units,seconds_per_unit,next_unit_at
  )
  VALUES(
    v_uid,v_ship.id,v_specialist.id,v_recipe.recipe_code,v_output_good.code,
    v_recipe.output_quantity,p_quantity,6,clock_timestamp()+interval '6 seconds'
  )
  RETURNING * INTO v_job;

  RETURN jsonb_build_object(
    'started',true,'job_id',v_job.id,'recipe_code',v_job.recipe_code,
    'output_good_code',v_job.output_good_code,'total_units',v_job.total_units,
    'produced_units',v_job.produced_units,'seconds_per_unit',v_job.seconds_per_unit,
    'started_at',v_job.started_at,'next_unit_at',v_job.next_unit_at,
    'specialist_name',v_specialist.personal_name
  );
END;
$function$

CREATE OR REPLACE FUNCTION private.get_ship_fabrication()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid:=auth.uid();
  v_ship public.ships%ROWTYPE;
  v_free_cargo numeric(16,9);
  v_recipes jsonb;
  v_active_job jsonb;
  v_now timestamptz;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;
  PERFORM private.process_due_ship_fabrication_jobs(200);
  v_now:=clock_timestamp();

  SELECT ships.* INTO v_ship
  FROM public.ships ships
  WHERE ships.player_id=v_uid
  ORDER BY ships.created_at DESC
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  IF NOT EXISTS(
    SELECT 1 FROM public.ship_modules modules
    JOIN public.ship_module_catalog catalog ON catalog.module_code=modules.module_code
    WHERE modules.ship_id=v_ship.id AND catalog.family='fabrication'
  ) THEN
    RAISE EXCEPTION 'FABRICATION_MODULE_NOT_INSTALLED' USING ERRCODE='55000';
  END IF;

  v_free_cargo:=GREATEST(0,v_ship.cargo_capacity_m3-private.ship_used_cargo_volume(v_ship.id));

  SELECT to_jsonb(job_data) INTO v_active_job
  FROM(
    SELECT jobs.id AS job_id,jobs.recipe_code,output_good.name AS output_name,
      jobs.total_units,jobs.produced_units,jobs.total_units-jobs.produced_units AS remaining_units,
      jobs.output_quantity,output_good.quantity_unit AS output_quantity_unit,
      jobs.seconds_per_unit,jobs.started_at,jobs.next_unit_at
    FROM private.ship_fabrication_jobs jobs
    JOIN public.goods output_good ON output_good.code=jobs.output_good_code
    WHERE jobs.ship_id=v_ship.id AND jobs.status='processing'
    ORDER BY jobs.started_at DESC LIMIT 1
  ) job_data;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'recipe_code',r.recipe_code,'output_good_code',output_good.code,
      'output_name',output_good.name,'output_quantity',r.output_quantity,
      'output_quantity_unit',output_good.quantity_unit,
      'output_reference_price_credits',output_good.reference_price_credits,
      'description',r.description,
      'unlocked',private.ship_has_active_crew_knowledge(v_ship.id,'recipe',r.recipe_code),
      'specialist_name',(
        SELECT member.personal_name
        FROM private.crew_member_knowledge knowledge
        JOIN public.crew_members member ON member.id=knowledge.crew_member_id
        WHERE member.owner_player_id=v_uid AND member.assigned_ship_id=v_ship.id
          AND member.status='onboard' AND knowledge.knowledge_type='recipe'
          AND knowledge.knowledge_code=r.recipe_code
        ORDER BY member.hired_at,member.id LIMIT 1
      ),
      'ingredients',ingredient_data.payload,
      'max_batches',GREATEST(
        0,LEAST(
          ingredient_data.max_batches,
          FLOOR(v_free_cargo/(output_good.cargo_volume_m3*r.output_quantity))::integer
        )
      )
    ) ORDER BY output_good.name
  ),'[]'::jsonb)
  INTO v_recipes
  FROM private.ship_fabrication_recipe_catalog r
  JOIN public.goods output_good ON output_good.code=r.output_good_code
  CROSS JOIN LATERAL(
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'good_code',available.good_code,'name',available.good_name,
      'quantity_required',available.ingredient_quantity,'quantity_unit',available.quantity_unit,
      'storage_source',available.storage_source,'available_quantity',available.available_quantity
    ) ORDER BY available.good_name),'[]'::jsonb) AS payload,
    COALESCE(MIN(FLOOR(available.available_quantity/available.ingredient_quantity)),0)::integer AS max_batches
    FROM(
      SELECT ingredient.good_code,ingredient.ingredient_quantity,ingredient.storage_source,
        input_good.name AS good_name,input_good.quantity_unit,
        CASE ingredient.storage_source
          WHEN 'cargo' THEN COALESCE((
            SELECT inventory.quantity FROM public.ship_inventory inventory
            WHERE inventory.ship_id=v_ship.id AND inventory.good_code=ingredient.good_code
          ),0)
          ELSE COALESCE((
            SELECT SUM(contents.quantity_l)
            FROM private.ship_liquid_tank_contents contents
            JOIN public.ship_modules tank_module ON tank_module.id=contents.ship_module_id
            WHERE tank_module.ship_id=v_ship.id AND contents.good_code=ingredient.good_code
          ),0)
        END AS available_quantity
      FROM private.ship_fabrication_recipe_ingredients ingredient
      JOIN public.goods input_good ON input_good.code=ingredient.good_code
      WHERE ingredient.recipe_code=r.recipe_code
    ) available
  ) ingredient_data;

  RETURN jsonb_build_object('recipes',COALESCE(v_recipes,'[]'::jsonb),
    'active_job',v_active_job,'cargo_free_m3',v_free_cargo,
    'cargo_capacity_m3',v_ship.cargo_capacity_m3,'server_now',v_now);
END;
$function$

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
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;
  IF p_crew_member_id IS NULL OR p_assign_to_ship IS NULL THEN
    RAISE EXCEPTION 'INVALID_CREW_ASSIGNMENT' USING ERRCODE='22023';
  END IF;

  SELECT s.* INTO ship_row
  FROM public.ships AS s
  WHERE s.player_id=uid
  ORDER BY s.created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  IF ship_row.space_x IS NOT NULL OR ship_row.space_y IS NOT NULL
     OR ship_row.local_zone_side IS NOT NULL
     OR ship_row.local_zone_coordinate IS NOT NULL
     OR ship_row.local_zone_trip_id IS NOT NULL
     OR EXISTS(
       SELECT 1 FROM public.ship_planetary_travels AS t
       WHERE t.ship_id=ship_row.id AND t.completed_at IS NULL
     )
     OR EXISTS(
       SELECT 1 FROM public.ship_interplanetary_travels AS t
       WHERE t.ship_id=ship_row.id AND t.completed_at IS NULL
     ) THEN
    RAISE EXCEPTION 'CREW_ASSIGNMENT_ONLY_WHILE_DOCKED' USING ERRCODE='55000';
  END IF;

  SELECT sys.jump_port_planet
  INTO jump_port_planet
  FROM public.systems AS sys
  WHERE sys.x=ship_row.x
    AND sys.y=ship_row.y
    AND sys.z=ship_row.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_SYSTEM_NOT_FOUND' USING ERRCODE='23503';
  END IF;

  IF ship_row.planet_number IS DISTINCT FROM jump_port_planet
     OR EXISTS(
       SELECT 1 FROM public.interstellar_carrier_reservations AS r
       WHERE r.ship_id=ship_row.id
         AND r.status IN ('reserved','boarded','in_transit')
     ) THEN
    RAISE EXCEPTION 'CREW_ASSIGNMENT_ONLY_AT_JUMP_PORT' USING ERRCODE='55000';
  END IF;

  SELECT m.* INTO member_row
  FROM public.crew_members AS m
  WHERE m.id=p_crew_member_id AND m.owner_player_id=uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CREW_MEMBER_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  IF p_assign_to_ship THEN
    IF member_row.status='onboard' AND member_row.assigned_ship_id=ship_row.id THEN
      RETURN jsonb_build_object('status','onboard','crew_member_id',member_row.id);
    END IF;

    SELECT COALESCE(sum(c.crew_capacity),0)::integer INTO berth_capacity
    FROM public.ship_modules AS m
    JOIN public.ship_module_catalog AS c ON c.module_code=m.module_code
    WHERE m.ship_id=ship_row.id;

    onboard_count := private.get_active_ship_crew_count(ship_row.id);
    IF onboard_count>=berth_capacity THEN
      RAISE EXCEPTION 'CREW_BERTH_CAPACITY_REACHED' USING ERRCODE='55000';
    END IF;

    UPDATE public.crew_members
    SET status='onboard',assigned_ship_id=ship_row.id
    WHERE id=member_row.id;
    new_status := 'onboard';
  ELSE
    IF member_row.status='reserve' AND member_row.assigned_ship_id IS NULL THEN
      RETURN jsonb_build_object('status','reserve','crew_member_id',member_row.id);
    END IF;
    IF member_row.assigned_ship_id IS DISTINCT FROM ship_row.id THEN
      RAISE EXCEPTION 'CREW_MEMBER_NOT_ASSIGNED_TO_SHIP' USING ERRCODE='55000';
    END IF;

    IF EXISTS (
      SELECT 1 FROM private.ship_fabrication_jobs jobs
      WHERE jobs.crew_member_id=member_row.id AND jobs.status='processing'
    ) THEN
      RAISE EXCEPTION 'CREW_FABRICATION_IN_PROGRESS' USING ERRCODE='55000';
    END IF;
    UPDATE public.crew_members
    SET status='reserve',assigned_ship_id=NULL
    WHERE id=member_row.id;
    new_status := 'reserve';
  END IF;

  RETURN jsonb_build_object(
    'status',new_status,
    'crew_member_id',member_row.id,
    'berth_capacity',COALESCE(berth_capacity,0),
    'onboard_count',private.get_active_ship_crew_count(ship_row.id)
  );
END;
$function$

CREATE OR REPLACE FUNCTION private.remove_ship_module(p_module_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  s public.ships%ROWTYPE;
  installed public.ship_modules%ROWTYPE;
  c public.ship_module_catalog%ROWTYPE;
  family_count integer := 0;
  used_before numeric(16,9) := 0;
  used_after numeric(16,9) := 0;
  next_cargo numeric(16,9) := 0;
  next_fuel integer;
  next_food integer;
  next_water integer;
  occupied_after numeric(12,2) := 0;
  is_last_cargo_bay boolean := false;
  v_mdas_probe_volume numeric(16,9) := 0;
  v_mdas_probe_quantity integer := 0;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT *
  INTO s
  FROM public.ships
  WHERE player_id = uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT *
  INTO installed
  FROM public.ship_modules
  WHERE id = p_module_id
    AND ship_id = s.id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INSTALLED_MODULE_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO c
  FROM public.ship_module_catalog
  WHERE module_code = installed.module_code
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MODULE_NOT_AVAILABLE' USING ERRCODE = 'P0002';
  END IF;

  IF c.family='fabrication' AND EXISTS (
    SELECT 1 FROM private.ship_fabrication_jobs jobs
    WHERE jobs.ship_id=s.id AND jobs.status='processing'
  ) THEN
    RAISE EXCEPTION 'FABRICATION_IN_PROGRESS' USING ERRCODE='55000';
  END IF;
  SELECT COUNT(*)::integer
  INTO family_count
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND catalog.family = c.family;

  IF c.family NOT IN ('cargo_bay', 'liquid_tank', 'mdas', 'research', 'fabrication')
    AND family_count <= 1
  THEN
    RAISE EXCEPTION 'MODULE_FAMILY_REQUIRED'
      USING ERRCODE = '23514';
  END IF;

  IF c.family = 'liquid_tank' AND EXISTS (
    SELECT 1
    FROM private.ship_liquid_tank_contents AS contents
    WHERE contents.ship_module_id = installed.id
  ) THEN
    RAISE EXCEPTION 'MODULE_RESOURCE_CAPACITY_IN_USE' USING ERRCODE = '23514';
  END IF;

  IF c.family = 'mdas' THEN
    IF EXISTS (
      SELECT 1
      FROM public.ship_mdas_probe_slots slots
      JOIN private.ship_probe_instances instances
        ON instances.id=slots.probe_instance_id
      WHERE slots.module_id=installed.id
        AND instances.status='deployed'
    ) THEN
      RAISE EXCEPTION 'PROBE_DEPLOYED_CANNOT_REMOVE_MDAS'
        USING ERRCODE='23514';
    END IF;

    SELECT COALESCE(SUM(g.cargo_volume_m3), 0), COUNT(*)::integer
    INTO v_mdas_probe_volume, v_mdas_probe_quantity
    FROM public.ship_mdas_probe_slots AS slots
    JOIN public.goods AS g ON g.code = slots.probe_code
    WHERE slots.module_id = installed.id;
  END IF;

  used_before := private.ship_used_cargo_volume(s.id);
  is_last_cargo_bay := c.family = 'cargo_bay' AND family_count = 1;

  IF is_last_cargo_bay THEN
    IF used_before > 0 THEN
      RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
    END IF;
    used_after := 0;
  ELSE
    used_after := used_before + c.packaged_volume_m3 + v_mdas_probe_volume;
  END IF;

  SELECT COALESCE(SUM(catalog.cargo_capacity_m3), 0)
  INTO next_cargo
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  IF used_after > next_cargo THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;

  SELECT
    GREATEST(1, COALESCE(SUM(catalog.fuel_capacity), 0))::integer,
    GREATEST(1, COALESCE(SUM(catalog.food_capacity), 0))::integer,
    GREATEST(1, COALESCE(SUM(catalog.water_capacity), 0))::integer
  INTO next_fuel, next_food, next_water
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  IF s.fuel > next_fuel OR s.food > next_food OR s.water > next_water THEN
    RAISE EXCEPTION 'MODULE_RESOURCE_CAPACITY_IN_USE' USING ERRCODE = '23514';
  END IF;

  SELECT COALESCE(SUM(catalog.physical_volume_m3), 0)
  INTO occupied_after
  FROM public.ship_modules AS current_module
  JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = current_module.module_code
  WHERE current_module.ship_id = s.id
    AND current_module.id <> installed.id;

  IF c.family = 'mdas' THEN
    UPDATE private.ship_probe_instances instances
    SET status='stored',
        deployed_system_x=NULL,deployed_system_y=NULL,deployed_system_z=NULL,
        deployed_ring_index=NULL,deployed_at=NULL,next_cycle_at=NULL,
        updated_at=clock_timestamp()
    FROM public.ship_mdas_probe_slots slots
    WHERE slots.module_id=installed.id
      AND slots.probe_instance_id=instances.id;
  END IF;

  INSERT INTO public.ship_module_inventory (id, ship_id, module_code)
  VALUES (installed.id, s.id, installed.module_code);

  DELETE FROM public.ship_modules
  WHERE id = installed.id
    AND ship_id = s.id;

  SELECT *
  INTO s
  FROM public.ships
  WHERE id = s.id;

  RETURN jsonb_build_object(
    'module_id', installed.id,
    'module_code', c.module_code,
    'module_name', c.name,
    'packaged_volume_m3', CASE WHEN is_last_cargo_bay THEN 0 ELSE c.packaged_volume_m3 END,
    'used_cargo_m3', used_after,
    'cargo_capacity_m3', next_cargo,
    'free_cargo_m3', next_cargo - used_after,
    'occupied_module_volume_m3', occupied_after,
    'hull_volume_m3', s.hull_volume_m3,
    'free_module_volume_m3', s.hull_volume_m3 - occupied_after,
    'recovery_cargo_bay', is_last_cargo_bay,
    'probes_returned_to_storage', CASE WHEN c.family = 'mdas' THEN v_mdas_probe_quantity ELSE 0 END,
    'probe_cargo_volume_returned_m3', CASE WHEN c.family = 'mdas' THEN v_mdas_probe_volume ELSE 0 END
  );
END;
$function$


REVOKE ALL ON FUNCTION private.process_due_ship_fabrication_jobs(integer) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.get_ship_fabrication() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.fabricate_ship_good(text,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION private.get_ship_fabrication() TO authenticated;
GRANT EXECUTE ON FUNCTION private.fabricate_ship_good(text,integer) TO authenticated;

SELECT cron.schedule(
  'spacetica-process-due-fabrication-jobs',
  '1 second',
  'SELECT private.process_due_ship_fabrication_jobs(100);'
);
NOTIFY pgrst,'reload schema';
