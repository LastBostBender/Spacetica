
ALTER TABLE public.goods
  DROP CONSTRAINT IF EXISTS goods_essential_market_channel_check;

UPDATE public.goods
SET sales_channel = 'workshop',
    market_buyable = false
WHERE code = 'petreoro'
  AND functional_type = 'fuel'
  AND category = 'fuel';

DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_get_functiondef('private.get_planet_market()'::regprocedure);
  v_old := $old$
        v_planet.vocation <> 'neutral'
        AND (
          g.branch = v_planet.vocation
          OR g.branch = ANY(COALESCE(v_planet.secondary_vocations, ARRAY[]::text[]))
        )$old$;
  v_new := $new$
        v_planet.vocation <> 'neutral'
        AND (
          g.functional_type = 'fuel'
          OR g.branch = v_planet.vocation
          OR g.branch = ANY(COALESCE(v_planet.secondary_vocations, ARRAY[]::text[]))
        )$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Market catalog specialized eligibility block not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.buy_market_good(text,integer)'::regprocedure);
  v_old := $old$
  ELSIF NOT (
    g.branch = p.vocation
    OR g.branch = ANY(COALESCE(p.secondary_vocations, ARRAY[]::text[]))
  ) THEN$old$;
  v_new := $new$
  ELSIF NOT (
    g.functional_type = 'fuel'
    OR g.branch = p.vocation
    OR g.branch = ANY(COALESCE(p.secondary_vocations, ARRAY[]::text[]))
  ) THEN$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Market purchase eligibility guard not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.get_planet_workshop()'::regprocedure);
  v_old := $old$
  CROSS JOIN LATERAL (
    SELECT CASE
      WHEN v_planet.vocation = g.branch THEN 0.70::numeric
      WHEN v_planet.secondary_vocations[1] = g.branch THEN 0.85::numeric
      WHEN v_planet.secondary_vocations[2] = g.branch THEN 0.90::numeric
      ELSE 1.00::numeric
    END AS modifier
  ) AS price_data$old$;
  v_new := $new$
  CROSS JOIN LATERAL private.calculate_market_prices(
    g.reference_price_credits,
    g.branch,
    v_planet.vocation,
    v_planet.secondary_vocations,
    NULL
  ) AS price_data$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop price modifier block not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := $old$'vocation_modifier', price_data.modifier,$old$;
  v_new := $new$'vocation_modifier', price_data.vocation_modifier,$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop vocation modifier output not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := $old$
          round(g.reference_price_credits * price_data.modifier * 1.10)::bigint,$old$;
  v_new := $new$          price_data.npc_sell_to_player_price_credits,$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop NPC sell price expression not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := $old$
          round(g.reference_price_credits * price_data.modifier * 0.90)::bigint,$old$;
  v_new := $new$          price_data.npc_buy_from_player_price_credits,$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop NPC buy price expression not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$
  WHERE g.sales_channel = 'workshop'
    AND (g.functional_type = 'fuel' OR g.branch = 'warfare');$old$;
  v_new := $new$
  WHERE g.sales_channel = 'workshop'
    AND (
      g.functional_type = 'fuel'
      OR (
        v_planet.vocation <> 'neutral'
        AND (
          g.branch = v_planet.vocation
          OR g.branch = ANY(COALESCE(v_planet.secondary_vocations, ARRAY[]::text[]))
        )
      )
    );$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop NPC sell catalog filter not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$
  WHERE g.sales_channel = 'workshop'
    AND (g.functional_type = 'fuel' OR g.branch = 'warfare')
    AND private.ship_sellable_good_quantity(v_ship.id, g.code) > 0;$old$;
  v_new := $new$
  WHERE g.sales_channel = 'workshop'
    AND v_planet.vocation <> 'neutral'
    AND g.branch <> v_planet.vocation
    AND NOT (
      g.branch = ANY(COALESCE(v_planet.secondary_vocations, ARRAY[]::text[]))
    )
    AND private.ship_sellable_good_quantity(v_ship.id, g.code) > 0;$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop NPC buy catalog filter not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.buy_workshop_good(text,integer)'::regprocedure);
  v_old := $old$  modifier numeric(4,2);$old$;
  v_new := $new$  modifier numeric(4,2);
  pricing record;$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop purchase pricing declaration not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := $old$
  modifier := CASE
    WHEN p.vocation = g.branch THEN 0.70
    WHEN p.secondary_vocations[1] = g.branch THEN 0.85
    WHEN p.secondary_vocations[2] = g.branch THEN 0.90
    ELSE 1.00
  END;

  unit_price := round(g.reference_price_credits * modifier * 1.10)::bigint;
  total := unit_price * p_quantity;
  base_total := round(g.reference_price_credits * modifier)::bigint * p_quantity;
  spread := greatest(0, total - base_total);$old$;
  v_new := $new$
  IF p.vocation = 'neutral' THEN
    IF g.functional_type <> 'fuel' THEN
      RAISE EXCEPTION 'GOOD_NOT_SOLD_AT_THIS_PLANET' USING ERRCODE = '55000';
    END IF;
  ELSIF g.functional_type <> 'fuel'
    AND NOT (
      g.branch = p.vocation
      OR g.branch = ANY(COALESCE(p.secondary_vocations, ARRAY[]::text[]))
    )
  THEN
    RAISE EXCEPTION 'GOOD_NOT_SOLD_AT_THIS_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT * INTO pricing
  FROM private.calculate_market_prices(
    g.reference_price_credits,
    g.branch,
    p.vocation,
    p.secondary_vocations,
    NULL
  );
  modifier := pricing.vocation_modifier;
  unit_price := pricing.npc_sell_to_player_price_credits;
  total := unit_price * p_quantity;
  base_total := pricing.adjusted_reference_price_credits * p_quantity;
  spread := greatest(0, total - base_total);$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop purchase price block not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.sell_workshop_good(text,integer)'::regprocedure);
  v_old := $old$  modifier numeric(4,2);$old$;
  v_new := $new$  modifier numeric(4,2);
  pricing record;$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop sale pricing declaration not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := $old$
  WHERE code = p_good_code
    AND sales_channel = 'workshop'
    AND (functional_type = 'fuel' OR branch = 'warfare');$old$;
  v_new := $new$
  WHERE code = p_good_code
    AND sales_channel = 'workshop';$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop sale good lookup filter not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := $old$
  inventory_quantity := private.ship_sellable_good_quantity(s.id, g.code);$old$;
  v_new := $new$
  IF p.vocation = 'neutral' THEN
    RAISE EXCEPTION 'NPC_DOES_NOT_BUY_AT_NEUTRAL_PLANET' USING ERRCODE = '55000';
  END IF;

  IF g.branch = p.vocation
    OR g.branch = ANY(COALESCE(p.secondary_vocations, ARRAY[]::text[]))
  THEN
    RAISE EXCEPTION 'GOOD_NOT_BOUGHT_AT_THIS_PLANET' USING ERRCODE = '55000';
  END IF;

  SELECT * INTO pricing
  FROM private.calculate_market_prices(
    g.reference_price_credits,
    g.branch,
    p.vocation,
    p.secondary_vocations,
    NULL
  );
  modifier := pricing.vocation_modifier;
  unit_price := pricing.npc_buy_from_player_price_credits;

  inventory_quantity := private.ship_sellable_good_quantity(s.id, g.code);$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop sale eligibility guard insertion point not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  v_old := $old$
  modifier := CASE
    WHEN p.vocation = g.branch THEN 0.70
    WHEN p.secondary_vocations[1] = g.branch THEN 0.85
    WHEN p.secondary_vocations[2] = g.branch THEN 0.90
    ELSE 1.00
  END;

  unit_price := round(g.reference_price_credits * modifier * 0.90)::bigint;
  total := unit_price * p_quantity;$old$;
  v_new := $new$
  total := unit_price * p_quantity;$new$;
  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Workshop sale price block not found';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END;
$migration$;
