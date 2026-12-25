-- Keep manufactured fuels out of NPC purchase channels until recipe access is designed.

CREATE INDEX IF NOT EXISTS ship_fabrication_liquid_reservations_good_code_idx
  ON private.ship_fabrication_liquid_reservations(good_code);
UPDATE public.goods SET sales_channel='market'
WHERE category='fuel' AND code<>'petreoro';

DO $migration$
DECLARE v_definition text; v_replacement text;
BEGIN
  v_definition:=pg_get_functiondef('private.get_planet_market()'::regprocedure);
  v_replacement:=replace(v_definition,
$old$  WHERE g.sales_channel = 'market'
    AND v_planet.vocation <> 'neutral'
    AND g.branch <> v_planet.vocation
    AND NOT (
      g.branch = ANY(COALESCE(v_planet.secondary_vocations, ARRAY[]::text[]))
    );$old$,
$new$  WHERE g.sales_channel='market'
    AND v_planet.vocation<>'neutral'
    AND (
      g.functional_type='fuel'
      OR (
        g.branch<>v_planet.vocation
        AND NOT (g.branch=ANY(COALESCE(v_planet.secondary_vocations,ARRAY[]::text[])))
      )
    );$new$);
  IF v_replacement=v_definition THEN
    RAISE EXCEPTION 'Could not apply global fuel sale filter to get_planet_market';
  END IF;
  EXECUTE v_replacement;

  v_definition:=pg_get_functiondef('private.sell_market_good(text,integer)'::regprocedure);
  v_replacement:=replace(v_definition,
$old$  IF g.branch = p.vocation
    OR g.branch = ANY(COALESCE(p.secondary_vocations, ARRAY[]::text[]))
  THEN$old$,
$new$  IF g.functional_type<>'fuel' AND (
    g.branch=p.vocation
    OR g.branch=ANY(COALESCE(p.secondary_vocations,ARRAY[]::text[]))
  ) THEN$new$);
  IF v_replacement=v_definition THEN
    RAISE EXCEPTION 'Could not apply global fuel sale rule to sell_market_good';
  END IF;
  EXECUTE v_replacement;
END;
$migration$;
NOTIFY pgrst,'reload schema';
