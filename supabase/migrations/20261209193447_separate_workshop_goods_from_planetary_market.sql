CREATE OR REPLACE FUNCTION public.get_planet_market()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  market_data jsonb;
  tradable_goods jsonb;
BEGIN
  market_data := private.get_planet_market();

  SELECT COALESCE(
    jsonb_agg(entries.good ORDER BY entries.good->>'name'),
    '[]'::jsonb
  )
  INTO tradable_goods
  FROM jsonb_array_elements(COALESCE(market_data->'goods', '[]'::jsonb))
    AS entries(good)
  WHERE entries.good->>'branch' <> 'warfare';

  RETURN jsonb_set(market_data, '{goods}', tradable_goods, false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.buy_market_good(
  p_good_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  good_branch text;
BEGIN
  SELECT g.branch
  INTO good_branch
  FROM public.goods AS g
  WHERE g.code = p_good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INVALID_GOOD' USING ERRCODE = '22023';
  END IF;

  IF good_branch = 'warfare' THEN
    RAISE EXCEPTION 'GOOD_RESERVED_FOR_WORKSHOP' USING ERRCODE = '55000';
  END IF;

  RETURN private.buy_market_good(p_good_code, p_quantity);
END;
$function$;

CREATE OR REPLACE FUNCTION public.sell_market_good(
  p_good_code text,
  p_quantity integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  good_branch text;
BEGIN
  SELECT g.branch
  INTO good_branch
  FROM public.goods AS g
  WHERE g.code = p_good_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INVALID_GOOD' USING ERRCODE = '22023';
  END IF;

  IF good_branch = 'warfare' THEN
    RAISE EXCEPTION 'GOOD_RESERVED_FOR_WORKSHOP' USING ERRCODE = '55000';
  END IF;

  RETURN private.sell_market_good(p_good_code, p_quantity);
END;
$function$;

REVOKE ALL ON FUNCTION public.get_planet_market() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.buy_market_good(text, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.sell_market_good(text, integer) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.get_planet_market() TO authenticated;
GRANT EXECUTE ON FUNCTION public.buy_market_good(text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.sell_market_good(text, integer) TO authenticated;
