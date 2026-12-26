-- Keep the public bank overview invoker-safe while aggregating private system-wide metrics.
-- Trigger-only SECURITY DEFINER functions are not callable as public RPCs.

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
      ), 0)
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.get_bank_commercial_metrics() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.get_bank_commercial_metrics() TO authenticated;

REVOKE ALL ON FUNCTION private.record_npc_treasury_initialization() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.record_npc_market_credit_flow() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.record_npc_workshop_credit_flow() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.record_p2p_fill_financial_transactions() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_bank_overview()
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
  WITH overview AS (
    SELECT private.get_bank_overview() AS payload
  )
  SELECT
    (
      payload || jsonb_build_object(
        'current_bank',
        (payload->'current_bank') || private.get_bank_commercial_metrics()
      )
    ) || jsonb_build_object('server_time', pg_catalog.clock_timestamp())
  FROM overview;
$function$;
