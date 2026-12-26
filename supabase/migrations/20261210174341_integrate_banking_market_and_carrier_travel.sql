-- Protect direct bank table access and integrate market/career travel with treasury/debt.


CREATE POLICY "Bank treasuries are not directly readable" ON public.bank_treasuries FOR SELECT TO authenticated USING(false);
CREATE POLICY "Bank deposits are not directly readable" ON public.bank_deposits FOR SELECT TO authenticated USING(false);
CREATE POLICY "Bank loans are not directly readable" ON public.bank_loans FOR SELECT TO authenticated USING(false);
CREATE POLICY "Bank transactions are not directly readable" ON public.bank_transactions FOR SELECT TO authenticated USING(false);

CREATE OR REPLACE FUNCTION private.buy_market_good(p_good_code text, p_quantity integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  ship_id_value uuid;
  initial_ship public.ships%ROWTYPE;
  s public.ships%ROWTYPE;
  p public.planets%ROWTYPE;
  g public.goods%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  used_cargo numeric(12,2);
  added_cargo numeric(12,2);
  modifier numeric(4,2);
  unit_price bigint;
  total bigint;
  base_total bigint;
  spread bigint;
  new_used_cargo numeric(12,2);
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
  IF p_quantity IS NULL OR p_quantity<=0 OR p_quantity>10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE='22023';
  END IF;

  SELECT id INTO ship_id_value FROM public.ships WHERE player_id=uid;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO initial_ship FROM public.ships WHERE id=ship_id_value;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO t FROM public.bank_treasuries
  WHERE system_x=initial_ship.x AND system_y=initial_ship.y AND system_z=initial_ship.z
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO s FROM public.ships WHERE id=ship_id_value FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  IF s.x<>initial_ship.x OR s.y<>initial_ship.y OR s.z<>initial_ship.z THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE='40001';
  END IF;
  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE='55000';
  END IF;

  SELECT * INTO g FROM public.goods WHERE code=p_good_code AND branch<>'warfare';
  IF NOT FOUND THEN RAISE EXCEPTION 'INVALID_GOOD' USING ERRCODE='22023'; END IF;
  SELECT * INTO p FROM public.planets
  WHERE system_x=s.x AND system_y=s.y AND system_z=s.z AND planet_number=s.planet_number;
  IF NOT FOUND THEN RAISE EXCEPTION 'CURRENT_PLANET_NOT_FOUND' USING ERRCODE='P0002'; END IF;

  modifier:=CASE
    WHEN p.vocation=g.branch THEN 0.70
    WHEN p.secondary_vocations[1]=g.branch THEN 0.85
    WHEN p.secondary_vocations[2]=g.branch THEN 0.90
    ELSE 1.00 END;
  unit_price:=round(g.reference_price_credits*modifier*1.10)::bigint;
  total:=unit_price*p_quantity;
  base_total:=round(g.reference_price_credits*modifier)::bigint*p_quantity;
  spread:=greatest(0,total-base_total);
  added_cargo:=g.cargo_volume_m3*p_quantity;

  IF s.credits<total THEN RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE='23514'; END IF;
  SELECT COALESCE(sum(i.quantity*goods.cargo_volume_m3),0) INTO used_cargo
  FROM public.ship_inventory i JOIN public.goods goods ON goods.code=i.good_code
  WHERE i.ship_id=s.id;
  IF used_cargo+added_cargo>s.cargo_capacity_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE='23514';
  END IF;

  UPDATE public.ships SET credits=credits-total WHERE id=s.id;
  UPDATE public.bank_treasuries SET treasury_credits=treasury_credits+spread,updated_at=clock_timestamp()
  WHERE system_x=s.x AND system_y=s.y AND system_z=s.z;
  INSERT INTO public.ship_inventory(ship_id,good_code,quantity,updated_at)
  VALUES(s.id,g.code,p_quantity,clock_timestamp())
  ON CONFLICT(ship_id,good_code) DO UPDATE
    SET quantity=public.ship_inventory.quantity+EXCLUDED.quantity,updated_at=EXCLUDED.updated_at;
  INSERT INTO public.market_transactions(
    ship_id,system_x,system_y,system_z,planet_number,good_code,side,quantity,
    unit_price_credits,total_credits,cargo_volume_m3
  ) VALUES(s.id,s.x,s.y,s.z,s.planet_number,g.code,'buy',p_quantity,unit_price,total,added_cargo);
  IF spread>0 THEN
    INSERT INTO public.bank_transactions(
      system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
      treasury_delta_credits,ship_delta_credits
    ) VALUES(s.x,s.y,s.z,uid,s.id,'market_spread_income',spread,spread,0);
  END IF;
  new_used_cargo:=used_cargo+added_cargo;
  RETURN jsonb_build_object('side','buy','good_code',g.code,'good_name',g.name,
    'quantity',p_quantity,'unit_price_credits',unit_price,'total_credits',total,
    'credits',s.credits-total,'used_cargo_m3',new_used_cargo,
    'cargo_capacity_m3',s.cargo_capacity_m3,'free_cargo_m3',s.cargo_capacity_m3-new_used_cargo);
END;
$function$


CREATE OR REPLACE FUNCTION private.sell_market_good(p_good_code text, p_quantity integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  ship_id_value uuid;
  initial_ship public.ships%ROWTYPE;
  s public.ships%ROWTYPE;
  p public.planets%ROWTYPE;
  g public.goods%ROWTYPE;
  t public.bank_treasuries%ROWTYPE;
  inventory_quantity integer;
  used_cargo numeric(12,2);
  removed_cargo numeric(12,2);
  modifier numeric(4,2);
  unit_price bigint;
  total bigint;
  new_used_cargo numeric(12,2);
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
  IF p_quantity IS NULL OR p_quantity<=0 OR p_quantity>10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE='22023';
  END IF;

  SELECT id INTO ship_id_value FROM public.ships WHERE player_id=uid;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO initial_ship FROM public.ships WHERE id=ship_id_value;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO t FROM public.bank_treasuries
  WHERE system_x=initial_ship.x AND system_y=initial_ship.y AND system_z=initial_ship.z
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT * INTO s FROM public.ships WHERE id=ship_id_value FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  IF s.x<>initial_ship.x OR s.y<>initial_ship.y OR s.z<>initial_ship.z THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE='40001';
  END IF;
  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE='55000';
  END IF;

  SELECT * INTO g FROM public.goods WHERE code=p_good_code AND branch<>'warfare';
  IF NOT FOUND THEN RAISE EXCEPTION 'INVALID_GOOD' USING ERRCODE='22023'; END IF;
  SELECT * INTO p FROM public.planets
  WHERE system_x=s.x AND system_y=s.y AND system_z=s.z AND planet_number=s.planet_number;
  IF NOT FOUND THEN RAISE EXCEPTION 'CURRENT_PLANET_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  SELECT quantity INTO inventory_quantity FROM public.ship_inventory
  WHERE ship_id=s.id AND good_code=g.code FOR UPDATE;
  IF NOT FOUND OR inventory_quantity<p_quantity THEN
    RAISE EXCEPTION 'INSUFFICIENT_GOOD_INVENTORY' USING ERRCODE='23514';
  END IF;

  modifier:=CASE
    WHEN p.vocation=g.branch THEN 0.70
    WHEN p.secondary_vocations[1]=g.branch THEN 0.85
    WHEN p.secondary_vocations[2]=g.branch THEN 0.90
    ELSE 1.00 END;
  unit_price:=round(g.reference_price_credits*modifier*0.90)::bigint;
  total:=unit_price*p_quantity;
  removed_cargo:=g.cargo_volume_m3*p_quantity;
  SELECT COALESCE(sum(i.quantity*goods.cargo_volume_m3),0) INTO used_cargo
  FROM public.ship_inventory i JOIN public.goods goods ON goods.code=i.good_code
  WHERE i.ship_id=s.id;

  IF t.treasury_credits<total THEN
    RAISE EXCEPTION 'INSUFFICIENT_MARKET_TREASURY' USING ERRCODE='23514';
  END IF;
  IF inventory_quantity=p_quantity THEN
    DELETE FROM public.ship_inventory WHERE ship_id=s.id AND good_code=g.code;
  ELSE
    UPDATE public.ship_inventory SET quantity=quantity-p_quantity,updated_at=clock_timestamp()
    WHERE ship_id=s.id AND good_code=g.code;
  END IF;
  UPDATE public.ships SET credits=credits+total WHERE id=s.id;
  UPDATE public.bank_treasuries SET treasury_credits=treasury_credits-total,updated_at=clock_timestamp()
  WHERE system_x=s.x AND system_y=s.y AND system_z=s.z;
  INSERT INTO public.market_transactions(
    ship_id,system_x,system_y,system_z,planet_number,good_code,side,quantity,
    unit_price_credits,total_credits,cargo_volume_m3
  ) VALUES(s.id,s.x,s.y,s.z,s.planet_number,g.code,'sell',p_quantity,unit_price,total,removed_cargo);
  INSERT INTO public.bank_transactions(
    system_x,system_y,system_z,player_id,ship_id,event_type,amount_credits,
    treasury_delta_credits,ship_delta_credits
  ) VALUES(s.x,s.y,s.z,uid,s.id,'market_purchase_from_player',total,-total,total);
  new_used_cargo:=used_cargo-removed_cargo;
  RETURN jsonb_build_object('side','sell','good_code',g.code,'good_name',g.name,
    'quantity',p_quantity,'unit_price_credits',unit_price,'total_credits',total,
    'credits',s.credits+total,'used_cargo_m3',new_used_cargo,
    'cargo_capacity_m3',s.cargo_capacity_m3,'free_cargo_m3',s.cargo_capacity_m3-new_used_cargo);
END;
$function$


CREATE OR REPLACE FUNCTION public.reserve_interstellar_carrier(p_carrier_id uuid)
 RETURNS interstellar_carrier_reservations
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  s public.ships%ROWTYPE;
  c public.interstellar_carriers%ROWTYPE;
  r public.interstellar_carrier_reservations%ROWTYPE;
  dx smallint; dy smallint; dz smallint; ax smallint; ay smallint; az smallint;
  fare bigint; reserved_seats integer; cutoff timestamptz; n timestamptz;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
  SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  UPDATE public.interstellar_carrier_reservations
  SET status='expired',expired_at=reservation_expires_at
  WHERE player_id=uid AND status='reserved' AND reservation_expires_at<=clock_timestamp();
  IF EXISTS(SELECT 1 FROM public.interstellar_carrier_reservations
    WHERE player_id=uid AND status IN ('reserved','boarded','in_transit')) THEN
    RAISE EXCEPTION 'ACTIVE_INTERSTELLAR_RESERVATION_EXISTS' USING ERRCODE='55000';
  END IF;
  IF EXISTS(SELECT 1 FROM public.interstellar_carrier_walkup_queue
    WHERE ship_id=s.id AND status='waiting') THEN
    RAISE EXCEPTION 'SHIP_IN_INTERSTELLAR_WALKUP_QUEUE' USING ERRCODE='55000';
  END IF;
  IF private.has_active_bank_debt(uid,s.x,s.y,s.z) THEN
    RAISE EXCEPTION 'BANK_ACTIVE_DEBT_BLOCKS_INTERSTELLAR_TRAVEL' USING ERRCODE='55000';
  END IF;
  IF s.space_x IS NOT NULL OR s.space_y IS NOT NULL OR s.local_zone_trip_id IS NOT NULL
    OR EXISTS(SELECT 1 FROM public.ship_planetary_travels WHERE ship_id=s.id AND completed_at IS NULL)
    OR EXISTS(SELECT 1 FROM public.ship_interplanetary_travels WHERE ship_id=s.id AND completed_at IS NULL) THEN
    RAISE EXCEPTION 'SHIP_MUST_BE_DOCKED_AT_A_PLANET' USING ERRCODE='55000';
  END IF;
  SELECT * INTO c FROM public.interstellar_carriers WHERE id=p_carrier_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  n:=clock_timestamp();
  IF c.phase<>'loading' THEN RAISE EXCEPTION 'RESERVATIONS_ONLY_DURING_LOADING' USING ERRCODE='55000'; END IF;
  cutoff:=c.phase_started_at+interval '105 minutes';
  IF n>=cutoff THEN RAISE EXCEPTION 'RESERVATION_WINDOW_CLOSED' USING ERRCODE='55000'; END IF;
  IF c.current_port_side='a' THEN
    dx:=c.a_x;dy:=c.a_y;dz:=c.a_z;ax:=c.b_x;ay:=c.b_y;az:=c.b_z;fare:=c.fare_from_a_credits;
  ELSE
    dx:=c.b_x;dy:=c.b_y;dz:=c.b_z;ax:=c.a_x;ay:=c.a_y;az:=c.a_z;fare:=c.fare_from_b_credits;
  END IF;
  IF s.x<>dx OR s.y<>dy OR s.z<>dz THEN
    RAISE EXCEPTION 'SHIP_NOT_IN_CARRIER_DEPARTURE_SYSTEM' USING ERRCODE='55000';
  END IF;
  IF fare IS NULL THEN RAISE EXCEPTION 'INTERSTELLAR_CARRIER_FARE_NOT_CONFIGURED' USING ERRCODE='55000'; END IF;
  SELECT count(*)::integer INTO reserved_seats FROM public.interstellar_carrier_reservations
  WHERE carrier_id=c.id AND cycle_started_at=c.phase_started_at AND departure_port_side=c.current_port_side
    AND status='reserved' AND reservation_expires_at>n;
  IF c.passenger_count+reserved_seats>=c.seat_capacity THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NO_RESERVED_SEATS_AVAILABLE' USING ERRCODE='55000';
  END IF;
  IF s.credits<fare THEN RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE='22003'; END IF;
  UPDATE public.ships SET credits=credits-fare WHERE id=s.id;
  INSERT INTO public.interstellar_carrier_reservations(
    carrier_id,player_id,ship_id,departure_port_side,departure_x,departure_y,departure_z,
    arrival_x,arrival_y,arrival_z,cycle_started_at,reserved_at,reservation_expires_at,ticket_fare_credits,status
  ) VALUES(c.id,uid,s.id,c.current_port_side,dx,dy,dz,ax,ay,az,c.phase_started_at,n,cutoff,fare,'reserved')
  RETURNING * INTO r;
  RETURN r;
END;
$function$


CREATE OR REPLACE FUNCTION public.join_interstellar_carrier_walkup_queue(p_carrier_id uuid)
 RETURNS interstellar_carrier_walkup_queue
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid:=auth.uid();
  c public.interstellar_carriers%ROWTYPE;
  s public.ships%ROWTYPE;
  q public.interstellar_carrier_walkup_queue%ROWTYPE;
  jump_port smallint;
  n timestamptz;
  cycle_start timestamptz;
  dx smallint; dy smallint; dz smallint;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000'; END IF;
  SELECT * INTO c FROM public.interstellar_carriers WHERE id=p_carrier_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'INTERSTELLAR_CARRIER_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  n:=clock_timestamp();
  IF c.phase<>'last_call' OR n>=c.phase_started_at+interval '15 minutes' THEN
    RAISE EXCEPTION 'CARRIER_NOT_ACCEPTING_WALKUP_BOARDING' USING ERRCODE='55000';
  END IF;
  cycle_start:=c.phase_started_at-interval '105 minutes';
  IF c.current_port_side='a' THEN dx:=c.a_x;dy:=c.a_y;dz:=c.a_z;
  ELSE dx:=c.b_x;dy:=c.b_y;dz:=c.b_z; END IF;
  SELECT * INTO s FROM public.ships WHERE player_id=uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PLAYER_SHIP_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  IF private.has_active_bank_debt(uid,s.x,s.y,s.z) THEN
    RAISE EXCEPTION 'BANK_ACTIVE_DEBT_BLOCKS_INTERSTELLAR_TRAVEL' USING ERRCODE='55000';
  END IF;
  UPDATE public.interstellar_carrier_reservations SET status='expired',expired_at=reservation_expires_at
  WHERE player_id=uid AND ship_id=s.id AND status='reserved' AND reservation_expires_at<=n;
  IF EXISTS(SELECT 1 FROM public.interstellar_carrier_reservations
    WHERE ship_id=s.id AND status IN ('reserved','boarded','in_transit')) THEN
    RAISE EXCEPTION 'ACTIVE_INTERSTELLAR_RESERVATION_EXISTS' USING ERRCODE='55000';
  END IF;
  IF s.x<>dx OR s.y<>dy OR s.z<>dz OR s.space_x IS NOT NULL OR s.space_y IS NOT NULL
    OR s.local_zone_trip_id IS NOT NULL THEN
    RAISE EXCEPTION 'SHIP_NOT_AT_CARRIER_JUMP_PORT' USING ERRCODE='55000';
  END IF;
  SELECT jump_port_planet INTO jump_port FROM public.systems WHERE x=dx AND y=dy AND z=dz;
  IF NOT FOUND OR s.planet_number<>jump_port THEN
    RAISE EXCEPTION 'SHIP_NOT_AT_CARRIER_JUMP_PORT' USING ERRCODE='55000';
  END IF;
  IF EXISTS(SELECT 1 FROM public.ship_planetary_travels WHERE ship_id=s.id AND completed_at IS NULL)
    OR EXISTS(SELECT 1 FROM public.ship_interplanetary_travels WHERE ship_id=s.id AND completed_at IS NULL) THEN
    RAISE EXCEPTION 'SHIP_MUST_BE_DOCKED_AT_A_PLANET' USING ERRCODE='55000';
  END IF;
  SELECT * INTO q FROM public.interstellar_carrier_walkup_queue
  WHERE player_id=uid AND status='waiting' ORDER BY queue_number LIMIT 1 FOR UPDATE;
  IF FOUND THEN
    IF q.carrier_id=c.id AND q.cycle_started_at=cycle_start AND q.departure_port_side=c.current_port_side THEN RETURN q; END IF;
    RAISE EXCEPTION 'ACTIVE_INTERSTELLAR_WALKUP_QUEUE_EXISTS' USING ERRCODE='55000';
  END IF;
  INSERT INTO public.interstellar_carrier_walkup_queue(
    carrier_id,player_id,ship_id,departure_port_side,cycle_started_at
  ) VALUES(c.id,uid,s.id,c.current_port_side,cycle_start) RETURNING * INTO q;
  RETURN q;
END;
$function$


CREATE OR REPLACE FUNCTION private.try_board_interstellar_carrier_ship(p_ship_id uuid, p_as_of timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  tick timestamptz:=COALESCE(p_as_of,clock_timestamp());
  s public.ships%ROWTYPE;
  r public.interstellar_carrier_reservations%ROWTYPE;
  c public.interstellar_carriers%ROWTYPE;
  jump_port smallint;
  reserved_seats integer;
BEGIN
  SELECT * INTO s FROM public.ships WHERE id=p_ship_id FOR UPDATE;
  IF NOT FOUND OR s.space_x IS NOT NULL OR s.space_y IS NOT NULL OR s.local_zone_trip_id IS NOT NULL THEN
    RETURN NULL;
  END IF;
  SELECT * INTO r FROM public.interstellar_carrier_reservations
  WHERE ship_id=s.id AND status='reserved' AND reservation_expires_at>tick
  ORDER BY reserved_at,id LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT * INTO c FROM public.interstellar_carriers WHERE id=r.carrier_id FOR UPDATE;
  IF NOT FOUND OR c.phase<>'loading' OR c.phase_started_at<>r.cycle_started_at
    OR c.current_port_side<>r.departure_port_side OR tick>=r.reservation_expires_at THEN RETURN NULL; END IF;
  IF s.x<>r.departure_x OR s.y<>r.departure_y OR s.z<>r.departure_z THEN RETURN NULL; END IF;
  IF private.has_active_bank_debt(s.player_id,r.departure_x,r.departure_y,r.departure_z) THEN RETURN NULL; END IF;
  SELECT jump_port_planet INTO jump_port FROM public.systems WHERE x=s.x AND y=s.y AND z=s.z;
  IF NOT FOUND OR s.planet_number<>jump_port THEN RETURN NULL; END IF;
  SELECT count(*)::integer INTO reserved_seats FROM public.interstellar_carrier_reservations
  WHERE carrier_id=c.id AND cycle_started_at=r.cycle_started_at
    AND departure_port_side=r.departure_port_side AND status='reserved' AND reservation_expires_at>tick;
  IF c.passenger_count+reserved_seats>c.seat_capacity OR c.passenger_count>=c.seat_capacity THEN
    RAISE EXCEPTION 'INTERSTELLAR_CARRIER_CAPACITY_INVARIANT_VIOLATION' USING ERRCODE='23514';
  END IF;
  UPDATE public.interstellar_carriers SET passenger_count=passenger_count+1
  WHERE id=c.id AND phase='loading' AND phase_started_at=r.cycle_started_at
    AND current_port_side=r.departure_port_side AND passenger_count<seat_capacity RETURNING * INTO c;
  IF NOT FOUND THEN RAISE EXCEPTION 'INTERSTELLAR_CARRIER_CAPACITY_INVARIANT_VIOLATION' USING ERRCODE='23514'; END IF;
  UPDATE public.interstellar_carrier_reservations SET status='boarded',boarded_at=tick
  WHERE id=r.id AND status='reserved';
  IF NOT FOUND THEN RAISE EXCEPTION 'INTERSTELLAR_RESERVATION_BOARDING_RACE' USING ERRCODE='40001'; END IF;
  PERFORM private.depart_interstellar_carrier_if_full(c.id,tick);
  RETURN r.id;
END;
$function$


CREATE OR REPLACE FUNCTION private.promote_interstellar_carrier_walkup_queue(p_carrier_id uuid, p_as_of timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  tick timestamptz:=COALESCE(p_as_of,clock_timestamp());
  c public.interstellar_carriers%ROWTYPE;
  q public.interstellar_carrier_walkup_queue%ROWTYPE;
  s public.ships%ROWTYPE;
  r public.interstellar_carrier_reservations%ROWTYPE;
  dx smallint;dy smallint;dz smallint;ax smallint;ay smallint;az smallint;
  jump_port smallint;fare bigint;
  boarded integer:=0;
BEGIN
  SELECT * INTO c FROM public.interstellar_carriers WHERE id=p_carrier_id FOR UPDATE;
  IF NOT FOUND OR c.phase<>'last_call' OR tick>=c.phase_started_at+interval '15 minutes' THEN RETURN 0; END IF;
  IF c.current_port_side='a' THEN
    dx:=c.a_x;dy:=c.a_y;dz:=c.a_z;ax:=c.b_x;ay:=c.b_y;az:=c.b_z;fare:=c.fare_from_a_credits;
  ELSE
    dx:=c.b_x;dy:=c.b_y;dz:=c.b_z;ax:=c.a_x;ay:=c.a_y;az:=c.a_z;fare:=c.fare_from_b_credits;
  END IF;
  IF fare IS NULL OR fare<=0 THEN RAISE EXCEPTION 'INTERSTELLAR_CARRIER_FARE_NOT_CONFIGURED' USING ERRCODE='55000'; END IF;

  LOOP
    EXIT WHEN c.phase<>'last_call';
    IF c.passenger_count>=c.seat_capacity THEN
      PERFORM private.depart_interstellar_carrier_if_full(c.id,tick);
      EXIT;
    END IF;
    SELECT * INTO q FROM public.interstellar_carrier_walkup_queue
    WHERE carrier_id=c.id AND cycle_started_at=c.phase_started_at-interval '105 minutes'
      AND departure_port_side=c.current_port_side AND status='waiting'
    ORDER BY queue_number LIMIT 1 FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN EXIT; END IF;

    SELECT * INTO s FROM public.ships WHERE id=q.ship_id AND player_id=q.player_id FOR UPDATE;
    IF NOT FOUND THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='PLAYER_SHIP_NOT_FOUND' WHERE id=q.id;
      CONTINUE;
    END IF;
    IF private.has_active_bank_debt(q.player_id,dx,dy,dz) THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='BANK_ACTIVE_DEBT_BLOCKS_INTERSTELLAR_TRAVEL' WHERE id=q.id;
      CONTINUE;
    END IF;
    IF s.x<>dx OR s.y<>dy OR s.z<>dz OR s.space_x IS NOT NULL OR s.space_y IS NOT NULL
      OR s.local_zone_trip_id IS NOT NULL
      OR EXISTS(SELECT 1 FROM public.ship_planetary_travels WHERE ship_id=s.id AND completed_at IS NULL)
      OR EXISTS(SELECT 1 FROM public.ship_interplanetary_travels WHERE ship_id=s.id AND completed_at IS NULL) THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='SHIP_NOT_AT_DEPARTURE_PORT' WHERE id=q.id;
      CONTINUE;
    END IF;
    SELECT jump_port_planet INTO jump_port FROM public.systems WHERE x=dx AND y=dy AND z=dz;
    IF NOT FOUND OR s.planet_number<>jump_port THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='SHIP_NOT_AT_DEPARTURE_PORT' WHERE id=q.id;
      CONTINUE;
    END IF;
    IF EXISTS(SELECT 1 FROM public.interstellar_carrier_reservations
      WHERE ship_id=s.id AND status IN ('reserved','boarded','in_transit')) THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='ACTIVE_INTERSTELLAR_RESERVATION_EXISTS' WHERE id=q.id;
      CONTINUE;
    END IF;
    UPDATE public.ships SET credits=credits-fare WHERE id=s.id AND credits>=fare RETURNING * INTO s;
    IF NOT FOUND THEN
      UPDATE public.interstellar_carrier_walkup_queue SET status='rejected',closed_at=tick,
        failure_code='INSUFFICIENT_CREDITS' WHERE id=q.id;
      CONTINUE;
    END IF;
    INSERT INTO public.interstellar_carrier_reservations(
      carrier_id,player_id,ship_id,departure_port_side,departure_x,departure_y,departure_z,
      arrival_x,arrival_y,arrival_z,cycle_started_at,reserved_at,reservation_expires_at,
      ticket_fare_credits,status,boarded_at,boarding_source
    ) VALUES(c.id,q.player_id,q.ship_id,c.current_port_side,dx,dy,dz,ax,ay,az,
      q.cycle_started_at,q.queued_at,q.cycle_started_at+interval '105 minutes',fare,
      'boarded',tick,'walkup') RETURNING * INTO r;
    UPDATE public.interstellar_carriers SET passenger_count=passenger_count+1
    WHERE id=c.id AND phase='last_call' AND current_port_side=q.departure_port_side
      AND passenger_count<seat_capacity RETURNING * INTO c;
    IF NOT FOUND THEN RAISE EXCEPTION 'INTERSTELLAR_CARRIER_WALKUP_BOARDING_RACE' USING ERRCODE='40001'; END IF;
    UPDATE public.interstellar_carrier_walkup_queue SET status='boarded',reservation_id=r.id,
      boarded_at=tick,closed_at=tick WHERE id=q.id AND status='waiting';
    IF NOT FOUND THEN RAISE EXCEPTION 'INTERSTELLAR_WALKUP_QUEUE_PROMOTION_RACE' USING ERRCODE='40001'; END IF;
    boarded:=boarded+1;
    IF c.passenger_count>=c.seat_capacity THEN
      PERFORM private.depart_interstellar_carrier_if_full(c.id,tick);
      EXIT;
    END IF;
  END LOOP;
  RETURN boarded;
END;
$function$

