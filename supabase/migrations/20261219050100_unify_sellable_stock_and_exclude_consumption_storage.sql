
COMMENT ON FUNCTION private.ship_sellable_good_quantity(uuid, text) IS
'Returns only stock that remains commercially sellable: general ship inventory plus contents of compatible reserve liquid tanks. It deliberately excludes active consumption stores held in ships.fuel (engine), ships.food (provisions), and ships.water (water reservoir). Transferring a good into an operational consumption store removes it from inventory; the operational resource quantity must never be treated as sellable stock.';

COMMENT ON FUNCTION private.remove_ship_liquid_stock(uuid, text, numeric) IS
'Removes sellable stock only from liquid reserve tanks and general ship inventory. It never withdraws fuel from the engine or food/water from active consumption stores. For non-liquid goods, removal falls through to general inventory only.';

DO $sales$
DECLARE
  v_signature text;
  v_definition text;
  v_updated text;
  v_signatures text[] := ARRAY[
    'private.sell_market_good(text,integer)',
    'private.sell_workshop_good(text,integer)'
  ];
  v_old_stock text := $old$
  v_is_liquid := g.physical_state = 'liquid' AND g.quantity_unit = 'L';
  IF v_is_liquid THEN
    inventory_quantity := private.ship_sellable_good_quantity(s.id, g.code);
  ELSE
    SELECT quantity INTO inventory_quantity FROM public.ship_inventory
    WHERE ship_id = s.id AND good_code = g.code FOR UPDATE;
  END IF;
$old$;
  v_new_stock text := $new$
  inventory_quantity := private.ship_sellable_good_quantity(s.id, g.code);
$new$;
  v_old_cargo text := '  removed_cargo := g.cargo_volume_m3 * p_quantity;';
  v_new_cargo text := $new$
  removed_cargo := CASE
    WHEN g.physical_state = 'liquid' AND g.quantity_unit = 'L' THEN 0
    ELSE g.cargo_volume_m3 * p_quantity
  END;
$new$;
  v_old_remove text := $old$
  IF v_is_liquid THEN
    PERFORM private.remove_ship_liquid_stock(s.id, g.code, p_quantity);
  ELSIF inventory_quantity = p_quantity THEN
    DELETE FROM public.ship_inventory WHERE ship_id = s.id AND good_code = g.code;
  ELSE
    UPDATE public.ship_inventory SET quantity = quantity - p_quantity, updated_at = clock_timestamp()
    WHERE ship_id = s.id AND good_code = g.code;
  END IF;
$old$;
  v_new_remove text := $new$
  PERFORM private.remove_ship_liquid_stock(s.id, g.code, p_quantity);
$new$;
BEGIN
  FOREACH v_signature IN ARRAY v_signatures LOOP
    v_definition := pg_get_functiondef(v_signature::regprocedure);

    v_updated := replace(v_definition, v_old_stock, v_new_stock);
    IF v_updated = v_definition THEN
      RAISE EXCEPTION 'SELLABLE_STOCK_CHECK_PATCH_NOT_FOUND: %', v_signature;
    END IF;

    v_definition := v_updated;
    v_updated := replace(v_definition, v_old_cargo, v_new_cargo);
    IF v_updated = v_definition THEN
      RAISE EXCEPTION 'SELLABLE_CARGO_ACCOUNTING_PATCH_NOT_FOUND: %', v_signature;
    END IF;

    v_definition := v_updated;
    v_updated := replace(v_definition, v_old_remove, v_new_remove);
    IF v_updated = v_definition THEN
      RAISE EXCEPTION 'SELLABLE_STOCK_REMOVAL_PATCH_NOT_FOUND: %', v_signature;
    END IF;

    EXECUTE v_updated;
  END LOOP;
END;
$sales$;
