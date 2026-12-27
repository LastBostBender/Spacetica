-- Workshop purchases of probe goods must enter probe inventory, not generic cargo.
CREATE OR REPLACE FUNCTION private.buy_workshop_good(p_good_code text, p_quantity integer)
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
  used_cargo numeric(16,9);
  added_cargo numeric(16,9);
  modifier numeric(4,2);
  pricing record;
  unit_price bigint;
  total bigint;
  base_total bigint;
  spread bigint;
  new_used_cargo numeric(16,9);
  v_is_liquid boolean;
  v_is_probe boolean;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 10000000 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT id
  INTO ship_id_value
  FROM public.ships
  WHERE player_id = uid;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO initial_ship
  FROM public.ships
  WHERE id = ship_id_value;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO t
  FROM public.bank_treasuries
  WHERE system_x = initial_ship.x
    AND system_y = initial_ship.y
    AND system_z = initial_ship.z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'BANK_TREASURY_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO s
  FROM public.ships
  WHERE id = ship_id_value
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF s.x <> initial_ship.x OR s.y <> initial_ship.y OR s.z <> initial_ship.z THEN
    RAISE EXCEPTION 'BANK_CONTEXT_CHANGED_RETRY' USING ERRCODE = '40001';
  END IF;

  IF NOT private.market_ship_is_docked(s.id) THEN
    RAISE EXCEPTION 'SHIP_NOT_DOCKED_AT_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT *
  INTO g
  FROM public.goods
  WHERE code = p_good_code
    AND sales_channel = 'workshop';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_NOT_AVAILABLE_AT_WORKSHOP' USING ERRCODE = '22023';
  END IF;



  SELECT *
  INTO p
  FROM public.planets
  WHERE system_x = s.x
    AND system_y = s.y
    AND system_z = s.z
    AND planet_number = s.planet_number;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_PLANET_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF p.vocation = 'neutral' THEN
    IF g.functional_type <> 'fuel' THEN
      RAISE EXCEPTION 'GOOD_NOT_SOLD_AT_THIS_PLANET' USING ERRCODE = '55000';
    END IF;
  ELSIF g.functional_type <> 'fuel'
    AND NOT (
      g.branch = p.vocation
      OR g.branch = ANY(COALESCE(p.secondary_vocations, ARRAY[]::text[]))
    )
  THEN
    RAISE EXCEPTION 'GOOD_NOT_SOLD_AT_THIS_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT * INTO pricing
  FROM private.calculate_market_prices(
    g.reference_price_credits,
    g.branch,
    p.vocation,
    p.secondary_vocations,
    NULL
  );
  modifier := pricing.vocation_modifier;
  unit_price := pricing.npc_sell_to_player_price_credits;
  total := unit_price * p_quantity;
  base_total := pricing.adjusted_reference_price_credits * p_quantity;
  spread := greatest(0, total - base_total);
  v_is_liquid := g.physical_state = 'liquid' AND g.quantity_unit = 'L';
  v_is_probe := g.probe_type IS NOT NULL;
  added_cargo := CASE WHEN v_is_liquid THEN 0 ELSE g.cargo_volume_m3 * p_quantity END;

  IF s.credits < total THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '23514';
  END IF;

  SELECT private.ship_used_cargo_volume(s.id) INTO used_cargo;
  IF v_is_liquid THEN
    PERFORM private.route_purchased_liquid(s.id, g.code, p_quantity);
  ELSIF used_cargo + added_cargo > s.cargo_capacity_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;

  UPDATE public.ships
  SET credits = credits - total
  WHERE id = s.id;

  UPDATE public.bank_treasuries
  SET treasury_credits = treasury_credits + spread,
      updated_at = clock_timestamp()
  WHERE system_x = s.x
    AND system_y = s.y
    AND system_z = s.z;

  IF NOT v_is_liquid THEN
    IF v_is_probe THEN
      INSERT INTO public.ship_probe_inventory (ship_id, probe_code, quantity, updated_at)
      VALUES (s.id, g.code, p_quantity, clock_timestamp())
      ON CONFLICT (ship_id, probe_code)
      DO UPDATE
        SET quantity = public.ship_probe_inventory.quantity + EXCLUDED.quantity,
            updated_at = EXCLUDED.updated_at;
    ELSE
      INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
      VALUES (s.id, g.code, p_quantity, clock_timestamp())
      ON CONFLICT (ship_id, good_code)
      DO UPDATE
        SET quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
            updated_at = EXCLUDED.updated_at;
    END IF;
  END IF;

  INSERT INTO public.workshop_transactions (
    ship_id, system_x, system_y, system_z, planet_number, good_code,
    quantity, unit_price_credits, total_credits, cargo_volume_m3
  )
  VALUES (
    s.id, s.x, s.y, s.z, s.planet_number, g.code,
    p_quantity, unit_price, total, added_cargo
  );

  IF spread > 0 THEN
    INSERT INTO public.bank_transactions (
      system_x, system_y, system_z, player_id, ship_id, event_type,
      amount_credits, treasury_delta_credits, ship_delta_credits, metadata
    )
    VALUES (
      s.x, s.y, s.z, uid, s.id, 'workshop_spread_income',
      spread, spread, 0,
      jsonb_build_object('good_code', g.code, 'channel', 'workshop')
    );
  END IF;

  new_used_cargo := used_cargo + added_cargo;

  RETURN jsonb_build_object(
    'side', 'buy',
    'good_code', g.code,
    'good_name', g.name,
    'probe_type', g.probe_type,
    'quantity', p_quantity,
    'unit_price_credits', unit_price,
    'total_credits', total,
    'credits', s.credits - total,
    'used_cargo_m3', new_used_cargo,
    'cargo_capacity_m3', s.cargo_capacity_m3,
    'free_cargo_m3', s.cargo_capacity_m3 - new_used_cargo
  );
END;
$function$
;