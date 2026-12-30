-- Keep exposed RPC wrappers SECURITY INVOKER; private entrypoints enforce ownership.
CREATE OR REPLACE FUNCTION public.get_p2p_market()
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
  SELECT private.get_p2p_market();
$function$;

CREATE OR REPLACE FUNCTION public.create_p2p_market_order(
  p_side text,
  p_good_code text,
  p_quantity bigint,
  p_limit_price_credits bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
  SELECT private.create_p2p_market_order(
    p_side, p_good_code, p_quantity, p_limit_price_credits, p_request_id
  );
$function$;

CREATE OR REPLACE FUNCTION public.cancel_p2p_market_order(
  p_order_id uuid
)
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
  SELECT private.cancel_p2p_market_order(p_order_id);
$function$;

GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.get_p2p_market() TO authenticated;
GRANT EXECUTE ON FUNCTION private.create_p2p_market_order(text, text, bigint, bigint, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.cancel_p2p_market_order(uuid) TO authenticated;
