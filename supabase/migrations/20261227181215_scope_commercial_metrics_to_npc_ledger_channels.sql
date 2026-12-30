-- Migration 20261227181215: keep NPC commercial metrics scoped to NPC flows and remove unused index.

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
        FROM private.system_credit_supply_ledger AS l
        WHERE l.channel IN ('market','workshop')
          AND l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
      ), 0),
    'npc_credits_destroyed_credits',
      COALESCE((
        SELECT sum(l.credits_destroyed)
        FROM private.system_credit_supply_ledger AS l
        WHERE l.channel IN ('market','workshop')
          AND l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
      ), 0),
    'npc_legacy_unreconciled_sales_count',
      COALESCE((
        SELECT count(*)
        FROM private.system_credit_supply_ledger AS l
        WHERE l.channel IN ('market','workshop')
          AND l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
          AND l.event_type = 'npc_sale_to_player_unreconciled'
      ), 0),
    'npc_legacy_unreconciled_destroyed_min_credits',
      COALESCE((
        SELECT sum((l.metadata->>'destroyed_min_credits')::bigint)
        FROM private.system_credit_supply_ledger AS l
        WHERE l.channel IN ('market','workshop')
          AND l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
          AND l.event_type = 'npc_sale_to_player_unreconciled'
      ), 0),
    'npc_legacy_unreconciled_destroyed_max_credits',
      COALESCE((
        SELECT sum((l.metadata->>'destroyed_max_credits')::bigint)
        FROM private.system_credit_supply_ledger AS l
        WHERE l.channel IN ('market','workshop')
          AND l.system_x = v_context.system_x
          AND l.system_y = v_context.system_y
          AND l.system_z = v_context.system_z
          AND l.event_type = 'npc_sale_to_player_unreconciled'
      ), 0)
  );
END;
$function$


DROP INDEX IF EXISTS private.system_credit_supply_ledger_system_time_idx;
