-- Re-establish integer-only quantities at every store boundary.
-- Operational resource stores retain fractional precision for consumption and transfer.

ALTER TABLE private.ship_liquid_tank_contents
  ALTER COLUMN quantity_l TYPE numeric(14,6)
  USING quantity_l::numeric(14,6);

ALTER TABLE public.market_transactions
  ALTER COLUMN quantity TYPE integer
  USING quantity::integer;

ALTER TABLE public.workshop_transactions
  ALTER COLUMN quantity TYPE integer
  USING quantity::integer;

DO $restore_liquid_internal_precision$
DECLARE
  v_definition text;
  v_updated text;
BEGIN
  v_definition := pg_get_functiondef(
    'private.route_purchased_liquid(uuid,text,numeric)'::regprocedure
  );
  v_updated := replace(v_definition, 'numeric(18,8)', 'numeric(18,6)');
  v_updated := replace(v_updated, '+ 0.00000001', '+ 0.000001');
  v_updated := replace(v_updated, '0.000000005', '0.0000005');
  v_updated := replace(v_updated, ', 8);', ', 6);');

  IF v_updated = v_definition
     OR position('numeric(18,8)' IN v_updated) > 0
     OR position('0.000000005' IN v_updated) > 0
     OR position(', 8);' IN v_updated) > 0
     OR position('numeric(18,6)' IN v_updated) = 0 THEN
    RAISE EXCEPTION 'RESTORE_INTERNAL_LIQUID_PRECISION_FAILED';
  END IF;

  EXECUTE v_updated;
END;
$restore_liquid_internal_precision$;

DO $restore_integer_purchase_rpcs$
DECLARE
  v_private_market text;
  v_private_workshop text;
  v_public_market text;
  v_public_workshop text;
  v_definition text;
  v_updated text;
BEGIN
  v_definition := pg_get_functiondef(
    'private.buy_market_good(text,numeric)'::regprocedure
  );
  v_updated := replace(v_definition, 'p_quantity numeric', 'p_quantity integer');
  v_updated := replace(
    v_updated,
    $old$  IF p_quantity <> round(p_quantity, 8)
     OR (g.quantity_unit <> 'L' AND p_quantity <> trunc(p_quantity)) THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;$old$,
    ''
  );
  v_updated := replace(
    v_updated,
    'total := GREATEST(1, ROUND(unit_price::numeric * p_quantity)::bigint);',
    'total := unit_price * p_quantity;'
  );
  v_updated := replace(
    v_updated,
    'base_total := GREATEST(0, ROUND(round(g.reference_price_credits * modifier)::numeric * p_quantity)::bigint);',
    'base_total := round(g.reference_price_credits * modifier)::bigint * p_quantity;'
  );

  IF position('p_quantity integer' IN v_updated) = 0
     OR position('p_quantity <> round' IN v_updated) > 0
     OR position('IF NOT v_is_liquid THEN' IN v_updated) = 0
     OR position('total := unit_price * p_quantity;' IN v_updated) = 0 THEN
    RAISE EXCEPTION 'RESTORE_MARKET_INTEGER_PURCHASE_FAILED';
  END IF;
  v_private_market := v_updated;

  v_definition := pg_get_functiondef(
    'private.buy_workshop_good(text,numeric)'::regprocedure
  );
  v_updated := replace(v_definition, 'p_quantity numeric', 'p_quantity integer');
  v_updated := replace(
    v_updated,
    $old$  IF p_quantity <> round(p_quantity, 8)
     OR (g.quantity_unit <> 'L' AND p_quantity <> trunc(p_quantity)) THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;$old$,
    ''
  );
  v_updated := replace(
    v_updated,
    'total := GREATEST(1, ROUND(unit_price::numeric * p_quantity)::bigint);',
    'total := unit_price * p_quantity;'
  );
  v_updated := replace(
    v_updated,
    'base_total := GREATEST(0, ROUND(round(g.reference_price_credits * modifier)::numeric * p_quantity)::bigint);',
    'base_total := round(g.reference_price_credits * modifier)::bigint * p_quantity;'
  );

  IF position('p_quantity integer' IN v_updated) = 0
     OR position('p_quantity <> round' IN v_updated) > 0
     OR position('IF NOT v_is_liquid THEN' IN v_updated) = 0
     OR position('total := unit_price * p_quantity;' IN v_updated) = 0 THEN
    RAISE EXCEPTION 'RESTORE_WORKSHOP_INTEGER_PURCHASE_FAILED';
  END IF;
  v_private_workshop := v_updated;

  v_public_market := replace(
    pg_get_functiondef('public.buy_market_good(text,numeric)'::regprocedure),
    'p_quantity numeric',
    'p_quantity integer'
  );
  v_public_workshop := replace(
    pg_get_functiondef('public.buy_workshop_good(text,numeric)'::regprocedure),
    'p_quantity numeric',
    'p_quantity integer'
  );

  IF position('p_quantity integer' IN v_public_market) = 0
     OR position('p_quantity integer' IN v_public_workshop) = 0 THEN
    RAISE EXCEPTION 'RESTORE_PUBLIC_INTEGER_PURCHASE_WRAPPERS_FAILED';
  END IF;

  DROP FUNCTION public.buy_market_good(text,numeric);
  DROP FUNCTION public.buy_workshop_good(text,numeric);
  DROP FUNCTION private.buy_market_good(text,numeric);
  DROP FUNCTION private.buy_workshop_good(text,numeric);

  EXECUTE v_private_market;
  EXECUTE v_private_workshop;
  EXECUTE v_public_market;
  EXECUTE v_public_workshop;
END;
$restore_integer_purchase_rpcs$;

REVOKE ALL ON FUNCTION private.buy_market_good(text,integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.buy_workshop_good(text,integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.buy_market_good(text,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION private.buy_workshop_good(text,integer) TO authenticated;

REVOKE ALL ON FUNCTION public.buy_market_good(text,integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.buy_workshop_good(text,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.buy_market_good(text,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.buy_workshop_good(text,integer) TO authenticated;

COMMENT ON COLUMN private.ship_liquid_tank_contents.quantity_l IS
  'Operational liquid reserve quantity in litres; retains fractional precision for consumption and transfer.';
COMMENT ON COLUMN public.market_transactions.quantity IS
  'Integer quantity of the good purchased or sold in its native store unit.';
COMMENT ON COLUMN public.workshop_transactions.quantity IS
  'Integer quantity of the good purchased or sold in its native store unit.';

NOTIFY pgrst, 'reload schema';
