-- Restore rescue-board reads and use a 50/50 draw for secondary mission offers.
-- Existing offer rows are not rewritten; new offers use the shared draw.

DROP TRIGGER IF EXISTS planets_seed_planetary_npc_rescue_board ON public.planets;
DROP INDEX IF EXISTS public.planetary_npc_rescue_one_available_per_system_idx;

CREATE INDEX IF NOT EXISTS planetary_npc_rescue_available_board_idx
  ON public.planetary_demand_missions (system_x, system_y, system_z, created_at, id)
  WHERE mission_type = 'npc_rescue' AND status = 'available';

CREATE OR REPLACE FUNCTION private.create_planetary_secondary_mission(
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
  v_mission_id uuid;
BEGIN
  IF random() < 0.50 THEN
    v_mission_id := private.create_planetary_npc_rescue_mission(
      p_system_x, p_system_y, p_system_z
    );
    IF v_mission_id IS NOT NULL THEN
      RETURN v_mission_id;
    END IF;
  END IF;

  RETURN private.create_planetary_demand_mission(
    p_system_x, p_system_y, p_system_z
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.create_planetary_secondary_mission(smallint,smallint,smallint)
  FROM PUBLIC, anon, authenticated;

-- Permit multiple NPC rescue offers in one system.
DO $migration$
DECLARE
  v_definition text;
  v_old text;
BEGIN
  v_definition := pg_get_functiondef(
    'private.create_planetary_npc_rescue_mission(smallint,smallint,smallint)'::regprocedure
  );
  v_old := $old$
  IF EXISTS (
    SELECT 1
    FROM public.planetary_demand_missions m
    WHERE m.system_x = p_system_x AND m.system_y = p_system_y
      AND m.system_z = p_system_z
      AND m.mission_type = 'npc_rescue' AND m.status = 'available'
  ) THEN
    RETURN NULL;
  END IF;

$old$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'NPC_RESCUE_GENERATOR_GUARD_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, '');
  EXECUTE v_definition;
END;
$migration$;

-- Seed ten mixed secondary offers for systems created after this migration.
DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef(
    'private.seed_planetary_demand_board_after_planet_insert()'::regprocedure
  );
  v_old := $old$
    PERFORM private.create_planetary_demand_mission(
      NEW.system_x,
      NEW.system_y,
      NEW.system_z
    );
$old$;
  v_new := $new$
    PERFORM private.create_planetary_secondary_mission(
      NEW.system_x,
      NEW.system_y,
      NEW.system_z
    );
$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'SECONDARY_BOARD_SEED_CALL_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END;
$migration$;

-- Replenish the board with the same 50/50 draw after either mission subtype is accepted.
DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef(
    'private.accept_planetary_demand_mission(uuid)'::regprocedure
  );
  v_old := $old$
  PERFORM private.create_planetary_demand_mission(
    v_ship.x,
    v_ship.y,
    v_ship.z
  );
$old$;
  v_new := $new$
  PERFORM private.create_planetary_secondary_mission(
    v_ship.x,
    v_ship.y,
    v_ship.z
  );
$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'DEMAND_ACCEPT_REPLENISHMENT_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef(
    'private.accept_planetary_npc_rescue_mission(uuid)'::regprocedure
  );
  v_old := $old$
  PERFORM private.create_planetary_npc_rescue_mission(v_ship.x, v_ship.y, v_ship.z);
$old$;
  v_new := $new$
  PERFORM private.create_planetary_secondary_mission(v_ship.x, v_ship.y, v_ship.z);
$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'NPC_RESCUE_ACCEPT_REPLENISHMENT_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END;
$migration$;

-- Rejections live in ship_rescue_mission_rejections, not on acceptance rows.
-- Remove the invalid column predicate that made the whole rescue-board RPC fail.
DO $migration$
DECLARE
  v_definition text;
BEGIN
  v_definition := pg_get_functiondef(
    'public.get_ship_rescue_missions_board()'::regprocedure
  );
  IF position('a.rejected_at' IN v_definition) = 0 THEN
    RAISE EXCEPTION 'INVALID_REJECTION_PREDICATE_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, ' AND a.rejected_at IS NULL', '');
  IF position('a.rejected_at' IN v_definition) > 0 THEN
    RAISE EXCEPTION 'INVALID_REJECTION_PREDICATE_REMAINS';
  END IF;
  EXECUTE v_definition;
END;
$migration$;
