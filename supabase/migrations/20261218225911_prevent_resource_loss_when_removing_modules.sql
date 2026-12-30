CREATE OR REPLACE FUNCTION private.remove_ship_module(p_module_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE uid uuid:=auth.uid(); s public.ships%ROWTYPE; installed public.ship_modules%ROWTYPE; c public.ship_module_catalog%ROWTYPE;
 used_after numeric(12,2); next_cargo numeric(12,2);
 next_fuel integer; next_food integer; next_water integer; occupied_after numeric(12,2);
BEGIN
 IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
 SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 IF NOT private.market_ship_is_docked(s.id) THEN RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE='55000'; END IF;
 SELECT * INTO installed FROM public.ship_modules WHERE id=p_module_id AND ship_id=s.id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'INSTALLED_MODULE_NOT_FOUND' USING ERRCODE='P0002'; END IF;
 SELECT * INTO c FROM public.ship_module_catalog WHERE module_code=installed.module_code FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'MODULE_NOT_AVAILABLE' USING ERRCODE='P0002'; END IF;
 used_after:=private.ship_used_cargo_volume(s.id)+c.packaged_volume_m3;
 SELECT COALESCE(SUM(cat.cargo_capacity_m3),0) INTO next_cargo FROM public.ship_modules m JOIN public.ship_module_catalog cat ON cat.module_code=m.module_code WHERE m.ship_id=s.id AND m.id<>installed.id;
 IF used_after>next_cargo THEN RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE='23514'; END IF;
 SELECT GREATEST(1,COALESCE(SUM(cat.fuel_capacity),0))::integer,
        GREATEST(1,COALESCE(SUM(cat.food_capacity),0))::integer,
        GREATEST(1,COALESCE(SUM(cat.water_capacity),0))::integer
 INTO next_fuel,next_food,next_water
 FROM public.ship_modules m
 JOIN public.ship_module_catalog cat ON cat.module_code=m.module_code
 WHERE m.ship_id=s.id AND m.id<>installed.id;
 IF s.fuel>next_fuel OR s.food>next_food OR s.water>next_water THEN
   RAISE EXCEPTION 'MODULE_RESOURCE_CAPACITY_IN_USE' USING ERRCODE='23514';
 END IF;
 SELECT COALESCE(SUM(cat.physical_volume_m3),0) INTO occupied_after
 FROM public.ship_modules m
 JOIN public.ship_module_catalog cat ON cat.module_code=m.module_code
 WHERE m.ship_id=s.id AND m.id<>installed.id;
 INSERT INTO public.ship_module_inventory(id,ship_id,module_code) VALUES(installed.id,s.id,installed.module_code);
 DELETE FROM public.ship_modules WHERE id=installed.id AND ship_id=s.id;
 RETURN jsonb_build_object('module_id',installed.id,'module_code',c.module_code,'module_name',c.name,'packaged_volume_m3',c.packaged_volume_m3,'used_cargo_m3',used_after,'cargo_capacity_m3',next_cargo,'free_cargo_m3',next_cargo-used_after,'occupied_module_volume_m3',occupied_after,'hull_volume_m3',s.hull_volume_m3,'free_module_volume_m3',s.hull_volume_m3-occupied_after);
END;
$function$
;
