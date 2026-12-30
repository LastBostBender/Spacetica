CREATE POLICY "Players can receive their own ship loadout broadcasts"
ON realtime.messages
FOR SELECT
TO authenticated
USING (
  split_part(realtime.topic(), ':', 1) = 'ship-loadout'
  AND EXISTS (
    SELECT 1
    FROM public.ships AS s
    WHERE s.id::text = split_part(realtime.topic(), ':', 2)
      AND s.player_id = (SELECT auth.uid())
  )
);

CREATE OR REPLACE FUNCTION private.broadcast_ship_liquid_tank_contents_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_module_id uuid;
  v_ship_id uuid;
BEGIN
  v_module_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.ship_module_id ELSE NEW.ship_module_id END;

  SELECT m.ship_id
  INTO v_ship_id
  FROM public.ship_modules AS m
  WHERE m.id = v_module_id;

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

REVOKE ALL ON FUNCTION private.broadcast_ship_liquid_tank_contents_change() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS broadcast_ship_liquid_tank_contents_change
ON private.ship_liquid_tank_contents;

CREATE TRIGGER broadcast_ship_liquid_tank_contents_change
AFTER INSERT OR UPDATE OR DELETE
ON private.ship_liquid_tank_contents
FOR EACH ROW
EXECUTE FUNCTION private.broadcast_ship_liquid_tank_contents_change();