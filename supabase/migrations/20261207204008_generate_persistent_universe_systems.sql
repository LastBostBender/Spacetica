-- Persistent universe generation.
-- Fixed seed: SPACETICA-UNIVERSE-SEED-V1
-- The central system [A,A,A] is preserved from the initial universe definition.
-- All other systems are generated once from this seed and their integer coordinates.

ALTER TABLE public.systems
  ADD CONSTRAINT systems_name_key UNIQUE (name);

WITH lexicon AS (
  SELECT
    ARRAY['Aru','Bel','Cor','Dae','Eri','Fae','Gal','Hel','Ith','Jor','Kel','Lum','Myr','Ner','Oph','Pra','Qor','Rhy','Syl','Tir','Ulv','Vor','Wex','Zae']::text[] AS prefixes,
    ARRAY['a','e','i','o','u','ae','io','or','ur','el','an','ir']::text[] AS middles,
    ARRAY['on','ar','is','or','en','um','a','ia','os','eth','yr','ix','un','el','oth','eon']::text[] AS suffixes
),
coordinates AS (
  SELECT x, y, z
  FROM generate_series(-5, 5) AS gx(x)
  CROSS JOIN generate_series(-5, 5) AS gy(y)
  CROSS JOIN generate_series(-5, 5) AS gz(z)
  WHERE NOT (x = 0 AND y = 0 AND z = 0)
),
scored AS (
  SELECT
    c.*,
    md5('SPACETICA-UNIVERSE-SEED-V1:' || x || ':' || y || ':' || z) AS h
  FROM coordinates AS c
),
generated AS (
  SELECT
    x,
    y,
    z,
    CASE WHEN x = 0 THEN 'A' WHEN x > 0 THEN chr(65 + x) ELSE '-' || chr(65 + abs(x)) END || ',' ||
    CASE WHEN y = 0 THEN 'A' WHEN y > 0 THEN chr(65 + y) ELSE '-' || chr(65 + abs(y)) END || ',' ||
    CASE WHEN z = 0 THEN 'A' WHEN z > 0 THEN chr(65 + z) ELSE '-' || chr(65 + abs(z)) END AS coordinate_label,
    (7 + get_byte(decode(h, 'hex'), 0) % 7)::smallint AS planet_count,
    (3 + get_byte(decode(h, 'hex'), 1) % 3)::smallint AS jump_port_planet,
    prefixes[1 + get_byte(decode(h, 'hex'), 2) % cardinality(prefixes)] ||
    middles[1 + get_byte(decode(h, 'hex'), 3) % cardinality(middles)] ||
    suffixes[1 + get_byte(decode(h, 'hex'), 4) % cardinality(suffixes)] AS generated_root
  FROM scored
  CROSS JOIN lexicon
),
named AS (
  SELECT
    x,
    y,
    z,
    generated_root || ' [' || coordinate_label || ']' AS name,
    planet_count,
    jump_port_planet
  FROM generated
)
INSERT INTO public.systems (
  x,
  y,
  z,
  name,
  planet_count,
  jump_port_planet
)
SELECT
  x,
  y,
  z,
  name,
  planet_count,
  jump_port_planet
FROM named
ORDER BY x, y, z
ON CONFLICT (x, y, z) DO NOTHING;
