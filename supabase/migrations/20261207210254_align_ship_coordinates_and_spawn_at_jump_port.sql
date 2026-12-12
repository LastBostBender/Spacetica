-- Align ship location field names with the universe coordinate model.
ALTER TABLE public.ships
  RENAME COLUMN system_x TO x;
ALTER TABLE public.ships
  RENAME COLUMN system_y TO y;
ALTER TABLE public.ships
  RENAME COLUMN system_z TO z;

COMMENT ON COLUMN public.ships.x IS
  'Current solar-system X coordinate on the persistent universe grid.';
COMMENT ON COLUMN public.ships.y IS
  'Current solar-system Y coordinate on the persistent universe grid.';
COMMENT ON COLUMN public.ships.z IS
  'Current solar-system Z coordinate on the persistent universe grid.';

-- Every ship created through create_ship starts at the central system's
-- actual jump-port planet. The client cannot choose or override this location.
CREATE OR REPLACE FUNCTION public.set_ship_initial_location()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  NEW.x := 0;
  NEW.y := 0;
  NEW.z := 0;

  SELECT s.jump_port_planet
  INTO NEW.planet_number
  FROM public.systems AS s
  WHERE s.x = 0 AND s.y = 0 AND s.z = 0;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CENTRAL_SYSTEM_NOT_CONFIGURED'
      USING ERRCODE = '23503';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.set_ship_initial_location()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER ships_set_initial_location
  BEFORE INSERT ON public.ships
  FOR EACH ROW
  EXECUTE FUNCTION public.set_ship_initial_location();

COMMENT ON FUNCTION public.create_ship(text) IS
  'Creates the authenticated player ship. A BEFORE INSERT trigger assigns the central system jump-port location.';
