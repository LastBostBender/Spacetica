ALTER TABLE public.goods
  ADD COLUMN discovery_class text,
  ADD COLUMN market_buyable boolean NOT NULL DEFAULT true;

ALTER TABLE public.goods
  ADD CONSTRAINT goods_discovery_class_valid
  CHECK (discovery_class IS NULL OR discovery_class IN ('raw', 'refined'));

UPDATE public.goods
SET discovery_class = CASE code
  WHEN 'copper_ore' THEN 'raw'
  WHEN 'petreoro' THEN 'raw'
  WHEN 'water' THEN 'raw'
  WHEN 'freeze_dried_protein' THEN 'refined'
  WHEN 'synthetic_pizza' THEN 'refined'
  WHEN 'cobrelite_ammunition' THEN 'refined'
  ELSE NULL
END;

INSERT INTO public.goods (
  code,
  name,
  branch,
  cargo_volume_m3,
  reference_price_credits,
  functional_type,
  fuel_type,
  sales_channel,
  category,
  food_units_per_item,
  water_units_per_item,
  generation,
  physical_state,
  quantity_unit,
  bulk_density_kg_m3,
  probe_type,
  discovery_class,
  market_buyable
) VALUES (
  'spatial_viscosity',
  'Viscosidad espacial',
  'agriculture',
  0.001,
  1,
  'commodity',
  NULL,
  'market',
  'material',
  NULL,
  NULL,
  1,
  'liquid',
  'L',
  NULL,
  NULL,
  'raw',
  false
);

CREATE OR REPLACE FUNCTION private.guard_market_good_purchase()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_market_buyable boolean;
BEGIN
  IF NEW.side = 'buy' THEN
    SELECT g.market_buyable
    INTO v_market_buyable
    FROM public.goods AS g
    WHERE g.code = NEW.good_code
      AND g.sales_channel = 'market';

    IF FOUND AND NOT v_market_buyable THEN
      RAISE EXCEPTION 'GOOD_NOT_PURCHASABLE'
        USING ERRCODE = '22023';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.guard_market_good_purchase() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS guard_market_good_purchase
  ON public.market_transactions;

CREATE TRIGGER guard_market_good_purchase
BEFORE INSERT ON public.market_transactions
FOR EACH ROW
EXECUTE FUNCTION private.guard_market_good_purchase();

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
        'probe_type', g.probe_type,
        'discovery_class', g.discovery_class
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
    AND g.market_buyable
    AND (
      planet_vocation = 'neutral'
      OR g.branch = ANY(planet_vocations)
    );

  SELECT COALESCE(
    jsonb_agg(
      entries.good || jsonb_build_object(
        'generation', g.generation,
        'category', g.category,
        'probe_type', g.probe_type,
        'discovery_class', g.discovery_class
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
$function$;

NOTIFY pgrst, 'reload schema';
