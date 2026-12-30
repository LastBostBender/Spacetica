
-- First operational fabrication recipes and reserved-storage-only inputs.
INSERT INTO public.goods (
  code,name,branch,category,functional_type,sales_channel,
  physical_state,quantity_unit,bulk_density_kg_m3,cargo_volume_m3,
  reference_price_credits,generation,discovery_class,market_buyable,
  fuel_type,food_units_per_item,water_units_per_item,probe_type
)
VALUES ('cobrelite_bar','Barra de cobrelita','science','material','commodity','market',
  'discrete','unit',NULL,0.001500000,120,1,'refined',true,NULL,NULL,NULL,NULL)
ON CONFLICT (code) DO UPDATE
SET name=EXCLUDED.name,branch=EXCLUDED.branch,category=EXCLUDED.category,
    functional_type=EXCLUDED.functional_type,sales_channel=EXCLUDED.sales_channel,
    physical_state=EXCLUDED.physical_state,quantity_unit=EXCLUDED.quantity_unit,
    bulk_density_kg_m3=EXCLUDED.bulk_density_kg_m3,cargo_volume_m3=EXCLUDED.cargo_volume_m3,
    reference_price_credits=EXCLUDED.reference_price_credits,generation=EXCLUDED.generation,
    discovery_class=EXCLUDED.discovery_class,market_buyable=EXCLUDED.market_buyable,
    fuel_type=NULL,food_units_per_item=NULL,water_units_per_item=NULL,probe_type=NULL;

CREATE TABLE IF NOT EXISTS private.ship_fabrication_recipe_catalog (
  recipe_code text PRIMARY KEY,
  output_good_code text NOT NULL UNIQUE REFERENCES public.goods(code) ON DELETE RESTRICT,
  output_quantity integer NOT NULL DEFAULT 1 CHECK(output_quantity>0),
  description text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE IF NOT EXISTS private.ship_fabrication_recipe_ingredients (
  recipe_code text NOT NULL REFERENCES private.ship_fabrication_recipe_catalog(recipe_code) ON DELETE CASCADE,
  good_code text NOT NULL REFERENCES public.goods(code) ON DELETE RESTRICT,
  ingredient_quantity numeric(14,3) NOT NULL CHECK(ingredient_quantity>0),
  storage_source text NOT NULL CHECK(storage_source IN ('cargo','reserve_tank')),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(recipe_code,good_code)
);
ALTER TABLE private.ship_fabrication_recipe_catalog ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.ship_fabrication_recipe_ingredients ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.ship_fabrication_recipe_catalog FROM PUBLIC,anon,authenticated;
REVOKE ALL ON TABLE private.ship_fabrication_recipe_ingredients FROM PUBLIC,anon,authenticated;
GRANT USAGE ON SCHEMA private TO authenticated;

INSERT INTO private.ship_fabrication_recipe_catalog(recipe_code,output_good_code,output_quantity,description)
VALUES
 ('cobrelite_bar','cobrelite_bar',1,'Refina mineral de cobre con Petreoro para obtener una barra compacta de cobrelita.'),
 ('freeze_dried_protein','freeze_dried_protein',1,'Procesa viscosidad espacial y agua para obtener un kilogramo de proteína liofilizada.')
ON CONFLICT(recipe_code) DO UPDATE
SET output_good_code=EXCLUDED.output_good_code,output_quantity=EXCLUDED.output_quantity,
    description=EXCLUDED.description,updated_at=clock_timestamp();
DELETE FROM private.ship_fabrication_recipe_ingredients WHERE recipe_code IN ('cobrelite_bar','freeze_dried_protein');
INSERT INTO private.ship_fabrication_recipe_ingredients(recipe_code,good_code,ingredient_quantity,storage_source)
VALUES ('cobrelite_bar','copper_ore',10,'cargo'),
       ('cobrelite_bar','petreoro',2,'reserve_tank'),
       ('freeze_dried_protein','spatial_viscosity',7,'reserve_tank'),
       ('freeze_dried_protein','water',3,'reserve_tank');

UPDATE private.crew_research_node_catalog
SET summary='Mejora el hallazgo de Viscosidad espacial y establece el conocimiento para elaborar Pizza sintética y Proteína liofilizada.',
    reward_definition=jsonb_set(
      COALESCE(reward_definition,'{}'::jsonb),'{recipes}',
      CASE WHEN COALESCE(reward_definition->'recipes','[]'::jsonb) @> '["freeze_dried_protein"]'::jsonb
        THEN COALESCE(reward_definition->'recipes','[]'::jsonb)
        ELSE COALESCE(reward_definition->'recipes','[]'::jsonb) || '["freeze_dried_protein"]'::jsonb END,
      true
    ),
    content_configured=true,updated_at=clock_timestamp()
WHERE class_code='agriculture' AND rank=1 AND node_index=1;

DO $backfill_protein_recipe$
DECLARE v_member record;
BEGIN
  FOR v_member IN
    SELECT m.id,np.unlocked_at FROM public.crew_members m
    JOIN private.crew_research_node_progress np ON np.crew_member_id=m.id
      AND np.class_code='agriculture' AND np.rank=1 AND np.node_index=1
    WHERE m.class_code='agriculture' AND np.status='unlocked'
  LOOP
    PERFORM private.grant_crew_member_node_knowledge(
      v_member.id,'agriculture'::text,1::smallint,1::smallint,
      COALESCE(v_member.unlocked_at,clock_timestamp())
    );
  END LOOP;
END;
$backfill_protein_recipe$;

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
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.* INTO v_ship
  FROM public.ships s
  WHERE s.player_id = v_uid
  ORDER BY s.created_at DESC
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.ship_modules m
    JOIN public.ship_module_catalog c ON c.module_code = m.module_code
    WHERE m.ship_id = v_ship.id AND c.family = 'fabrication'
  ) THEN
    RAISE EXCEPTION 'FABRICATION_MODULE_NOT_INSTALLED' USING ERRCODE = '55000';
  END IF;

  v_free_cargo := GREATEST(
    0, v_ship.cargo_capacity_m3 - private.ship_used_cargo_volume(v_ship.id)
  );

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'recipe_code', r.recipe_code,
        'output_good_code', output_good.code,
        'output_name', output_good.name,
        'output_quantity', r.output_quantity,
        'output_quantity_unit', output_good.quantity_unit,
        'output_cargo_volume_m3', output_good.cargo_volume_m3,
        'output_reference_price_credits', output_good.reference_price_credits,
        'description', r.description,
        'unlocked', private.ship_has_active_crew_knowledge(v_ship.id, 'recipe', r.recipe_code),
        'specialist_name', (
          SELECT member.personal_name
          FROM private.crew_member_knowledge knowledge
          JOIN public.crew_members member ON member.id = knowledge.crew_member_id
          WHERE member.owner_player_id = v_uid
            AND member.assigned_ship_id = v_ship.id
            AND member.status = 'onboard'
            AND knowledge.knowledge_type = 'recipe'
            AND knowledge.knowledge_code = r.recipe_code
          ORDER BY member.hired_at, member.id
          LIMIT 1
        ),
        'ingredients', ingredients.payload,
        'max_batches', GREATEST(
          0,
          LEAST(
            ingredients.max_batches,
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
  CROSS JOIN LATERAL (
    SELECT
      COALESCE(
        jsonb_agg(
          jsonb_build_object(
            'good_code', available.good_code,
            'name', available.good_name,
            'quantity_required', available.ingredient_quantity,
            'quantity_unit', available.quantity_unit,
            'storage_source', available.storage_source,
            'available_quantity', available.available_quantity
          ) ORDER BY available.good_name
        ), '[]'::jsonb
      ) AS payload,
      COALESCE(
        MIN(FLOOR(available.available_quantity / available.ingredient_quantity)),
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
            SELECT inventory.quantity FROM public.ship_inventory inventory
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
  ) ingredients;

  RETURN jsonb_build_object(
    'recipes', COALESCE(v_recipes, '[]'::jsonb),
    'cargo_free_m3', v_free_cargo,
    'cargo_capacity_m3', v_ship.cargo_capacity_m3,
    'server_now', clock_timestamp()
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
  v_ingredient record;
  v_tank record;
  v_event_id uuid := gen_random_uuid();
  v_available numeric(16,6);
  v_required numeric(16,6);
  v_remaining numeric(16,6);
  v_take numeric(16,6);
  v_tank_remaining numeric(16,6);
  v_output_quantity integer;
  v_free_cargo numeric(16,9);
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;
  IF p_recipe_code IS NULL OR btrim(p_recipe_code) = ''
     OR p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 10000 THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT s.* INTO v_ship
  FROM public.ships s
  WHERE s.player_id = v_uid
  ORDER BY s.created_at DESC
  LIMIT 1
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.ship_modules m
    JOIN public.ship_module_catalog c ON c.module_code = m.module_code
    WHERE m.ship_id = v_ship.id AND c.family = 'fabrication'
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

  SELECT member.* INTO v_specialist
  FROM public.crew_members member
  JOIN private.crew_member_knowledge knowledge ON knowledge.crew_member_id = member.id
  WHERE member.owner_player_id = v_uid
    AND member.assigned_ship_id = v_ship.id
    AND member.status = 'onboard'
    AND knowledge.knowledge_type = 'recipe'
    AND knowledge.knowledge_code = v_recipe.recipe_code
  ORDER BY member.hired_at, member.id
  LIMIT 1
  FOR UPDATE OF member;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FABRICATION_RECIPE_NOT_UNLOCKED' USING ERRCODE = '55000';
  END IF;

  SELECT g.* INTO v_output_good
  FROM public.goods g
  WHERE g.code = v_recipe.output_good_code
  FOR SHARE;
  IF NOT FOUND OR v_output_good.physical_state = 'liquid'
     OR v_output_good.quantity_unit = 'L' THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_OUTPUT' USING ERRCODE = '22023';
  END IF;

  v_output_quantity := v_recipe.output_quantity * p_quantity;
  v_free_cargo := v_ship.cargo_capacity_m3 - private.ship_used_cargo_volume(v_ship.id);
  IF v_free_cargo + 0.000000001 < v_output_quantity * v_output_good.cargo_volume_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;

  FOR v_ingredient IN
    SELECT ingredient.good_code, ingredient.ingredient_quantity, ingredient.storage_source
    FROM private.ship_fabrication_recipe_ingredients ingredient
    WHERE ingredient.recipe_code = v_recipe.recipe_code
    ORDER BY ingredient.good_code
  LOOP
    v_required := v_ingredient.ingredient_quantity * p_quantity;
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
        SET quantity = quantity - v_required, updated_at = clock_timestamp()
        WHERE ship_id = v_ship.id AND good_code = v_ingredient.good_code;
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
          SET quantity_l = v_tank_remaining, updated_at = clock_timestamp()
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

    v_available := 0;
  END LOOP;

  INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
  VALUES (v_ship.id, v_output_good.code, v_output_quantity, clock_timestamp())
  ON CONFLICT (ship_id, good_code)
  DO UPDATE SET
    quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
    updated_at = clock_timestamp();

  PERFORM private.record_crew_fabrication(
    v_event_id, v_specialist.id, v_ship.id, v_output_good.code, v_output_quantity
  );

  RETURN jsonb_build_object(
    'recorded', true,
    'recipe_code', v_recipe.recipe_code,
    'good_code', v_output_good.code,
    'quantity', v_output_quantity,
    'quantity_unit', v_output_good.quantity_unit,
    'specialist_name', v_specialist.personal_name,
    'cargo_used_m3', private.ship_used_cargo_volume(v_ship.id),
    'cargo_capacity_m3', v_ship.cargo_capacity_m3
  );
END;
$function$

CREATE OR REPLACE FUNCTION public.get_ship_fabrication()
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ SELECT private.get_ship_fabrication(); $function$

CREATE OR REPLACE FUNCTION public.fabricate_ship_good(p_recipe_code text, p_quantity integer)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$ SELECT private.fabricate_ship_good(p_recipe_code, p_quantity); $function$


REVOKE ALL ON FUNCTION private.get_ship_fabrication() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.fabricate_ship_good(text,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION private.get_ship_fabrication() TO authenticated;
GRANT EXECUTE ON FUNCTION private.fabricate_ship_good(text,integer) TO authenticated;
REVOKE ALL ON FUNCTION public.get_ship_fabrication() FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.fabricate_ship_good(text,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_ship_fabrication() TO authenticated;
GRANT EXECUTE ON FUNCTION public.fabricate_ship_good(text,integer) TO authenticated;
NOTIFY pgrst,'reload schema';
