DO $migration$
DECLARE
  v_current_price bigint;
BEGIN
  SELECT reference_price_credits
  INTO v_current_price
  FROM public.goods
  WHERE code = 'petreoro'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PETREORO_CATALOG_ENTRY_NOT_FOUND';
  END IF;

  IF v_current_price <> 12000 THEN
    RAISE EXCEPTION 'UNEXPECTED_PETREORO_BASE_PRICE: expected 12000, found %', v_current_price;
  END IF;

  UPDATE public.goods
  SET reference_price_credits = 7200
  WHERE code = 'petreoro';
END;
$migration$;
