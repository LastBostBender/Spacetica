
ALTER TABLE private.ship_refueling_sessions RENAME COLUMN fuel_units_added TO fuel_added_l;

DO $patch_capacity$
DECLARE vdef text; vnew text;
BEGIN
  vdef := pg_get_functiondef('private.ship_good_purchase_capacity(uuid,text)'::regprocedure);
  vnew := replace(vdef,
    $cap_old$     AND v_good.fuel_units_per_unit IS NOT NULL
     AND v_good.fuel_units_per_unit > 0
$cap_old$, '');
  vnew := replace(vnew,'GREATEST(0, v_ship.max_fuel - v_ship.fuel) / v_good.fuel_units_per_unit',
                       'GREATEST(0, v_ship.max_fuel - v_ship.fuel)');
  IF vnew = vdef OR position('fuel_units_per_unit' IN vnew) > 0 THEN RAISE EXCEPTION 'FUEL_CAPACITY_LITRE_PATCH_FAILED'; END IF;
  EXECUTE vnew;
END;
$patch_capacity$;

DO $patch_purchase_route$
DECLARE vdef text; vnew text;
BEGIN
  vdef := pg_get_functiondef('private.route_purchased_liquid(uuid,text,numeric)'::regprocedure);
  vnew := replace(vdef, 'v_added_uf', 'v_added_l');
  vnew := replace(vnew,'IF v_good.fuel_type IS NULL OR v_good.fuel_units_per_unit IS NULL OR v_good.fuel_units_per_unit <= 0 THEN',
                        'IF v_good.fuel_type IS NULL THEN');
  vnew := replace(vnew,'GREATEST(0, v_ship.max_fuel - v_ship.fuel) / v_good.fuel_units_per_unit',
                        'GREATEST(0, v_ship.max_fuel - v_ship.fuel)');
  vnew := replace(vnew,'v_added_l := v_engine_litres * v_good.fuel_units_per_unit;',
                        'v_added_l := v_engine_litres;');
  vnew := replace(vnew,
    $route_old$            fuel_type = v_good.fuel_type,
            fuel_quantity_unit = v_good.quantity_unit,
            fuel_units_per_unit = v_good.fuel_units_per_unit$route_old$,
    $route_new$            fuel_type = v_good.fuel_type$route_new$);
  vnew := replace(vnew, 'engine_added_uf', 'engine_added_l');
  IF position('fuel_units_per_unit' IN vnew)>0 OR position('fuel_quantity_unit' IN vnew)>0
     OR position('v_added_uf' IN vnew)>0 OR position('engine_added_uf' IN vnew)>0 THEN
    RAISE EXCEPTION 'LIQUID_PURCHASE_ROUTE_LITRE_PATCH_FAILED';
  END IF;
  EXECUTE vnew;
END;
$patch_purchase_route$;

DO $patch_manual_transfer$
DECLARE vdef text; vnew text;
BEGIN
  vdef := pg_get_functiondef('private.transfer_liquid_tank_to_engine(uuid,numeric)'::regprocedure);
  vnew := replace(vdef,'IF NOT FOUND OR v_good.fuel_type IS NULL OR v_good.fuel_units_per_unit IS NULL THEN',
                       'IF NOT FOUND OR v_good.fuel_type IS NULL THEN');
  vnew := replace(vnew,'v_fuel_added := p_quantity * v_good.fuel_units_per_unit;',
                       'v_fuel_added := p_quantity;');
  vnew := replace(vnew,
    $transfer_old$      fuel_type = v_good.fuel_type,
      fuel_quantity_unit = v_good.quantity_unit,
      fuel_units_per_unit = v_good.fuel_units_per_unit$transfer_old$,
    $transfer_new$      fuel_type = v_good.fuel_type$transfer_new$);
  vnew := replace(vnew,'fuel_added_uf','fuel_added_l');
  IF position('fuel_units_per_unit' IN vnew)>0 OR position('fuel_quantity_unit' IN vnew)>0 THEN
    RAISE EXCEPTION 'MANUAL_FUEL_TRANSFER_LITRE_PATCH_FAILED';
  END IF;
  EXECUTE vnew;
END;
$patch_manual_transfer$;

DO $patch_automatic_refueling$
DECLARE vdef text; vnew text;
BEGIN
  vdef := pg_get_functiondef('private.begin_ship_refueling(text,uuid,timestamptz)'::regprocedure);
  vnew := replace(vdef,'v_required_uf','v_required_l');
  vnew := replace(vnew,'v_added_uf','v_added_l');
  vnew := replace(vnew,'fuel_units_added','fuel_added_l');
  vnew := replace(vnew,'ORDER BY g.fuel_units_per_unit DESC, m.installed_at, m.id',
                       'ORDER BY m.installed_at, m.id');
  vnew := replace(vnew,
    $auto_guard_old$IF NOT FOUND
     OR v_good.fuel_units_per_unit IS NULL
     OR v_good.fuel_units_per_unit<=0 THEN
    RETURN false;
  END IF;$auto_guard_old$,
    $auto_guard_new$IF NOT FOUND THEN
    RETURN false;
  END IF;$auto_guard_new$);
  vnew := replace(vnew,
    $auto_calc_old$v_native_to_add:=LEAST(
    v_available_native,
    ceil((v_required_l/v_good.fuel_units_per_unit)*1000000)/1000000
  );
  v_added_l:=LEAST(v_required_l,v_native_to_add*v_good.fuel_units_per_unit);$auto_calc_old$,
    $auto_calc_new$v_native_to_add:=LEAST(
    v_available_native,
    ceil(v_required_l*1000000)/1000000
  );
  v_added_l:=LEAST(v_required_l,v_native_to_add);$auto_calc_new$);
  IF position('fuel_units_per_unit' IN vnew)>0 OR position('fuel_units_added' IN vnew)>0
     OR position('v_required_uf' IN vnew)>0 OR position('v_added_uf' IN vnew)>0 THEN
    RAISE EXCEPTION 'AUTOMATIC_REFUELING_LITRE_PATCH_FAILED';
  END IF;
  EXECUTE vnew;

  vdef := pg_get_functiondef('private.complete_ship_refueling(text,uuid,timestamptz)'::regprocedure);
  vnew := replace(vdef,'fuel_units_added','fuel_added_l');
  IF vnew=vdef THEN RAISE EXCEPTION 'COMPLETE_REFUELING_LITRE_PATCH_FAILED'; END IF;
  EXECUTE vnew;
END;
$patch_automatic_refueling$;

DO $patch_retired_fuel_rpc$
DECLARE vdef text; vnew text;
BEGIN
  vdef := pg_get_functiondef('private.unpack_ship_fuel(text,numeric)'::regprocedure);
  vnew := replace(vdef,'IF NOT FOUND OR v_good.fuel_type IS NULL OR v_good.fuel_units_per_unit IS NULL THEN',
                       'IF NOT FOUND OR v_good.fuel_type IS NULL THEN');
  vnew := replace(vnew,'v_fuel_added := p_quantity * v_good.fuel_units_per_unit;',
                       'v_fuel_added := p_quantity;');
  vnew := replace(vnew,
    $retired_old$      fuel_type = v_good.fuel_type,
      fuel_quantity_unit = v_good.quantity_unit,
      fuel_units_per_unit = v_good.fuel_units_per_unit$retired_old$,
    $retired_new$      fuel_type = v_good.fuel_type$retired_new$);
  vnew := replace(vnew,'fuel_added_uf','fuel_added_l');
  IF position('fuel_units_per_unit' IN vnew)>0 OR position('fuel_quantity_unit' IN vnew)>0 THEN
    RAISE EXCEPTION 'RETIRED_FUEL_RPC_LITRE_PATCH_FAILED';
  END IF;
  EXECUTE vnew;
END;
$patch_retired_fuel_rpc$;

DO $patch_payloads$
DECLARE vdef text; vnew text;
BEGIN
  vdef := pg_get_functiondef('private.get_ship_liquid_tanks(uuid)'::regprocedure);
  vnew := replace(vdef,
    $tank_payload_old$        'fuel_units_per_unit',g.fuel_units_per_unit,
$tank_payload_old$, '');
  IF position('fuel_units_per_unit' IN vnew)>0 THEN RAISE EXCEPTION 'LIQUID_TANK_PAYLOAD_LITRE_PATCH_FAILED'; END IF;
  EXECUTE vnew;

  vdef := pg_get_functiondef('public.get_ship_loadout()'::regprocedure);
  vnew := replace(vdef,
    $loadout_cap_old$        'fuel_capacity_unit', 'UF',
$loadout_cap_old$, $loadout_cap_new$        'fuel_capacity_unit', 'L',
$loadout_cap_new$);
  vnew := replace(vnew,
    $loadout_cap2_old$      'fuel_capacity_unit', 'UF',
$loadout_cap2_old$, $loadout_cap2_new$      'fuel_capacity_unit', 'L',
$loadout_cap2_new$);
  vnew := replace(vnew,
    $loadout_good_old$        'fuel_units_per_unit', g.fuel_units_per_unit,
$loadout_good_old$, '');
  vnew := replace(vnew,
    $loadout_ship_old$      'fuel_type', v_ship.fuel_type,
      'quantity_unit', v_ship.fuel_quantity_unit,
      'fuel_units_per_unit', v_ship.fuel_units_per_unit$loadout_ship_old$,
    $loadout_ship_new$      'fuel_type', v_ship.fuel_type$loadout_ship_new$);
  IF position('fuel_units_per_unit' IN vnew)>0 OR position('fuel_quantity_unit' IN vnew)>0 OR position('''UF''' IN vnew)>0 THEN
    RAISE EXCEPTION 'SHIP_LOADOUT_PAYLOAD_LITRE_PATCH_FAILED';
  END IF;
  EXECUTE vnew;

  vdef := pg_get_functiondef('private.get_planet_workshop()'::regprocedure);
  vnew := replace(vdef,
    $workshop_good_old$        'fuel_units_per_unit', g.fuel_units_per_unit,
$workshop_good_old$, '');
  vnew := replace(vnew,
    $workshop_cap_old$        'fuel_capacity_unit', 'UF',
$workshop_cap_old$, $workshop_cap_new$        'fuel_capacity_unit', 'L',
$workshop_cap_new$);
  IF position('fuel_units_per_unit' IN vnew)>0 OR position('''UF''' IN vnew)>0 THEN
    RAISE EXCEPTION 'WORKSHOP_PAYLOAD_LITRE_PATCH_FAILED';
  END IF;
  EXECUTE vnew;
END;
$patch_payloads$;

ALTER TABLE public.goods DROP CONSTRAINT IF EXISTS goods_fuel_metadata_valid;
ALTER TABLE public.goods DROP COLUMN fuel_units_per_unit;
ALTER TABLE public.ships DROP CONSTRAINT IF EXISTS ships_fuel_profile_valid;
ALTER TABLE public.ships DROP COLUMN fuel_quantity_unit, DROP COLUMN fuel_units_per_unit;

COMMENT ON COLUMN public.ships.fuel IS 'Current engine fuel reserve, measured in litres (L).';
COMMENT ON COLUMN public.ships.max_fuel IS 'Maximum engine fuel capacity, measured in litres (L), provided by installed engine modules.';
COMMENT ON COLUMN public.ship_module_catalog.fuel_capacity IS 'Maximum engine fuel capacity in litres (L).';
COMMENT ON COLUMN public.planetary_travel_config.fuel_per_distance IS 'Litres (L) consumed per normalized route distance unit for the current fuel model.';
COMMENT ON COLUMN public.ship_planetary_travels.fuel_cost IS 'Projected route fuel cost in litres (L).';
COMMENT ON COLUMN public.ship_planetary_travels.fuel_consumed IS 'Fuel consumed during this route in litres (L).';
COMMENT ON COLUMN public.ship_interplanetary_travels.fuel_cost IS 'Projected route fuel cost in litres (L).';
COMMENT ON COLUMN public.ship_interplanetary_travels.fuel_consumed IS 'Fuel consumed during this route in litres (L).';
COMMENT ON COLUMN private.ship_refueling_sessions.fuel_added_l IS
  'Litres (L) transferred from reserve tanks into the engine fuel reserve when the stop completes.';

NOTIFY pgrst, 'reload schema';
