CREATE OR REPLACE FUNCTION private.p2p_market_sellable_quantity(
  p_ship_id uuid,
  p_good_code text
)
RETURNS numeric
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_probe_type text;
  v_physical_state text;
  v_quantity_unit text;
  v_stock numeric;
BEGIN
  SELECT g.probe_type, g.physical_state, g.quantity_unit
    INTO v_probe_type, v_physical_state, v_quantity_unit
  FROM public.goods AS g
  WHERE g.code = p_good_code;

  IF NOT FOUND THEN
    RETURN 0;
  END IF;

  -- Probe instances carry lifecycle state; only uninstanced probe stock is tradable.
  IF v_probe_type IS NOT NULL THEN
    RETURN COALESCE((
      SELECT i.quantity::numeric
      FROM public.ship_probe_inventory AS i
      WHERE i.ship_id = p_ship_id AND i.probe_code = p_good_code
    ), 0);
  END IF;

  v_stock := COALESCE(
    private.ship_sellable_good_quantity(p_ship_id, p_good_code),
    0
  );

  -- P2P orders use whole native units. Fractional litres remain operational
  -- reserve and cannot create a sell order; discard the non-tradable fraction.
  IF v_physical_state = 'liquid' AND v_quantity_unit = 'L' THEN
    RETURN GREATEST(0, trunc(v_stock));
  END IF;

  RETURN GREATEST(0, v_stock);
END;
$function$;

COMMENT ON FUNCTION private.p2p_market_sellable_quantity(uuid, text) IS
  'Returns P2P-tradable stock in whole native units; fractional litre residue in liquid tanks is not tradable.';
