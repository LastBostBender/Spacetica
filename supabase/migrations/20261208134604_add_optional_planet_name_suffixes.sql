-- Add optional numeric or base-36 suffixes to a subset of permanent planet names.
-- The update is deterministic and idempotent; names without a suffix remain unchanged.

WITH planet_suffixes AS (
  SELECT
    p.system_x,
    p.system_y,
    p.system_z,
    p.planet_number,
    md5(
      'SPACETICA-UNIVERSE-SEED-V1:PLANET-SUFFIX:' ||
      p.system_x || ':' || p.system_y || ':' || p.system_z || ':' || p.planet_number
    ) AS h
  FROM public.planets AS p
)
UPDATE public.planets AS p
SET name = p.name ||
  CASE
    WHEN get_byte(decode(s.h, 'hex'), 12) % 100 < 25 THEN
      '-' || ((get_byte(decode(s.h, 'hex'), 13) * 256 + get_byte(decode(s.h, 'hex'), 14)) % 1000)::text
    WHEN get_byte(decode(s.h, 'hex'), 12) % 100 < 45 THEN
      '-' ||
      (ARRAY['0','1','2','3','4','5','6','7','8','9','A','B','C','D','E','F','G','H','I','J','K','L','M','N','O','P','Q','R','S','T','U','V','W','X','Y','Z']::text[])[1 + get_byte(decode(s.h, 'hex'), 13) % 36] ||
      (ARRAY['0','1','2','3','4','5','6','7','8','9','A','B','C','D','E','F','G','H','I','J','K','L','M','N','O','P','Q','R','S','T','U','V','W','X','Y','Z']::text[])[1 + get_byte(decode(s.h, 'hex'), 14) % 36] ||
      (ARRAY['0','1','2','3','4','5','6','7','8','9','A','B','C','D','E','F','G','H','I','J','K','L','M','N','O','P','Q','R','S','T','U','V','W','X','Y','Z']::text[])[1 + get_byte(decode(s.h, 'hex'), 15) % 36]
    ELSE ''
  END
FROM planet_suffixes AS s
WHERE p.system_x = s.system_x
  AND p.system_y = s.system_y
  AND p.system_z = s.system_z
  AND p.planet_number = s.planet_number
  AND position('-' in p.name) = 0
  AND get_byte(decode(s.h, 'hex'), 12) % 100 < 45;
