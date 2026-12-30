CREATE OR REPLACE FUNCTION private.broadcast_ship_inventory_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_ship_id uuid;
BEGIN
  v_ship_id := CASE
    WHEN TG_OP = 'DELETE' THEN OLD.ship_id
    ELSE NEW.ship_id
  END;

  IF v_ship_id IS NOT NULL THEN
    PERFORM realtime.broadcast_changes(
      'ship-loadout:' || v_ship_id::text,
      TG_OP,
      TG_OP,
      TG_TABLE_NAME,
      TG_TABLE_SCHEMA,
      NEW,
      OLD,
      'ROW'
    );
  END IF;

  RETURN NULL;
END;
$function$;

REVOKE ALL ON FUNCTION private.broadcast_ship_inventory_change()
FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS broadcast_ship_inventory_change
ON public.ship_inventory;

CREATE TRIGGER broadcast_ship_inventory_change
AFTER INSERT OR UPDATE OR DELETE
ON public.ship_inventory
FOR EACH ROW
EXECUTE FUNCTION private.broadcast_ship_inventory_change();
