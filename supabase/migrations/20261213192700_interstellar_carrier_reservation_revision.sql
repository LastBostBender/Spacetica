ALTER TABLE public.interstellar_carriers
  ADD COLUMN reservation_revision bigint NOT NULL DEFAULT 0
  CHECK (reservation_revision >= 0);

CREATE OR REPLACE FUNCTION private.bump_interstellar_carrier_reservation_revision()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF TG_OP = 'DELETE' THEN
    UPDATE public.interstellar_carriers AS c
    SET reservation_revision = c.reservation_revision + 1
    WHERE c.id = OLD.carrier_id;
    RETURN OLD;
  END IF;

  UPDATE public.interstellar_carriers AS c
  SET reservation_revision = c.reservation_revision + 1
  WHERE c.id = NEW.carrier_id;

  IF TG_OP = 'UPDATE'
     AND OLD.carrier_id IS DISTINCT FROM NEW.carrier_id THEN
    UPDATE public.interstellar_carriers AS c
    SET reservation_revision = c.reservation_revision + 1
    WHERE c.id = OLD.carrier_id;
  END IF;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER interstellar_reservation_bump_carrier_revision
  AFTER INSERT OR UPDATE OR DELETE
  ON public.interstellar_carrier_reservations
  FOR EACH ROW
  EXECUTE FUNCTION private.bump_interstellar_carrier_reservation_revision();

REVOKE ALL ON FUNCTION private.bump_interstellar_carrier_reservation_revision()
  FROM PUBLIC, anon, authenticated;
