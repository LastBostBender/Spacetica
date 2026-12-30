CREATE TABLE private.market_pricing_parameters (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  npc_buy_from_player_multiplier numeric(8,4) NOT NULL DEFAULT 0.9000
    CHECK (npc_buy_from_player_multiplier >= 0 AND npc_buy_from_player_multiplier <= 10),
  npc_sell_to_player_multiplier numeric(8,4) NOT NULL DEFAULT 1.1000
    CHECK (npc_sell_to_player_multiplier >= 0 AND npc_sell_to_player_multiplier <= 10),
  primary_vocation_modifier numeric(8,4) NOT NULL DEFAULT 0.7000
    CHECK (primary_vocation_modifier >= 0 AND primary_vocation_modifier <= 10),
  secondary_vocation_modifier numeric(8,4) NOT NULL DEFAULT 0.8500
    CHECK (secondary_vocation_modifier >= 0 AND secondary_vocation_modifier <= 10),
  tertiary_vocation_modifier numeric(8,4) NOT NULL DEFAULT 0.9000
    CHECK (tertiary_vocation_modifier >= 0 AND tertiary_vocation_modifier <= 10),
  unrelated_vocation_modifier numeric(8,4) NOT NULL DEFAULT 1.0000
    CHECK (unrelated_vocation_modifier >= 0 AND unrelated_vocation_modifier <= 10),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

INSERT INTO private.market_pricing_parameters (singleton)
VALUES (true)
ON CONFLICT (singleton) DO NOTHING;

REVOKE ALL ON TABLE private.market_pricing_parameters FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.calculate_market_prices(
  p_catalog_reference_price_credits bigint,
  p_good_branch text,
  p_primary_vocation text,
  p_secondary_vocations text[],
  p_p2p_reference_price_credits bigint DEFAULT NULL
)
RETURNS TABLE (
  reference_price_credits bigint,
  price_reference_source text,
  vocation_modifier numeric,
  adjusted_reference_price_credits bigint,
  npc_buy_from_player_price_credits bigint,
  npc_sell_to_player_price_credits bigint
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT
    resolved.reference_price,
    CASE WHEN p_p2p_reference_price_credits > 0 THEN 'p2p' ELSE 'catalog_fallback' END,
    vocation.modifier,
    round(resolved.reference_price::numeric * vocation.modifier)::bigint,
    round(resolved.reference_price::numeric * vocation.modifier * config.npc_buy_from_player_multiplier)::bigint,
    round(resolved.reference_price::numeric * vocation.modifier * config.npc_sell_to_player_multiplier)::bigint
  FROM private.market_pricing_parameters AS config
  CROSS JOIN LATERAL (
    SELECT CASE
      WHEN p_p2p_reference_price_credits > 0 THEN p_p2p_reference_price_credits
      ELSE p_catalog_reference_price_credits
    END::bigint AS reference_price
  ) AS resolved
  CROSS JOIN LATERAL (
    SELECT CASE
      WHEN p_primary_vocation = p_good_branch THEN config.primary_vocation_modifier
      WHEN p_secondary_vocations[1] = p_good_branch THEN config.secondary_vocation_modifier
      WHEN p_secondary_vocations[2] = p_good_branch THEN config.tertiary_vocation_modifier
      ELSE config.unrelated_vocation_modifier
    END AS modifier
  ) AS vocation
  WHERE config.singleton = true;
$function$;

REVOKE ALL ON FUNCTION private.calculate_market_prices(bigint,text,text,text[],bigint)
  FROM PUBLIC, anon, authenticated;

DO $migration$
DECLARE
  v_definition text;
  v_original text;
  v_replacement text;
BEGIN
  v_definition := pg_get_functiondef('private.get_planet_market()'::regprocedure);

  v_original := $old$
        'reference_price_credits', g.reference_price_credits,
        'vocation_modifier', price_data.modifier,
        'buy_price_credits', round(g.reference_price_credits * price_data.modifier * 1.10)::bigint,
        'sell_price_credits', round(g.reference_price_credits * price_data.modifier * 0.90)::bigint,$old$;
  v_replacement := $new$
        'reference_price_credits', price_data.reference_price_credits,
        'catalog_reference_price_credits', g.reference_price_credits,
        'price_reference_source', price_data.price_reference_source,
        'vocation_modifier', price_data.vocation_modifier,
        'buy_price_credits', price_data.npc_sell_to_player_price_credits,
        'sell_price_credits', price_data.npc_buy_from_player_price_credits,$new$;
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Market pricing migration could not locate read-model price fields';
  END IF;
  v_definition := replace(v_definition, v_original, v_replacement);

  v_original := $old$
  CROSS JOIN LATERAL (
    SELECT CASE
      WHEN v_planet.vocation = g.branch THEN 0.70::numeric
      WHEN v_planet.secondary_vocations[1] = g.branch THEN 0.85::numeric
      WHEN v_planet.secondary_vocations[2] = g.branch THEN 0.90::numeric
      ELSE 1.00::numeric
    END AS modifier
  ) AS price_data$old$;
  v_replacement := $new$
  CROSS JOIN LATERAL private.calculate_market_prices(
    g.reference_price_credits,
    g.branch,
    v_planet.vocation,
    v_planet.secondary_vocations,
    NULL
  ) AS price_data$new$;
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Market pricing migration could not locate read-model vocation calculation';
  END IF;
  v_definition := replace(v_definition, v_original, v_replacement);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.buy_market_good(text,integer)'::regprocedure);
  v_original := '  modifier numeric(4,2);' || chr(10) || '  unit_price bigint;';
  v_replacement := '  modifier numeric(4,2);' || chr(10) || '  pricing record;' || chr(10) || '  unit_price bigint;';
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Market pricing migration could not locate buy RPC declarations';
  END IF;
  v_definition := replace(v_definition, v_original, v_replacement);

  v_original := $old$
  SELECT * INTO g
  FROM public.goods
  WHERE code = p_good_code
    AND sales_channel = 'market';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_SOLD_AT_WORKSHOP' USING ERRCODE = '22023';
  END IF;$old$;
  v_replacement := $new$
  SELECT * INTO g
  FROM public.goods
  WHERE code = p_good_code
    AND sales_channel = 'market'
    AND market_buyable;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'GOOD_NOT_BUYABLE_AT_MARKET' USING ERRCODE = '22023';
  END IF;$new$;
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Market pricing migration could not locate buy RPC catalog guard';
  END IF;
  v_definition := replace(v_definition, v_original, v_replacement);

  v_original := $old$
  modifier := CASE
    WHEN p.vocation = g.branch THEN 0.70
    WHEN p.secondary_vocations[1] = g.branch THEN 0.85
    WHEN p.secondary_vocations[2] = g.branch THEN 0.90
    ELSE 1.00
  END;

  unit_price := round(g.reference_price_credits * modifier * 1.10)::bigint;
  total := unit_price * p_quantity;
  base_total := round(g.reference_price_credits * modifier)::bigint * p_quantity;$old$;
  v_replacement := $new$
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
  base_total := pricing.adjusted_reference_price_credits * p_quantity;$new$;
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Market pricing migration could not locate buy RPC price calculation';
  END IF;
  v_definition := replace(v_definition, v_original, v_replacement);
  EXECUTE v_definition;

  v_definition := pg_get_functiondef('private.sell_market_good(text,integer)'::regprocedure);
  v_original := '  modifier numeric(4,2);' || chr(10) || '  unit_price bigint;';
  v_replacement := '  modifier numeric(4,2);' || chr(10) || '  pricing record;' || chr(10) || '  unit_price bigint;';
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Market pricing migration could not locate sell RPC declarations';
  END IF;
  v_definition := replace(v_definition, v_original, v_replacement);

  v_original := $old$
  modifier := CASE
    WHEN p.vocation = g.branch THEN 0.70
    WHEN p.secondary_vocations[1] = g.branch THEN 0.85
    WHEN p.secondary_vocations[2] = g.branch THEN 0.90
    ELSE 1.00
  END;
  unit_price := round(g.reference_price_credits * modifier * 0.90)::bigint;
  total := unit_price * p_quantity;$old$;
  v_replacement := $new$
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
  total := unit_price * p_quantity;$new$;
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Market pricing migration could not locate sell RPC price calculation';
  END IF;
  v_definition := replace(v_definition, v_original, v_replacement);
  EXECUTE v_definition;
END;
$migration$;
