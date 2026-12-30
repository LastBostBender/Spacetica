-- Legacy modules without a recorded transaction are valued at the current
-- catalog reference price. Snapshot that value now so future catalog changes
-- do not retroactively alter an existing ship's rescue reward.
UPDATE public.ship_modules AS installed
SET acquisition_price_credits = catalog.reference_price_credits
FROM public.ship_module_catalog AS catalog
WHERE catalog.module_code = installed.module_code
  AND installed.acquisition_price_credits IS NULL;

-- Apply the same rule to packaged modules so their value survives installation.
UPDATE public.ship_module_inventory AS packaged
SET acquisition_price_credits = catalog.reference_price_credits
FROM public.ship_module_catalog AS catalog
WHERE catalog.module_code = packaged.module_code
  AND packaged.acquisition_price_credits IS NULL;

CREATE OR REPLACE FUNCTION private.prepare_ship_rescue_reward()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_installed_value numeric := 0;
BEGIN
  IF NEW.status <> 'available' THEN
    RETURN NEW;
  END IF;

  SELECT COALESCE(SUM(
    COALESCE(installed.acquisition_price_credits, catalog.reference_price_credits, 0)
    + COALESCE(installed.upgrade_acquisition_price_credits, 0)
  ), 0)
  INTO v_installed_value
  FROM public.ship_modules AS installed
  LEFT JOIN public.ship_module_catalog AS catalog
    ON catalog.module_code = installed.module_code
  WHERE installed.ship_id = NEW.ship_id;

  NEW.reward_credits := round(v_installed_value * 0.30)::bigint;
  NEW.reward_reserved_credits := 0;
  NEW.status := 'pending_funding';
  RETURN NEW;
END;
$function$;
