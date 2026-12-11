CREATE OR REPLACE FUNCTION public.get_planet_market()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  market_data jsonb;
  tradable_goods jsonb;
  sellable_inventory_goods jsonb;
  planet_vocation text;
  planet_vocations text[];
BEGIN
  market_data := private.get_planet_market();
  planet_vocation := market_data #>> '{planet,vocation}';

  SELECT ARRAY[planet_vocation] || COALESCE(
    ARRAY(
      SELECT jsonb_array_elements_text(
        COALESCE(market_data #> '{planet,secondary_vocations}', '[]'::jsonb)
      )
    ),
    ARRAY[]::text[]
  )
  INTO planet_vocations;

  SELECT COALESCE(
    jsonb_agg(entries.good ORDER BY entries.good->>'name'),
    '[]'::jsonb
  )
  INTO tradable_goods
  FROM jsonb_array_elements(COALESCE(market_data->'goods', '[]'::jsonb))
    AS entries(good)
  WHERE EXISTS (
    SELECT 1
    FROM public.goods AS g
    WHERE g.code = entries.good->>'code'
      AND g.sales_channel = 'market'
      AND (
        planet_vocation = 'neutral'
        OR g.branch = ANY(planet_vocations)
      )
  );

  SELECT COALESCE(
    jsonb_agg(entries.good ORDER BY entries.good->>'name'),
    '[]'::jsonb
  )
  INTO sellable_inventory_goods
  FROM jsonb_array_elements(COALESCE(market_data->'goods', '[]'::jsonb))
    AS entries(good)
  WHERE COALESCE((entries.good->>'inventory_quantity')::integer, 0) > 0
    AND EXISTS (
      SELECT 1
      FROM public.goods AS g
      WHERE g.code = entries.good->>'code'
        AND g.sales_channel = 'market'
    );

  market_data := jsonb_set(market_data, '{goods}', tradable_goods, false);
  RETURN jsonb_set(market_data, '{sell_goods}', sellable_inventory_goods, true);
END;
$function$;
