-- Rebalance suffix usage without changing any planet's phonetic root.
-- Approximately 60% remain plain, 25% receive numeric suffixes and 15% base-36 tags.

WITH planet_tags AS (
  SELECT
    p.system_x,
    p.system_y,
    p.system_z,
    p.planet_number,
    regexp_replace(p.name, '-[A-Z0-9]{1,3}$', '') AS name_root,
    md5(
      'SPACETICA-UNIVERSE-SEED-V1:PLANET-SUFFIX:' ||
      p.system_x || ':' || p.system_y || ':' || p.system_z || ':' || p.planet_number
    ) AS h
  FROM public.planets AS p
),
base36 AS (
  SELECT
    t.*,
    ARRAY['0','1','2','3','4','5','6','7','8','9','A','B','C','D','E','F','G','H','I','J','K','L','M','N','O','P','Q','R','S','T','U','V','W','X','Y','Z']::text[] AS digits
  FROM planet_tags AS t
)
UPDATE public.planets AS p
SET name = b.name_root ||
  CASE
    WHEN get_byte(decode(b.h, 'hex'), 12) < 64 THEN
      '-' || ((get_byte(decode(b.h, 'hex'), 13) * 256 + get_byte(decode(b.h, 'hex'), 14)) % 1000)::text
    WHEN get_byte(decode(b.h, 'hex'), 12) < 102 THEN
      '-' ||
      b.digits[1 + get_byte(decode(b.h, 'hex'), 13) % 36] ||
      b.digits[1 + get_byte(decode(b.h, 'hex'), 14) % 36] ||
      b.digits[1 + get_byte(decode(b.h, 'hex'), 15) % 36]
    ELSE ''
  END
FROM base36 AS b
WHERE p.system_x = b.system_x
  AND p.system_y = b.system_y
  AND p.system_z = b.system_z
  AND p.planet_number = b.planet_number;
