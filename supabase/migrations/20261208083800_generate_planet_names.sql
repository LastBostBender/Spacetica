-- Assign a permanent, playful procedural name to every planet.
-- Names are unique globally and deterministic for this immutable universe.
ALTER TABLE public.planets
  ADD COLUMN name text;

WITH ranked_planets AS (
  SELECT
    p.system_x,
    p.system_y,
    p.system_z,
    p.planet_number,
    (
      row_number() OVER (
        ORDER BY
          md5(
            concat_ws(
              ':',
              'SPACETICA-PLANET-NAME-SEED-V1',
              p.system_x::text,
              p.system_y::text,
              p.system_z::text,
              p.planet_number::text
            )
          ),
          p.system_x,
          p.system_y,
          p.system_z,
          p.planet_number
      ) - 1
    )::bigint AS name_ordinal
  FROM public.planets AS p
),
name_fragments AS (
  SELECT
    ARRAY[
      'Bli', 'Zor', 'Nub', 'Kra', 'Vel', 'Mim',
      'Pra', 'Tib', 'Orv', 'Gru', 'Plu', 'Quo',
      'Wom', 'Sni', 'Flu', 'Glo', 'Cra', 'Yub',
      'Dru', 'Vra', 'Chu', 'Nab', 'Fro', 'Giz'
    ]::text[] AS prefixes,
    ARRAY[
      'ma', 'me', 'mi', 'mo', 'mu', 'va',
      've', 'vi', 'vo', 'vu', 'ba', 'be',
      'bi', 'bo', 'bu', 'ra', 're', 'ri',
      'ro', 'ru', 'la', 'le', 'li', 'lo'
    ]::text[] AS middles,
    ARRAY[
      'ora', 'vex', 'lia', 'zum', 'rix', 'bor',
      'xil', 'bul', 'ant', 'mel', 'dox', 'nix',
      'bop', 'flu', 'zor', 'wik', 'puf', 'muk',
      'wum', 'glo', 'tuk', 'lop', 'som', 'bix'
    ]::text[] AS suffixes
),
assigned_names AS (
  SELECT
    ranked.system_x,
    ranked.system_y,
    ranked.system_z,
    ranked.planet_number,
    (
      ranked.name_ordinal * 7919 % 13824
    )::integer AS name_code
  FROM ranked_planets AS ranked
),
generated_names AS (
  SELECT
    assigned.system_x,
    assigned.system_y,
    assigned.system_z,
    assigned.planet_number,
    fragments.prefixes[(assigned.name_code % 24) + 1]
      || fragments.middles[((assigned.name_code / 24) % 24) + 1]
      || fragments.suffixes[(assigned.name_code / 576) + 1] AS name
  FROM assigned_names AS assigned
  CROSS JOIN name_fragments AS fragments
)
UPDATE public.planets AS planet
SET name = generated.name
FROM generated_names AS generated
WHERE planet.system_x = generated.system_x
  AND planet.system_y = generated.system_y
  AND planet.system_z = generated.system_z
  AND planet.planet_number = generated.planet_number;

ALTER TABLE public.planets
  ALTER COLUMN name SET NOT NULL,
  ADD CONSTRAINT planets_name_nonempty
    CHECK (btrim(name) <> '');

CREATE UNIQUE INDEX planets_name_unique_idx
  ON public.planets (lower(name));

COMMENT ON COLUMN public.planets.name IS
  'Permanent procedural display name. The ordinal planet_number remains an internal orbital key and ordering value.';
