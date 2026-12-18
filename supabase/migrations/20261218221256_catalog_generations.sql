ALTER TABLE public.goods
  ADD COLUMN generation smallint NOT NULL DEFAULT 1
  CONSTRAINT goods_generation_positive CHECK (generation >= 1);

ALTER TABLE public.ship_module_catalog
  ADD COLUMN generation smallint NOT NULL DEFAULT 1
  CONSTRAINT ship_module_catalog_generation_positive CHECK (generation >= 1);

COMMENT ON COLUMN public.goods.generation IS
  'Generation of the catalogue item, aligned with the research generation that produces it.';
COMMENT ON COLUMN public.ship_module_catalog.generation IS
  'Generation of the ship module, aligned with the research generation that produces it.';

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
        'category', g.category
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
        'category', g.category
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
  WHERE COALESCE((entries.good->>'inventory_quantity')::integer, 0) > 0
    AND g.sales_channel = 'market';

  market_data := jsonb_set(market_data, '{goods}', tradable_goods, false);
  RETURN jsonb_set(market_data, '{sell_goods}', sellable_inventory_goods, true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_planet_workshop()
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
  WITH payload AS MATERIALIZED (
    SELECT private.get_planet_workshop() AS value
  )
  SELECT payload.value || jsonb_build_object(
    'goods',
    COALESCE((
      SELECT jsonb_agg(
        entries.item || jsonb_build_object(
          'generation', g.generation,
          'category', g.category
        )
        ORDER BY g.generation, g.category, g.name
      )
      FROM jsonb_array_elements(COALESCE(payload.value->'goods', '[]'::jsonb))
        AS entries(item)
      JOIN public.goods AS g
        ON g.code = entries.item->>'code'
    ), '[]'::jsonb),
    'sell_goods',
    COALESCE((
      SELECT jsonb_agg(
        entries.item || jsonb_build_object(
          'generation', g.generation,
          'category', g.category
        )
        ORDER BY g.generation, g.category, g.name
      )
      FROM jsonb_array_elements(COALESCE(payload.value->'sell_goods', '[]'::jsonb))
        AS entries(item)
      JOIN public.goods AS g
        ON g.code = entries.item->>'code'
    ), '[]'::jsonb),
    'modules',
    COALESCE((
      SELECT jsonb_agg(
        entries.item || jsonb_build_object('generation', c.generation)
        ORDER BY c.generation, c.family, c.name
      )
      FROM jsonb_array_elements(COALESCE(payload.value->'modules', '[]'::jsonb))
        AS entries(item)
      JOIN public.ship_module_catalog AS c
        ON c.module_code = entries.item->>'module_code'
    ), '[]'::jsonb)
  )
  FROM payload;
$function$;
