CREATE OR REPLACE FUNCTION public.get_planet_market()
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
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
    jsonb_agg(
      entries.good || jsonb_build_object(
        'generation', g.generation,
        'category', g.category,
        'probe_type', g.probe_type
      )
      ORDER BY g.generation, g.category, g.name
    ),
    '[]'::jsonb
  )
  INTO tradable_goods
  FROM jsonb_array_elements(COALESCE(market_data->'goods', '[]'::jsonb))
    AS entries(good)
  JOIN public.goods AS g
    ON g.code = entries.good->>'code'
  WHERE g.sales_channel = 'market'
    AND (
      planet_vocation = 'neutral'
      OR g.branch = ANY(planet_vocations)
    );

  SELECT COALESCE(
    jsonb_agg(
      entries.good || jsonb_build_object(
        'generation', g.generation,
        'category', g.category,
        'probe_type', g.probe_type
      )
      ORDER BY g.generation, g.category, g.name
    ),
    '[]'::jsonb
  )
  INTO sellable_inventory_goods
  FROM jsonb_array_elements(COALESCE(market_data->'goods', '[]'::jsonb))
    AS entries(good)
  JOIN public.goods AS g
    ON g.code = entries.good->>'code'
  WHERE COALESCE(NULLIF(entries.good->>'inventory_quantity','')::numeric,0) > 0
    AND g.sales_channel = 'market';

  market_data := jsonb_set(market_data, '{goods}', tradable_goods, false);
  RETURN jsonb_set(market_data, '{sell_goods}', sellable_inventory_goods, true);
END;
$function$
;

NOTIFY pgrst, 'reload schema';
