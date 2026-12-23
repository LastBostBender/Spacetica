-- Reconstruct historical NPC transfers exactly where the recorded unit price
-- uniquely determines the historical adjusted base price. Keep ambiguous rows explicit.

ALTER TABLE private.npc_credit_supply_ledger
  DROP CONSTRAINT npc_credit_supply_ledger_event_type_check;

ALTER TABLE private.npc_credit_supply_ledger
  ADD CONSTRAINT npc_credit_supply_ledger_event_type_check CHECK (
    event_type IN (
      'treasury_initialization',
      'npc_sale_to_player',
      'npc_purchase_from_player',
      'npc_sale_to_player_unreconciled'
    )
  );

WITH candidates AS (
  SELECT
    round(reference_price::numeric * modifier)::bigint AS base_unit,
    round(reference_price::numeric * modifier * 1.10)::bigint AS unit_price
  FROM generate_series(1, 100000) AS reference_price
  CROSS JOIN (
    VALUES
      (0.70::numeric),
      (0.85::numeric),
      (0.90::numeric),
      (1.00::numeric)
  ) AS vocation(modifier)
),
candidate_sets AS (
  SELECT
    unit_price,
    array_agg(DISTINCT base_unit ORDER BY base_unit) AS possible_base_units
  FROM candidates
  GROUP BY unit_price
),
historical_market AS (
  SELECT
    m.*,
    g.sales_channel,
    s.player_id,
    cs.possible_base_units,
    cardinality(cs.possible_base_units) AS candidate_count
  FROM public.market_transactions AS m
  JOIN public.goods AS g ON g.code = m.good_code
  JOIN public.ships AS s ON s.id = m.ship_id
  LEFT JOIN candidate_sets AS cs ON cs.unit_price = m.unit_price_credits
)
INSERT INTO private.npc_credit_supply_ledger (
  system_x, system_y, system_z, event_type, channel,
  market_transaction_id, player_id, ship_id, good_code,
  quantity, gross_credits, treasury_delta_credits, player_delta_credits,
  credits_created, credits_destroyed, occurred_at, metadata
)
SELECT
  m.system_x,
  m.system_y,
  m.system_z,
  CASE
    WHEN m.side = 'sell' THEN 'npc_purchase_from_player'
    WHEN m.candidate_count = 1 THEN 'npc_sale_to_player'
    ELSE 'npc_sale_to_player_unreconciled'
  END,
  m.sales_channel,
  m.id,
  m.player_id,
  m.ship_id,
  m.good_code,
  m.quantity,
  m.total_credits,
  CASE
    WHEN m.side = 'sell' THEN -m.total_credits
    WHEN m.candidate_count = 1 THEN
      greatest(0, m.total_credits - m.possible_base_units[1] * m.quantity)
    ELSE 0
  END,
  CASE
    WHEN m.side = 'sell' THEN m.total_credits
    WHEN m.candidate_count = 1 THEN -m.total_credits
    ELSE 0
  END,
  0,
  CASE
    WHEN m.side = 'buy' AND m.candidate_count = 1 THEN
      m.total_credits
        - greatest(0, m.total_credits - m.possible_base_units[1] * m.quantity)
    ELSE 0
  END,
  m.created_at,
  CASE
    WHEN m.side = 'sell' THEN jsonb_build_object(
      'audit_status', 'reconstructed_exact',
      'reconstruction_method', 'recorded_npc_purchase_price_is_exact_transfer',
      'unit_price_credits', m.unit_price_credits
    )
    WHEN m.candidate_count = 1 THEN jsonb_build_object(
      'audit_status', 'reconstructed_exact',
      'reconstruction_method', 'unique_base_price_from_recorded_unit_price_and_historic_1_10_multiplier',
      'unit_price_credits', m.unit_price_credits,
      'possible_base_unit_credits', m.possible_base_units,
      'adjusted_reference_total_credits', m.possible_base_units[1] * m.quantity,
      'treasury_spread_credits',
        greatest(0, m.total_credits - m.possible_base_units[1] * m.quantity)
    )
    ELSE jsonb_build_object(
      'audit_status', 'unreconciled',
      'reconstruction_method', 'recorded_unit_price_has_multiple_valid_base_prices',
      'unit_price_credits', m.unit_price_credits,
      'possible_base_unit_credits', COALESCE(m.possible_base_units, ARRAY[]::bigint[]),
      'destroyed_min_credits',
        CASE WHEN cardinality(m.possible_base_units) > 0 THEN
          m.total_credits
            - greatest(0, m.total_credits - m.possible_base_units[1] * m.quantity)
        ELSE NULL END,
      'destroyed_max_credits',
        CASE WHEN cardinality(m.possible_base_units) > 0 THEN
          m.total_credits
            - greatest(0, m.total_credits
              - m.possible_base_units[cardinality(m.possible_base_units)] * m.quantity)
        ELSE NULL END
    )
  END
FROM historical_market AS m
ON CONFLICT (market_transaction_id)
  WHERE market_transaction_id IS NOT NULL
DO NOTHING;

WITH candidates AS (
  SELECT
    round(reference_price::numeric * modifier)::bigint AS base_unit,
    round(reference_price::numeric * modifier * 1.10)::bigint AS unit_price
  FROM generate_series(1, 100000) AS reference_price
  CROSS JOIN (
    VALUES
      (0.70::numeric),
      (0.85::numeric),
      (0.90::numeric),
      (1.00::numeric)
  ) AS vocation(modifier)
),
candidate_sets AS (
  SELECT
    unit_price,
    array_agg(DISTINCT base_unit ORDER BY base_unit) AS possible_base_units
  FROM candidates
  GROUP BY unit_price
),
historical_workshop AS (
  SELECT
    w.*,
    s.player_id,
    cs.possible_base_units,
    cardinality(cs.possible_base_units) AS candidate_count
  FROM public.workshop_transactions AS w
  JOIN public.ships AS s ON s.id = w.ship_id
  LEFT JOIN candidate_sets AS cs ON cs.unit_price = w.unit_price_credits
)
INSERT INTO private.npc_credit_supply_ledger (
  system_x, system_y, system_z, event_type, channel,
  workshop_transaction_id, player_id, ship_id, good_code,
  quantity, gross_credits, treasury_delta_credits, player_delta_credits,
  credits_created, credits_destroyed, occurred_at, metadata
)
SELECT
  w.system_x,
  w.system_y,
  w.system_z,
  CASE WHEN w.candidate_count = 1
    THEN 'npc_sale_to_player'
    ELSE 'npc_sale_to_player_unreconciled'
  END,
  'workshop',
  w.id,
  w.player_id,
  w.ship_id,
  w.good_code,
  w.quantity,
  w.total_credits,
  CASE WHEN w.candidate_count = 1 THEN
    greatest(0, w.total_credits - w.possible_base_units[1] * w.quantity)
    ELSE 0 END,
  CASE WHEN w.candidate_count = 1 THEN -w.total_credits ELSE 0 END,
  0,
  CASE WHEN w.candidate_count = 1 THEN
    w.total_credits
      - greatest(0, w.total_credits - w.possible_base_units[1] * w.quantity)
    ELSE 0 END,
  w.created_at,
  CASE WHEN w.candidate_count = 1 THEN jsonb_build_object(
    'audit_status', 'reconstructed_exact',
    'reconstruction_method', 'unique_base_price_from_recorded_unit_price_and_historic_1_10_multiplier',
    'unit_price_credits', w.unit_price_credits,
    'possible_base_unit_credits', w.possible_base_units,
    'adjusted_reference_total_credits', w.possible_base_units[1] * w.quantity,
    'treasury_spread_credits',
      greatest(0, w.total_credits - w.possible_base_units[1] * w.quantity)
  ) ELSE jsonb_build_object(
    'audit_status', 'unreconciled',
    'reconstruction_method', 'recorded_unit_price_has_multiple_valid_base_prices',
    'unit_price_credits', w.unit_price_credits,
    'possible_base_unit_credits', COALESCE(w.possible_base_units, ARRAY[]::bigint[]),
    'destroyed_min_credits',
      CASE WHEN cardinality(w.possible_base_units) > 0 THEN
        w.total_credits
          - greatest(0, w.total_credits - w.possible_base_units[1] * w.quantity)
      ELSE NULL END,
    'destroyed_max_credits',
      CASE WHEN cardinality(w.possible_base_units) > 0 THEN
        w.total_credits
          - greatest(0, w.total_credits
            - w.possible_base_units[cardinality(w.possible_base_units)] * w.quantity)
      ELSE NULL END
  ) END
FROM historical_workshop AS w
ON CONFLICT (workshop_transaction_id)
  WHERE workshop_transaction_id IS NOT NULL
DO NOTHING;

CREATE OR REPLACE FUNCTION private.get_bank_commercial_metrics()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship_id uuid;
  v_context record;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.id INTO v_ship_id
  FROM public.ships AS s
  WHERE s.player_id = v_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_context
  FROM private.bank_context_system(v_ship_id);

  RETURN jsonb_build_object(
    'p2p_commission_income_credits',
      COALESCE((
        SELECT sum(f.commission_credits)
        FROM public.p2p_market_fills AS f
        WHERE f.system_x = v_context.system_x
          AND f.system_y = v_context.system_y
          AND f.system_z = v_context.system_z
      ), 0),
    'npc_credits_created_credits',
      COALESCE((
        SELECT sum(l.credits_created)
        FROM private.npc_credit_supply_ledger AS l
        WHERE l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
      ), 0),
    'npc_credits_destroyed_credits',
      COALESCE((
        SELECT sum(l.credits_destroyed)
        FROM private.npc_credit_supply_ledger AS l
        WHERE l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
      ), 0),
    'npc_legacy_unreconciled_sales_count',
      COALESCE((
        SELECT count(*)
        FROM private.npc_credit_supply_ledger AS l
        WHERE l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
          AND l.event_type = 'npc_sale_to_player_unreconciled'
      ), 0),
    'npc_legacy_unreconciled_destroyed_min_credits',
      COALESCE((
        SELECT sum((l.metadata->>'destroyed_min_credits')::bigint)
        FROM private.npc_credit_supply_ledger AS l
        WHERE l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
          AND l.event_type = 'npc_sale_to_player_unreconciled'
      ), 0),
    'npc_legacy_unreconciled_destroyed_max_credits',
      COALESCE((
        SELECT sum((l.metadata->>'destroyed_max_credits')::bigint)
        FROM private.npc_credit_supply_ledger AS l
        WHERE l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
          AND l.event_type = 'npc_sale_to_player_unreconciled'
      ), 0)
  );
END;
$function$;
