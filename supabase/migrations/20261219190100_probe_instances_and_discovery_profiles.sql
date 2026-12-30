
-- Unique probe units and data-driven ring discovery configuration.

CREATE TABLE private.probe_specifications (
  probe_code text PRIMARY KEY REFERENCES public.goods(code) ON DELETE CASCADE,
  life_capacity_cycles integer NOT NULL CHECK (life_capacity_cycles > 0),
  payload_capacity_m3 numeric(12,6) NOT NULL CHECK (payload_capacity_m3 > 0),
  sampling_interval_seconds integer NOT NULL DEFAULT 180
    CHECK (sampling_interval_seconds = 180),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

INSERT INTO private.probe_specifications (
  probe_code, life_capacity_cycles, payload_capacity_m3, sampling_interval_seconds
) VALUES ('analysis_probe', 24, 5, 180)
ON CONFLICT (probe_code) DO UPDATE
SET life_capacity_cycles = EXCLUDED.life_capacity_cycles,
    payload_capacity_m3 = EXCLUDED.payload_capacity_m3,
    sampling_interval_seconds = EXCLUDED.sampling_interval_seconds,
    updated_at = clock_timestamp();

CREATE TABLE private.ship_probe_instances (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  probe_code text NOT NULL REFERENCES public.goods(code),
  status text NOT NULL DEFAULT 'integrated'
    CHECK (status IN ('integrated', 'deployed', 'stored')),
  life_capacity_cycles integer NOT NULL CHECK (life_capacity_cycles > 0),
  remaining_life_cycles integer NOT NULL
    CHECK (remaining_life_cycles >= 0 AND remaining_life_cycles <= life_capacity_cycles),
  cycles_completed integer NOT NULL DEFAULT 0 CHECK (cycles_completed >= 0),
  capacity_m3 numeric(12,6) NOT NULL CHECK (capacity_m3 > 0),
  deployed_system_x smallint,
  deployed_system_y smallint,
  deployed_system_z smallint,
  deployed_ring_index smallint CHECK (deployed_ring_index BETWEEN 0 AND 5),
  deployed_at timestamptz,
  next_cycle_at timestamptz,
  stop_reason text CHECK (stop_reason IS NULL OR stop_reason IN ('capacity_full','life_exhausted')),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (
    (status = 'deployed'
      AND deployed_system_x IS NOT NULL AND deployed_system_y IS NOT NULL
      AND deployed_system_z IS NOT NULL AND deployed_ring_index IS NOT NULL
      AND deployed_at IS NOT NULL AND next_cycle_at IS NOT NULL)
    OR
    (status <> 'deployed'
      AND deployed_system_x IS NULL AND deployed_system_y IS NULL
      AND deployed_system_z IS NULL AND deployed_ring_index IS NULL
      AND deployed_at IS NULL AND next_cycle_at IS NULL)
  )
);

CREATE INDEX ship_probe_instances_ship_status_idx
  ON private.ship_probe_instances(ship_id,status,created_at);

CREATE TABLE private.ship_probe_contents (
  probe_instance_id uuid NOT NULL
    REFERENCES private.ship_probe_instances(id) ON DELETE CASCADE,
  good_code text NOT NULL REFERENCES public.goods(code),
  quantity numeric(18,6) NOT NULL CHECK (quantity > 0),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (probe_instance_id,good_code)
);

ALTER TABLE public.ship_mdas_probe_slots ADD COLUMN probe_instance_id uuid;

DO $backfill$
DECLARE
  r record;
  v_id uuid;
  v_spec private.probe_specifications%ROWTYPE;
BEGIN
  FOR r IN
    SELECT slots.module_id,slots.slot_number,slots.probe_code,modules.ship_id
    FROM public.ship_mdas_probe_slots slots
    JOIN public.ship_modules modules ON modules.id=slots.module_id
    WHERE slots.probe_instance_id IS NULL
    ORDER BY slots.module_id,slots.slot_number
  LOOP
    SELECT * INTO v_spec FROM private.probe_specifications
    WHERE probe_code=r.probe_code;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'PROBE_SPECIFICATION_MISSING: %',r.probe_code;
    END IF;
    v_id:=gen_random_uuid();
    INSERT INTO private.ship_probe_instances(
      id,ship_id,probe_code,status,life_capacity_cycles,
      remaining_life_cycles,cycles_completed,capacity_m3
    ) VALUES (
      v_id,r.ship_id,r.probe_code,'integrated',
      v_spec.life_capacity_cycles,v_spec.life_capacity_cycles,0,
      v_spec.payload_capacity_m3
    );
    UPDATE public.ship_mdas_probe_slots
    SET probe_instance_id=v_id
    WHERE module_id=r.module_id AND slot_number=r.slot_number;
  END LOOP;
END;
$backfill$;

ALTER TABLE public.ship_mdas_probe_slots
  ALTER COLUMN probe_instance_id SET NOT NULL,
  ADD CONSTRAINT ship_mdas_probe_slots_instance_key UNIQUE(probe_instance_id),
  ADD CONSTRAINT ship_mdas_probe_slots_instance_fkey
    FOREIGN KEY(probe_instance_id)
    REFERENCES private.ship_probe_instances(id) ON DELETE RESTRICT;

ALTER TABLE private.ship_probe_instances ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.ship_probe_contents ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.probe_specifications ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.ship_probe_instances FROM PUBLIC,anon,authenticated;
REVOKE ALL ON private.ship_probe_contents FROM PUBLIC,anon,authenticated;
REVOKE ALL ON private.probe_specifications FROM PUBLIC,anon,authenticated;

CREATE TABLE private.probe_ring_sampling_config (
  ring_index smallint PRIMARY KEY CHECK(ring_index BETWEEN 0 AND 5),
  discovery_probability numeric(6,5) NOT NULL
    CHECK(discovery_probability BETWEEN 0 AND 1),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

INSERT INTO private.probe_ring_sampling_config(ring_index,discovery_probability)
SELECT n,0.35 FROM generate_series(0,5) AS n
ON CONFLICT(ring_index) DO UPDATE
SET discovery_probability=EXCLUDED.discovery_probability,
    updated_at=clock_timestamp();

CREATE TABLE private.probe_resource_discovery_profiles (
  good_code text NOT NULL REFERENCES public.goods(code) ON DELETE CASCADE,
  ring_index smallint NOT NULL CHECK(ring_index BETWEEN 0 AND 5),
  selection_weight numeric(12,4) NOT NULL CHECK(selection_weight>0),
  quantity_min numeric(18,6) NOT NULL CHECK(quantity_min>0),
  quantity_max numeric(18,6) NOT NULL CHECK(quantity_max>=quantity_min),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(good_code,ring_index)
);

CREATE INDEX probe_resource_discovery_profiles_ring_idx
  ON private.probe_resource_discovery_profiles(ring_index,good_code);

ALTER TABLE private.probe_ring_sampling_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.probe_resource_discovery_profiles ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.probe_ring_sampling_config FROM PUBLIC,anon,authenticated;
REVOKE ALL ON private.probe_resource_discovery_profiles FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.validate_probe_discovery_profile()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE g public.goods%ROWTYPE;
BEGIN
  SELECT * INTO g FROM public.goods WHERE code=NEW.good_code;
  IF NOT FOUND OR g.discovery_class IS NULL OR g.probe_type IS NOT NULL THEN
    RAISE EXCEPTION 'GOOD_NOT_DISCOVERABLE' USING ERRCODE='23514';
  END IF;
  IF g.discovery_class='raw'
     AND NEW.ring_index NOT BETWEEN g.generation AND g.generation+2 THEN
    RAISE EXCEPTION 'RAW_GOOD_OUTSIDE_GENERATION_RANGE' USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.validate_probe_discovery_profile()
  FROM PUBLIC,anon,authenticated;
CREATE TRIGGER validate_probe_discovery_profile
BEFORE INSERT OR UPDATE ON private.probe_resource_discovery_profiles
FOR EACH ROW EXECUTE FUNCTION private.validate_probe_discovery_profile();

-- Generation-I raw goods can only occur in rings I, II and III.
-- Selection weights and quantity ranges are tunable live configuration.
INSERT INTO private.probe_resource_discovery_profiles(
  good_code,ring_index,selection_weight,quantity_min,quantity_max
)
SELECT g.code,ring.ring_index,
  CASE g.code
    WHEN 'copper_ore' THEN 100 WHEN 'water' THEN 85
    WHEN 'petreoro' THEN 75 WHEN 'spatial_viscosity' THEN 65 ELSE 50 END,
  CASE g.code
    WHEN 'copper_ore' THEN CASE ring.ring_index WHEN 1 THEN 500 WHEN 2 THEN 250 ELSE 100 END
    WHEN 'water' THEN CASE ring.ring_index WHEN 1 THEN 400 WHEN 2 THEN 250 ELSE 100 END
    WHEN 'petreoro' THEN CASE ring.ring_index WHEN 1 THEN 250 WHEN 2 THEN 150 ELSE 80 END
    WHEN 'spatial_viscosity' THEN CASE ring.ring_index WHEN 1 THEN 150 WHEN 2 THEN 100 ELSE 50 END
  END,
  CASE g.code
    WHEN 'copper_ore' THEN CASE ring.ring_index WHEN 1 THEN 1200 WHEN 2 THEN 800 ELSE 450 END
    WHEN 'water' THEN CASE ring.ring_index WHEN 1 THEN 1000 WHEN 2 THEN 700 ELSE 400 END
    WHEN 'petreoro' THEN CASE ring.ring_index WHEN 1 THEN 700 WHEN 2 THEN 500 ELSE 300 END
    WHEN 'spatial_viscosity' THEN CASE ring.ring_index WHEN 1 THEN 450 WHEN 2 THEN 300 ELSE 200 END
  END
FROM public.goods g
CROSS JOIN (VALUES(1::smallint),(2::smallint),(3::smallint)) ring(ring_index)
WHERE g.discovery_class='raw'
  AND g.generation=1
  AND g.code IN('copper_ore','water','petreoro','spatial_viscosity')
ON CONFLICT(good_code,ring_index) DO UPDATE
SET selection_weight=EXCLUDED.selection_weight,
    quantity_min=EXCLUDED.quantity_min,
    quantity_max=EXCLUDED.quantity_max,
    updated_at=clock_timestamp();

-- Activate previously learned resource-discovery passives.
UPDATE private.crew_member_knowledge
SET knowledge_definition=knowledge_definition || jsonb_build_object(
  'status','active',
  'discovery_chance_bonus',0.03,
  'discovery_weight_multiplier',1.15,
  'quantity_multiplier',1.10
)
WHERE knowledge_type='passive'
  AND knowledge_code IN('resource_discovery:copper_ore','resource_discovery:spatial_viscosity');

UPDATE private.crew_research_node_catalog
SET reward_definition=jsonb_set(
  reward_definition,'{passive}',
  COALESCE(reward_definition->'passive','{}'::jsonb)
  || jsonb_build_object(
    'status','active','discovery_chance_bonus',0.03,
    'discovery_weight_multiplier',1.15,'quantity_multiplier',1.10
  ),true
),
updated_at=clock_timestamp()
WHERE node_code IN('science_mineralogy_1','agriculture_culinary_1')
  AND reward_definition ? 'passive';

CREATE OR REPLACE FUNCTION private.probe_research_modifiers(
  p_ship_id uuid,p_good_code text
)
RETURNS TABLE(
  discovery_chance_bonus numeric,
  selection_weight_multiplier numeric,
  quantity_multiplier numeric
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  WITH passives AS (
    SELECT knowledge.knowledge_code,knowledge.knowledge_definition,
      ROW_NUMBER() OVER(
        PARTITION BY knowledge.knowledge_code
        ORDER BY member.hired_at,member.id
      )::numeric duplicate_order
    FROM private.crew_member_knowledge knowledge
    JOIN public.crew_members member ON member.id=knowledge.crew_member_id
    WHERE member.owner_player_id=auth.uid()
      AND member.assigned_ship_id=p_ship_id
      AND member.status='onboard'
      AND knowledge.knowledge_type='passive'
      AND knowledge.knowledge_definition->>'effect'='resource_discovery'
      AND knowledge.knowledge_definition->>'status'='active'
  )
  SELECT
    COALESCE(SUM(
      COALESCE((knowledge_definition->>'discovery_chance_bonus')::numeric,0)
      / duplicate_order
    ),0),
    1+COALESCE(SUM(
      (COALESCE((knowledge_definition->>'discovery_weight_multiplier')::numeric,1)-1)
      / duplicate_order
    ) FILTER(WHERE knowledge_code='resource_discovery:'||p_good_code),0),
    1+COALESCE(SUM(
      (COALESCE((knowledge_definition->>'quantity_multiplier')::numeric,1)-1)
      / duplicate_order
    ) FILTER(WHERE knowledge_code='resource_discovery:'||p_good_code),0)
  FROM passives;
$function$;

REVOKE ALL ON FUNCTION private.probe_research_modifiers(uuid,text)
  FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.probe_content_volume(p_probe_instance_id uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT COALESCE(SUM(contents.quantity*goods.cargo_volume_m3),0)
  FROM private.ship_probe_contents contents
  JOIN public.goods goods ON goods.code=contents.good_code
  WHERE contents.probe_instance_id=p_probe_instance_id;
$function$;

CREATE OR REPLACE FUNCTION private.get_probe_instance_summary(p_probe_instance_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v private.ship_probe_instances%ROWTYPE;
  g public.goods%ROWTYPE;
  used_volume numeric(12,6);
  contents_json jsonb;
BEGIN
  SELECT instances.* INTO v
  FROM private.ship_probe_instances instances
  JOIN public.ships ships ON ships.id=instances.ship_id
  WHERE instances.id=p_probe_instance_id AND ships.player_id=auth.uid();
  IF NOT FOUND THEN RETURN NULL; END IF;

  SELECT * INTO g FROM public.goods WHERE code=v.probe_code;
  used_volume:=private.probe_content_volume(v.id);
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'good_code',goods.code,'name',goods.name,'quantity',contents.quantity,
    'quantity_unit',goods.quantity_unit,
    'volume_m3',contents.quantity*goods.cargo_volume_m3
  ) ORDER BY goods.name),'[]'::jsonb)
  INTO contents_json
  FROM private.ship_probe_contents contents
  JOIN public.goods goods ON goods.code=contents.good_code
  WHERE contents.probe_instance_id=v.id;

  RETURN jsonb_build_object(
    'id',v.id,'probe_code',g.code,'probe_name',g.name,'probe_type',g.probe_type,
    'status',v.status,'remaining_life_cycles',v.remaining_life_cycles,
    'life_capacity_cycles',v.life_capacity_cycles,'cycles_completed',v.cycles_completed,
    'capacity_m3',v.capacity_m3,'used_capacity_m3',used_volume,
    'free_capacity_m3',GREATEST(0,v.capacity_m3-used_volume),
    'stop_reason',v.stop_reason,'deployed_ring_index',v.deployed_ring_index,
    'deployed_system_x',v.deployed_system_x,'deployed_system_y',v.deployed_system_y,
    'deployed_system_z',v.deployed_system_z,'deployed_at',v.deployed_at,
    'next_cycle_at',v.next_cycle_at,'contents',contents_json
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.probe_content_volume(uuid)
  FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.get_probe_instance_summary(uuid)
  FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.ship_used_cargo_volume(p_ship_id uuid)
RETURNS numeric LANGUAGE sql STABLE SET search_path TO ''
AS $function$
  SELECT
    COALESCE((
      SELECT SUM(i.quantity*g.cargo_volume_m3)
      FROM public.ship_inventory i
      JOIN public.goods g ON g.code=i.good_code
      WHERE i.ship_id=p_ship_id
        AND g.probe_type IS NULL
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
    ),0);
$function$;

CREATE OR REPLACE FUNCTION private.ship_sellable_good_quantity(p_ship_id uuid,p_good_code text)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN g.probe_type IS NOT NULL THEN
      COALESCE((
        SELECT i.quantity::numeric FROM public.ship_probe_inventory i
        WHERE i.ship_id=p_ship_id AND i.probe_code=p_good_code
      ),0)
      + COALESCE((
        SELECT COUNT(*)::numeric FROM private.ship_probe_instances instances
        WHERE instances.ship_id=p_ship_id AND instances.probe_code=p_good_code
          AND instances.status='stored'
          AND NOT EXISTS(
            SELECT 1 FROM private.ship_probe_contents contents
            WHERE contents.probe_instance_id=instances.id
          )
      ),0)
    ELSE
      COALESCE((
        SELECT i.quantity FROM public.ship_inventory i
        WHERE i.ship_id=p_ship_id AND i.good_code=p_good_code
      ),0)
      + CASE WHEN g.physical_state='liquid' AND g.quantity_unit='L' THEN COALESCE((
        SELECT SUM(contents.quantity_l)
        FROM private.ship_liquid_tank_contents contents
        JOIN public.ship_modules m ON m.id=contents.ship_module_id
        JOIN public.ship_module_catalog c ON c.module_code=m.module_code
        WHERE m.ship_id=p_ship_id AND c.family='liquid_tank'
          AND contents.good_code=p_good_code
      ),0) ELSE 0 END
  END
  FROM public.goods g WHERE g.code=p_good_code;
$function$;

CREATE OR REPLACE FUNCTION private.remove_ship_liquid_stock(
  p_ship_id uuid,p_good_code text,p_quantity numeric
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  tank record;
  remaining numeric(18,6):=p_quantity;
  take_quantity numeric(18,6);
  inventory_quantity numeric(14,6);
  v_probe_type text;
  probe_stock integer:=0;
  stored_probe_id uuid;
BEGIN
  IF p_quantity IS NULL OR p_quantity<=0 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE='22023';
  END IF;

  SELECT probe_type INTO v_probe_type FROM public.goods WHERE code=p_good_code;

  IF v_probe_type IS NOT NULL THEN
    IF p_quantity<>trunc(p_quantity) THEN
      RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE='22023';
    END IF;

    SELECT COALESCE(quantity,0) INTO probe_stock
    FROM public.ship_probe_inventory
    WHERE ship_id=p_ship_id AND probe_code=p_good_code
    FOR UPDATE;

    take_quantity:=LEAST(remaining,probe_stock);
    IF take_quantity>0 THEN
      IF probe_stock=take_quantity THEN
        DELETE FROM public.ship_probe_inventory
        WHERE ship_id=p_ship_id AND probe_code=p_good_code;
      ELSE
        UPDATE public.ship_probe_inventory
        SET quantity=quantity-take_quantity::integer,updated_at=clock_timestamp()
        WHERE ship_id=p_ship_id AND probe_code=p_good_code;
      END IF;
      remaining:=remaining-take_quantity;
    END IF;

    WHILE remaining>0 LOOP
      SELECT instances.id INTO stored_probe_id
      FROM private.ship_probe_instances instances
      WHERE instances.ship_id=p_ship_id AND instances.probe_code=p_good_code
        AND instances.status='stored'
        AND NOT EXISTS(
          SELECT 1 FROM private.ship_probe_contents contents
          WHERE contents.probe_instance_id=instances.id
        )
      ORDER BY instances.created_at,instances.id
      FOR UPDATE SKIP LOCKED LIMIT 1;

      IF NOT FOUND THEN
        RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE='23514';
      END IF;
      DELETE FROM private.ship_probe_instances WHERE id=stored_probe_id;
      remaining:=remaining-1;
    END LOOP;
    RETURN;
  END IF;

  FOR tank IN
    SELECT contents.ship_module_id,contents.quantity_l
    FROM private.ship_liquid_tank_contents contents
    JOIN public.ship_modules m ON m.id=contents.ship_module_id
    JOIN public.ship_module_catalog c ON c.module_code=m.module_code
    WHERE m.ship_id=p_ship_id AND c.family='liquid_tank'
      AND contents.good_code=p_good_code
    ORDER BY m.installed_at,m.id
    FOR UPDATE OF contents
  LOOP
    EXIT WHEN remaining<=0.0000005;
    take_quantity:=LEAST(remaining,tank.quantity_l);
    IF tank.quantity_l-take_quantity<=0.0000005 THEN
      DELETE FROM private.ship_liquid_tank_contents
      WHERE ship_module_id=tank.ship_module_id;
    ELSE
      UPDATE private.ship_liquid_tank_contents
      SET quantity_l=quantity_l-take_quantity,updated_at=clock_timestamp()
      WHERE ship_module_id=tank.ship_module_id;
    END IF;
    remaining:=GREATEST(0,remaining-take_quantity);
  END LOOP;

  IF remaining>0.0000005 THEN
    SELECT i.quantity INTO inventory_quantity
    FROM public.ship_inventory i
    WHERE i.ship_id=p_ship_id AND i.good_code=p_good_code
    FOR UPDATE;
    IF NOT FOUND OR inventory_quantity<remaining THEN
      RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE='23514';
    END IF;
    IF inventory_quantity-remaining<=0.0000005 THEN
      DELETE FROM public.ship_inventory
      WHERE ship_id=p_ship_id AND good_code=p_good_code;
    ELSE
      UPDATE public.ship_inventory
      SET quantity=quantity-remaining,updated_at=clock_timestamp()
      WHERE ship_id=p_ship_id AND good_code=p_good_code;
    END IF;
  END IF;
END;
$function$;
