CREATE OR REPLACE FUNCTION private.seed_default_ship_modules()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  INSERT INTO public.ship_modules (ship_id, module_code)
  VALUES
    (NEW.id, 'cabin_basic'),
    (NEW.id, 'engine_basic'),
    (NEW.id, 'room_basic'),
    (NEW.id, 'bathroom_basic'),
    (NEW.id, 'cleaning_basic'),
    (NEW.id, 'vending_basic'),
    (NEW.id, 'water_tank_basic'),
    (NEW.id, 'cargo_bay_basic');

  RETURN NEW;
END;
$function$;

DELETE FROM public.ship_module_inventory
WHERE module_code = 'seats_basic';

DELETE FROM public.ship_modules
WHERE module_code = 'seats_basic';

DELETE FROM public.ship_module_catalog
WHERE module_code = 'seats_basic';
