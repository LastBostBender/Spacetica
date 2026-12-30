-- Allow fractional litre purchases while preserving integer quantities for discrete goods.
-- Liquids are routed to operational storage / compatible reserve tanks and never duplicated in cargo.
-- Zero cargo volume is valid for liquid transactions because litres occupy dedicated resource storage.

ALTER TABLE private.ship_liquid_tank_contents
  ALTER COLUMN quantity_l TYPE numeric(18,8)
  USING quantity_l::numeric(18,8);

ALTER TABLE public.market_transactions
  ALTER COLUMN quantity TYPE numeric(18,8)
  USING quantity::numeric(18,8);

ALTER TABLE public.workshop_transactions
  ALTER COLUMN quantity TYPE numeric(18,8)
  USING quantity::numeric(18,8);

ALTER TABLE public.market_transactions
  DROP CONSTRAINT market_transactions_cargo_volume_m3_check;
ALTER TABLE public.market_transactions
  ADD CONSTRAINT market_transactions_cargo_volume_m3_check
  CHECK (cargo_volume_m3 >= 0);

ALTER TABLE public.workshop_transactions
  DROP CONSTRAINT workshop_transactions_cargo_volume_m3_check;
ALTER TABLE public.workshop_transactions
  ADD CONSTRAINT workshop_transactions_cargo_volume_m3_check
  CHECK (cargo_volume_m3 >= 0);

DO $route_precision$
DECLARE
  v_definition text;
  v_updated text;
BEGIN
  v_definition := pg_get_functiondef(
    'private.route_purchased_liquid(uuid,text,numeric)'::regprocedure
  );
  v_updated := replace(v_definition, 'numeric(18,6)', 'numeric(18,8)');
  v_updated := replace(v_updated, '+ 0.000001', '+ 0.00000001');
  v_updated := replace(v_updated, '0.0000005', '0.000000005');
  v_updated := replace(v_updated, ', 6);', ', 8);');

  IF v_updated = v_definition
     OR position('numeric(18,6)' IN v_updated) > 0
     OR position('0.000000005' IN v_updated) = 0
     OR position(', 8);' IN v_updated) = 0 THEN
    RAISE EXCEPTION 'LIQUID_ROUTING_PRECISION_PATCH_FAILED';
  END IF;

  EXECUTE v_updated;
END;
$route_precision$;

DO $fractional_purchase_functions$
DECLARE
  v_private_market text;
  v_private_workshop text;
  v_public_market text;
  v_public_workshop text;
  v_definition text;
  v_updated text;
BEGIN
  v_definition := pg_get_functiondef(
    'private.buy_market_good(text,integer)'::regprocedure
  );
  v_updated := replace(v_definition, 'p_quantity integer', 'p_quantity numeric');
  v_updated := replace(
    v_updated,
    $old$IF NOT FOUND THEN RAISE EXCEPTION 'GOOD_SOLD_AT_WORKSHOP' USING ERRCODE = '22023'; END IF;$old$,
    $new$IF NOT FOUND THEN RAISE EXCEPTION 'GOOD_SOLD_AT_WORKSHOP' USING ERRCODE = '22023'; END IF;
  IF p_quantity <> round(p_quantity, 8)
     OR (g.quantity_unit <> 'L' AND p_quantity <> trunc(p_quantity)) THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;$new$
  );
  v_updated := replace(
    v_updated,
    'total := unit_price * p_quantity;',
    'total := GREATEST(1, ROUND(unit_price::numeric * p_quantity)::bigint);'
  );
  v_updated := replace(
    v_updated,
    'base_total := round(g.reference_price_credits * modifier)::bigint * p_quantity;',
    'base_total := GREATEST(0, ROUND(round(g.reference_price_credits * modifier)::numeric * p_quantity)::bigint);'
  );
  v_updated := replace(
    v_updated,
    $old$  INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
  VALUES (s.id, g.code, p_quantity, clock_timestamp())
  ON CONFLICT (ship_id, good_code)
  DO UPDATE SET quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
                updated_at = EXCLUDED.updated_at;$old$,
    $new$  IF NOT v_is_liquid THEN
    INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
    VALUES (s.id, g.code, p_quantity, clock_timestamp())
    ON CONFLICT (ship_id, good_code)
    DO UPDATE SET quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
                  updated_at = EXCLUDED.updated_at;
  END IF;$new$
  );

  IF position('p_quantity numeric' IN v_updated) = 0
     OR position('p_quantity <> round(p_quantity, 8)' IN v_updated) = 0
     OR position('IF NOT v_is_liquid THEN' IN v_updated) = 0
     OR position('GREATEST(1, ROUND(unit_price::numeric * p_quantity)::bigint)' IN v_updated) = 0 THEN
    RAISE EXCEPTION 'MARKET_LIQUID_PURCHASE_PATCH_FAILED';
  END IF;
  v_private_market := v_updated;

  v_definition := pg_get_functiondef(
    'private.buy_workshop_good(text,integer)'::regprocedure
  );
  v_updated := replace(v_definition, 'p_quantity integer', 'p_quantity numeric');
  v_updated := replace(
    v_updated,
    $old$  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_NOT_AVAILABLE_AT_WORKSHOP' USING ERRCODE = '22023';
  END IF;$old$,
    $new$  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_NOT_AVAILABLE_AT_WORKSHOP' USING ERRCODE = '22023';
  END IF;

  IF p_quantity <> round(p_quantity, 8)
     OR (g.quantity_unit <> 'L' AND p_quantity <> trunc(p_quantity)) THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;$new$
  );
  v_updated := replace(
    v_updated,
    'total := unit_price * p_quantity;',
    'total := GREATEST(1, ROUND(unit_price::numeric * p_quantity)::bigint);'
  );
  v_updated := replace(
    v_updated,
    'base_total := round(g.reference_price_credits * modifier)::bigint * p_quantity;',
    'base_total := GREATEST(0, ROUND(round(g.reference_price_credits * modifier)::numeric * p_quantity)::bigint);'
  );
  v_updated := replace(
    v_updated,
    $old$  INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
  VALUES (s.id, g.code, p_quantity, clock_timestamp())
  ON CONFLICT (ship_id, good_code)
  DO UPDATE
    SET quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
        updated_at = EXCLUDED.updated_at;$old$,
    $new$  IF NOT v_is_liquid THEN
    INSERT INTO public.ship_inventory (ship_id, good_code, quantity, updated_at)
    VALUES (s.id, g.code, p_quantity, clock_timestamp())
    ON CONFLICT (ship_id, good_code)
    DO UPDATE
      SET quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
          updated_at = EXCLUDED.updated_at;
  END IF;$new$
  );

  IF position('p_quantity numeric' IN v_updated) = 0
     OR position('p_quantity <> round(p_quantity, 8)' IN v_updated) = 0
     OR position('IF NOT v_is_liquid THEN' IN v_updated) = 0
     OR position('GREATEST(1, ROUND(unit_price::numeric * p_quantity)::bigint)' IN v_updated) = 0 THEN
    RAISE EXCEPTION 'WORKSHOP_LIQUID_PURCHASE_PATCH_FAILED';
  END IF;
  v_private_workshop := v_updated;

  v_public_market := pg_get_functiondef(
    'public.buy_market_good(text,integer)'::regprocedure
  );
  v_public_market := replace(v_public_market, 'p_quantity integer', 'p_quantity numeric');

  v_public_workshop := pg_get_functiondef(
    'public.buy_workshop_good(text,integer)'::regprocedure
  );
  v_public_workshop := replace(v_public_workshop, 'p_quantity integer', 'p_quantity numeric');

  IF position('p_quantity numeric' IN v_public_market) = 0
     OR position('p_quantity numeric' IN v_public_workshop) = 0 THEN
    RAISE EXCEPTION 'PUBLIC_LIQUID_PURCHASE_WRAPPER_PATCH_FAILED';
  END IF;

  DROP FUNCTION public.buy_market_good(text,integer);
  DROP FUNCTION public.buy_workshop_good(text,integer);
  DROP FUNCTION private.buy_market_good(text,integer);
  DROP FUNCTION private.buy_workshop_good(text,integer);

  EXECUTE v_private_market;
  EXECUTE v_private_workshop;
  EXECUTE v_public_market;
  EXECUTE v_public_workshop;
END;
$fractional_purchase_functions$;

REVOKE ALL ON FUNCTION private.buy_market_good(text,numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.buy_workshop_good(text,numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.buy_market_good(text,numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION private.buy_workshop_good(text,numeric) TO authenticated;

REVOKE ALL ON FUNCTION public.buy_market_good(text,numeric) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.buy_workshop_good(text,numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.buy_market_good(text,numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION public.buy_workshop_good(text,numeric) TO authenticated;

COMMENT ON COLUMN private.ship_liquid_tank_contents.quantity_l IS
  'Liquid reserve quantity in litres, persisted to eight decimal places.';
COMMENT ON COLUMN public.market_transactions.quantity IS
  'Transaction quantity in the good native unit; liquid litres may be fractional to eight decimal places.';
COMMENT ON COLUMN public.workshop_transactions.quantity IS
  'Transaction quantity in the good native unit; liquid litres may be fractional to eight decimal places.';

NOTIFY pgrst, 'reload schema';
