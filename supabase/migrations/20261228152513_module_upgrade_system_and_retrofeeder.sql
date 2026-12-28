ALTER TABLE public.ship_module_catalog ADD COLUMN IF NOT EXISTS max_upgrades smallint NOT NULL DEFAULT 0;
UPDATE public.ship_module_catalog SET max_upgrades=1 WHERE generation=1;
DO $constraints$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.ship_module_catalog'::regclass AND conname='ship_module_catalog_generation_one_upgrade_capacity') THEN
  ALTER TABLE public.ship_module_catalog ADD CONSTRAINT ship_module_catalog_generation_one_upgrade_capacity CHECK (generation<>1 OR max_upgrades=1);
 END IF;
END; $constraints$;

UPDATE public.goods SET category='equipment',functional_type='module_upgrade',sales_channel='workshop',market_buyable=false WHERE code='engine_drip_retrofeeder';

CREATE TABLE IF NOT EXISTS private.ship_module_upgrade_catalog (
 good_code text PRIMARY KEY REFERENCES public.goods(code) ON DELETE RESTRICT,
 compatible_family text NOT NULL CHECK (compatible_family=btrim(compatible_family) AND compatible_family<>''),
 compatible_generation smallint NOT NULL CHECK (compatible_generation>=1),
 description text NOT NULL DEFAULT '',
 effects jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(effects)='object'),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT ship_module_upgrade_catalog_fuel_bonus_nonnegative CHECK (
  NOT (effects ? 'fuel_capacity_bonus_l')
  OR ((effects->>'fuel_capacity_bonus_l' ~ '^[0-9]+$') AND (effects->>'fuel_capacity_bonus_l')::integer>=0)
 )
);
CREATE TABLE IF NOT EXISTS private.ship_module_upgrades (
 ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
 module_instance_id uuid NOT NULL,
 upgrade_code text NOT NULL REFERENCES private.ship_module_upgrade_catalog(good_code) ON DELETE RESTRICT,
 installed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 acquisition_price_credits bigint NOT NULL DEFAULT 0 CHECK (acquisition_price_credits>=0),
 PRIMARY KEY(module_instance_id,upgrade_code)
);
CREATE INDEX IF NOT EXISTS ship_module_upgrades_ship_id_idx ON private.ship_module_upgrades(ship_id);
ALTER TABLE private.ship_module_upgrade_catalog ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.ship_module_upgrades ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.ship_module_upgrade_catalog FROM PUBLIC,anon,authenticated;
REVOKE ALL ON TABLE private.ship_module_upgrades FROM PUBLIC,anon,authenticated;

INSERT INTO private.ship_module_upgrade_catalog(good_code,compatible_family,compatible_generation,description,effects)
VALUES('engine_drip_retrofeeder','engine',1,'Aumenta en 20 L la capacidad máxima de combustible del motor.',jsonb_build_object('fuel_capacity_bonus_l',20))
ON CONFLICT(good_code) DO UPDATE SET compatible_family=EXCLUDED.compatible_family,compatible_generation=EXCLUDED.compatible_generation,description=EXCLUDED.description,effects=EXCLUDED.effects;

CREATE OR REPLACE FUNCTION private.module_instance_fuel_bonus(p_module_instance_id uuid)
RETURNS integer LANGUAGE sql STABLE SET search_path TO ''
AS $function$
 SELECT COALESCE(SUM(COALESCE(NULLIF(catalog.effects->>'fuel_capacity_bonus_l','')::integer,0)),0)::integer
 FROM private.ship_module_upgrades installed
 JOIN private.ship_module_upgrade_catalog catalog ON catalog.good_code=installed.upgrade_code
 WHERE installed.module_instance_id=p_module_instance_id;
$function$;

CREATE OR REPLACE FUNCTION private.ship_effective_fuel_capacity(p_ship_id uuid,p_excluded_module_id uuid DEFAULT NULL)
RETURNS integer LANGUAGE sql STABLE SET search_path TO ''
AS $function$
 SELECT (COALESCE(SUM(c.fuel_capacity),0)+COALESCE(SUM(private.module_instance_fuel_bonus(m.id)),0))::integer
 FROM public.ship_modules m
 JOIN public.ship_module_catalog c ON c.module_code=m.module_code
 WHERE m.ship_id=p_ship_id AND (p_excluded_module_id IS NULL OR m.id<>p_excluded_module_id);
$function$;

CREATE OR REPLACE FUNCTION private.get_module_upgrades_json(p_module_instance_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO ''
AS $function$
 SELECT COALESCE(jsonb_agg(jsonb_build_object('good_code',installed.upgrade_code,'name',good.name,'description',catalog.description,'effects',catalog.effects,'installed_at',installed.installed_at) ORDER BY installed.installed_at,installed.upgrade_code),'[]'::jsonb)
 FROM private.ship_module_upgrades installed
 JOIN private.ship_module_upgrade_catalog catalog ON catalog.good_code=installed.upgrade_code
 JOIN public.goods good ON good.code=installed.upgrade_code
 WHERE installed.module_instance_id=p_module_instance_id;
$function$;

CREATE OR REPLACE FUNCTION private.get_available_module_upgrades_json(p_ship_id uuid,p_family text,p_generation smallint)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO ''
AS $function$
 SELECT COALESCE(jsonb_agg(jsonb_build_object('good_code',catalog.good_code,'name',good.name,'description',catalog.description,'effects',catalog.effects,'available_quantity',inventory.quantity) ORDER BY good.name,catalog.good_code),'[]'::jsonb)
 FROM private.ship_module_upgrade_catalog catalog
 JOIN public.goods good ON good.code=catalog.good_code
 JOIN public.ship_inventory inventory ON inventory.ship_id=p_ship_id AND inventory.good_code=catalog.good_code
 WHERE catalog.compatible_family=p_family AND catalog.compatible_generation=p_generation AND inventory.quantity>=1;
$function$;

CREATE OR REPLACE FUNCTION private.refresh_ship_module_outputs_for_ship(p_ship_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_cargo_capacity numeric(8,2); v_fuel_capacity integer; v_food_capacity integer; v_water_capacity integer;
BEGIN
 SELECT COALESCE(SUM(c.cargo_capacity_m3),0),GREATEST(1,private.ship_effective_fuel_capacity(p_ship_id)),
        GREATEST(1,COALESCE(SUM(c.food_capacity),0))::integer,GREATEST(1,COALESCE(SUM(c.water_capacity),0))::integer
 INTO v_cargo_capacity,v_fuel_capacity,v_food_capacity,v_water_capacity
 FROM public.ship_modules m JOIN public.ship_module_catalog c ON c.module_code=m.module_code
 WHERE m.ship_id=p_ship_id;
 UPDATE public.ships s SET cargo_capacity_m3=v_cargo_capacity,max_fuel=v_fuel_capacity::smallint,
   fuel=LEAST(s.fuel,v_fuel_capacity),max_food=v_food_capacity::smallint,food=LEAST(s.food,v_food_capacity),
   max_water=v_water_capacity::smallint,water=LEAST(s.water,v_water_capacity)
 WHERE s.id=p_ship_id;
END;
$function$;

CREATE OR REPLACE FUNCTION private.refresh_ship_module_outputs()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_ship_id uuid;
BEGIN
 IF TG_OP='DELETE' THEN v_ship_id:=OLD.ship_id; ELSE v_ship_id:=NEW.ship_id; END IF;
 PERFORM private.refresh_ship_module_outputs_for_ship(v_ship_id);
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.refresh_ship_module_upgrade_outputs()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
 IF TG_OP='DELETE' THEN
  PERFORM private.refresh_ship_module_outputs_for_ship(OLD.ship_id); RETURN OLD;
 END IF;
 PERFORM private.refresh_ship_module_outputs_for_ship(NEW.ship_id);
 IF TG_OP='UPDATE' AND OLD.ship_id IS DISTINCT FROM NEW.ship_id THEN PERFORM private.refresh_ship_module_outputs_for_ship(OLD.ship_id); END IF;
 RETURN NEW;
END;
$function$;
DROP TRIGGER IF EXISTS ship_module_upgrades_refresh_outputs ON private.ship_module_upgrades;
CREATE TRIGGER ship_module_upgrades_refresh_outputs AFTER INSERT OR UPDATE OR DELETE ON private.ship_module_upgrades
FOR EACH ROW EXECUTE FUNCTION private.refresh_ship_module_upgrade_outputs();

CREATE OR REPLACE FUNCTION private.install_ship_module_upgrade(p_module_id uuid,p_upgrade_code text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
 v_uid uuid:=auth.uid(); v_ship public.ships%ROWTYPE; v_module public.ship_modules%ROWTYPE;
 v_module_catalog public.ship_module_catalog%ROWTYPE; v_upgrade private.ship_module_upgrade_catalog%ROWTYPE;
 v_good public.goods%ROWTYPE; v_inventory_quantity numeric; v_installed_count integer;
BEGIN
 IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
 IF p_module_id IS NULL OR p_upgrade_code IS NULL OR btrim(p_upgrade_code)='' THEN RAISE EXCEPTION 'INVALID_MODULE_UPGRADE' USING ERRCODE='22023'; END IF;
 SELECT * INTO v_ship FROM public.ships WHERE player_id=v_uid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 IF NOT private.market_ship_is_docked(v_ship.id) THEN RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE='55000'; END IF;
 SELECT * INTO v_module FROM public.ship_modules WHERE id=p_module_id AND ship_id=v_ship.id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'INSTALLED_MODULE_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 SELECT * INTO v_module_catalog FROM public.ship_module_catalog WHERE module_code=v_module.module_code FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'MODULE_NOT_AVAILABLE' USING ERRCODE='P0002'; END IF;
 SELECT * INTO v_upgrade FROM private.ship_module_upgrade_catalog WHERE good_code=p_upgrade_code FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'MODULE_UPGRADE_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 SELECT * INTO v_good FROM public.goods WHERE code=p_upgrade_code AND functional_type='module_upgrade' AND physical_state='discrete' AND quantity_unit='unit' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'INVALID_MODULE_UPGRADE_PRODUCT' USING ERRCODE='23514'; END IF;
 IF v_module_catalog.family<>v_upgrade.compatible_family OR v_module_catalog.generation<>v_upgrade.compatible_generation THEN RAISE EXCEPTION 'MODULE_UPGRADE_INCOMPATIBLE' USING ERRCODE='23514'; END IF;
 IF v_module_catalog.max_upgrades<=0 THEN RAISE EXCEPTION 'MODULE_HAS_NO_UPGRADE_CAPACITY' USING ERRCODE='23514'; END IF;
 IF EXISTS(SELECT 1 FROM private.ship_module_upgrades WHERE module_instance_id=v_module.id AND upgrade_code=p_upgrade_code) THEN RAISE EXCEPTION 'MODULE_UPGRADE_ALREADY_INSTALLED' USING ERRCODE='23514'; END IF;
 SELECT COUNT(*)::integer INTO v_installed_count FROM private.ship_module_upgrades WHERE module_instance_id=v_module.id;
 IF v_installed_count>=v_module_catalog.max_upgrades THEN RAISE EXCEPTION 'MODULE_UPGRADE_CAPACITY_REACHED' USING ERRCODE='23514'; END IF;
 SELECT quantity INTO v_inventory_quantity FROM public.ship_inventory WHERE ship_id=v_ship.id AND good_code=p_upgrade_code FOR UPDATE;
 IF NOT FOUND OR COALESCE(v_inventory_quantity,0)<1 THEN RAISE EXCEPTION 'MODULE_UPGRADE_NOT_IN_INVENTORY' USING ERRCODE='23514'; END IF;
 IF v_inventory_quantity<=1 THEN DELETE FROM public.ship_inventory WHERE ship_id=v_ship.id AND good_code=p_upgrade_code;
 ELSE UPDATE public.ship_inventory SET quantity=quantity-1,updated_at=clock_timestamp() WHERE ship_id=v_ship.id AND good_code=p_upgrade_code; END IF;
 INSERT INTO private.ship_module_upgrades(ship_id,module_instance_id,upgrade_code,acquisition_price_credits)
 VALUES(v_ship.id,v_module.id,p_upgrade_code,v_good.reference_price_credits);
 UPDATE public.ship_modules SET upgrade_acquisition_price_credits=upgrade_acquisition_price_credits+v_good.reference_price_credits
 WHERE id=v_module.id AND ship_id=v_ship.id;
 RETURN jsonb_build_object('module_id',v_module.id,'module_code',v_module.module_code,'upgrade_code',p_upgrade_code,
  'upgrade_name',v_good.name,'installed_upgrades',v_installed_count+1,'upgrade_capacity',v_module_catalog.max_upgrades,'effects',v_upgrade.effects);
END;
$function$;

CREATE OR REPLACE FUNCTION public.install_ship_module_upgrade(p_module_id uuid,p_upgrade_code text)
RETURNS jsonb LANGUAGE sql SET search_path TO ''
AS $function$ SELECT private.install_ship_module_upgrade(p_module_id,p_upgrade_code); $function$;

REVOKE ALL ON FUNCTION private.module_instance_fuel_bonus(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.ship_effective_fuel_capacity(uuid,uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.get_module_upgrades_json(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.get_available_module_upgrades_json(uuid,text,smallint) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.refresh_ship_module_outputs_for_ship(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.refresh_ship_module_upgrade_outputs() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.install_ship_module_upgrade(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.install_ship_module_upgrade(uuid,text) TO authenticated;
REVOKE ALL ON FUNCTION public.install_ship_module_upgrade(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.install_ship_module_upgrade(uuid,text) TO authenticated;

DO $patch$
DECLARE v_definition text; v_replacement text; v_before text;
BEGIN
 v_definition:=pg_get_functiondef('private.get_planet_workshop()'::regprocedure);
 v_replacement:=replace(v_definition,'WHERE g.sales_channel = ''workshop''','WHERE g.sales_channel = ''workshop'' AND g.functional_type <> ''module_upgrade''');
 IF v_replacement=v_definition THEN RAISE EXCEPTION 'NPC_WORKSHOP_CATALOG_FILTER_PATCH_FAILED'; END IF;
 v_replacement:=replace(v_replacement,'''fuel_capacity'', c.fuel_capacity,','''fuel_capacity'', c.fuel_capacity, ''max_upgrades'', c.max_upgrades,');
 EXECUTE v_replacement;

 v_definition:=pg_get_functiondef('private.buy_workshop_good(text,integer)'::regprocedure);
 v_replacement:=replace(v_definition,'AND sales_channel = ''workshop'';','AND sales_channel = ''workshop'' AND functional_type <> ''module_upgrade'';');
 IF v_replacement=v_definition THEN RAISE EXCEPTION 'NPC_WORKSHOP_BUY_FILTER_PATCH_FAILED'; END IF;
 EXECUTE v_replacement;

 v_definition:=pg_get_functiondef('private.sell_workshop_good(text,integer)'::regprocedure);
 v_replacement:=replace(v_definition,'AND sales_channel = ''workshop'';','AND sales_channel = ''workshop'' AND functional_type <> ''module_upgrade'';');
 IF v_replacement=v_definition THEN RAISE EXCEPTION 'NPC_WORKSHOP_SELL_FILTER_PATCH_FAILED'; END IF;
 EXECUTE v_replacement;

 v_definition:=pg_get_functiondef('private.install_ship_module(uuid)'::regprocedure);
 v_replacement:=replace(v_definition,'IF s.fuel > c.fuel_capacity THEN','IF s.fuel > c.fuel_capacity + private.module_instance_fuel_bonus(packaged.id) THEN');
 IF v_replacement=v_definition THEN RAISE EXCEPTION 'MODULE_INSTALL_FUEL_CAPACITY_PATCH_FAILED'; END IF;
 EXECUTE v_replacement;

 v_definition:=pg_get_functiondef('private.remove_ship_module(uuid)'::regprocedure);
 v_replacement:=replace(v_definition,'GREATEST(1, COALESCE(SUM(catalog.fuel_capacity), 0))::integer,','GREATEST(1, private.ship_effective_fuel_capacity(s.id, installed.id))::integer,');
 IF v_replacement=v_definition THEN RAISE EXCEPTION 'MODULE_REMOVAL_FUEL_CAPACITY_PATCH_FAILED'; END IF;
 EXECUTE v_replacement;

 v_definition:=pg_get_functiondef('private.get_ship_module_removal_availability()'::regprocedure);
 v_replacement:=replace(v_definition,'GREATEST(1, COALESCE(SUM(c.fuel_capacity), 0))::integer,','GREATEST(1, private.ship_effective_fuel_capacity(v_ship.id, v_module.id))::integer,');
 IF v_replacement=v_definition THEN RAISE EXCEPTION 'MODULE_REMOVAL_AVAILABILITY_FUEL_PATCH_FAILED'; END IF;
 EXECUTE v_replacement;

 v_definition:=pg_get_functiondef('public.get_ship_loadout_base()'::regprocedure);
 v_replacement:=regexp_replace(v_definition,'''fuel_capacity'', c\.fuel_capacity,','''fuel_capacity'', c.fuel_capacity + private.module_instance_fuel_bonus(m.id),');
 IF v_replacement=v_definition THEN RAISE EXCEPTION 'LOADOUT_INSTALLED_FUEL_PATCH_FAILED'; END IF;
 v_replacement:=replace(v_replacement,'''fuel_capacity'', c.fuel_capacity,','''fuel_capacity'', c.fuel_capacity + private.module_instance_fuel_bonus(inventory.id),');
 IF position('''fuel_capacity'', c.fuel_capacity + private.module_instance_fuel_bonus(inventory.id),' in v_replacement)=0 THEN RAISE EXCEPTION 'LOADOUT_PACKAGED_FUEL_PATCH_FAILED'; END IF;

 v_before:=v_replacement;
 v_replacement:=replace(v_replacement,
  '''properties'', c.properties'||chr(10)||'      )'||chr(10)||'      ORDER BY c.family, m.installed_at, m.id',
  '''properties'', c.properties,'||chr(10)||'        ''upgrade_capacity'', c.max_upgrades,'||chr(10)||
  '        ''installed_upgrades'', private.get_module_upgrades_json(m.id),'||chr(10)||
  '        ''available_upgrades'', private.get_available_module_upgrades_json(v_ship.id, c.family, c.generation)'||chr(10)||
  '      )'||chr(10)||'      ORDER BY c.family, m.installed_at, m.id');
 IF v_replacement=v_before THEN RAISE EXCEPTION 'LOADOUT_INSTALLED_UPGRADE_DATA_PATCH_FAILED'; END IF;

 v_before:=v_replacement;
 v_replacement:=replace(v_replacement,
  '''properties'', c.properties'||chr(10)||'    ) ORDER BY c.family, inventory.packaged_at, inventory.id)',
  '''properties'', c.properties,'||chr(10)||'      ''upgrade_capacity'', c.max_upgrades,'||chr(10)||
  '      ''installed_upgrades'', private.get_module_upgrades_json(inventory.id),'||chr(10)||
  '      ''available_upgrades'', ''[]''::jsonb'||chr(10)||
  '    ) ORDER BY c.family, inventory.packaged_at, inventory.id)');
 IF v_replacement=v_before THEN RAISE EXCEPTION 'LOADOUT_PACKAGED_UPGRADE_DATA_PATCH_FAILED'; END IF;
 EXECUTE v_replacement;
END;
$patch$;

DO $validation$
DECLARE v_gen1_count integer; v_upgrade_count integer; v_effective_capacity integer;
BEGIN
 SELECT COUNT(*) INTO v_gen1_count FROM public.ship_module_catalog WHERE generation=1 AND max_upgrades=1;
 IF v_gen1_count=0 OR EXISTS(SELECT 1 FROM public.ship_module_catalog WHERE generation=1 AND max_upgrades<>1) THEN RAISE EXCEPTION 'GENERATION_ONE_UPGRADE_CAPACITY_INVALID'; END IF;
 SELECT COUNT(*) INTO v_upgrade_count FROM private.ship_module_upgrade_catalog
 WHERE good_code='engine_drip_retrofeeder' AND compatible_family='engine' AND compatible_generation=1 AND effects->>'fuel_capacity_bonus_l'='20';
 IF v_upgrade_count<>1 THEN RAISE EXCEPTION 'RETROFEEDER_UPGRADE_CATALOG_INVALID'; END IF;
 SELECT c.fuel_capacity+(u.effects->>'fuel_capacity_bonus_l')::integer INTO v_effective_capacity
 FROM public.ship_module_catalog c JOIN private.ship_module_upgrade_catalog u ON u.good_code='engine_drip_retrofeeder'
 WHERE c.module_code='engine_basic';
 IF v_effective_capacity<>120 THEN RAISE EXCEPTION 'RETROFEEDER_EFFECTIVE_CAPACITY_INVALID:%',v_effective_capacity; END IF;
END;
$validation$;
