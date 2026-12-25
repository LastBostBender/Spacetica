-- Normalize the display names of all raw minerals and align copper ore with Spacetica's material vocabulary.
-- Stable good codes are intentionally unchanged to preserve inventory, probe, research, and recipe references.

UPDATE public.goods
SET name = 'mineral de ' || CASE
  WHEN code = 'copper_ore' THEN 'cobrelita'
  ELSE lower(regexp_replace(name, '^mineral de\\s+', '', 'i'))
END
WHERE mineral_rarity IS NOT NULL;

DO $verify$
DECLARE
  v_total integer;
  v_invalid integer;
  v_copper_name text;
BEGIN
  SELECT count(*), count(*) FILTER (
    WHERE name <> lower(name) OR name !~ '^mineral de .+'
  )
  INTO v_total, v_invalid
  FROM public.goods
  WHERE mineral_rarity IS NOT NULL;

  SELECT name INTO v_copper_name
  FROM public.goods
  WHERE code = 'copper_ore';

  IF v_total <> 66 OR v_invalid <> 0 OR v_copper_name <> 'mineral de cobrelita' THEN
    RAISE EXCEPTION 'MINERAL_NAME_NORMALIZATION_FAILED total=% invalid=% copper=%',
      v_total, v_invalid, v_copper_name;
  END IF;
END
$verify$;

NOTIFY pgrst,'reload schema';
