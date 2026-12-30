-- Deterministic primary vocation for every planet.
-- Seed namespace follows the persistent universe seed.
-- One neutral jump-port per system; five distinct branches among non-port planets.
-- Additional non-port planets receive a deterministic branch from the same five.

ALTER TABLE public.planets
  ADD COLUMN IF NOT EXISTS vocation text;

WITH branch_catalog AS (
  SELECT ARRAY[
    'agriculture',
    'mining',
    'engineering',
    'science',
    'warfare'
  ]::text[] AS branches
),
ranked_non_port_planets AS (
  SELECT
    p.system_x,
    p.system_y,
    p.system_z,
    p.planet_number,
    row_number() OVER (
      PARTITION BY p.system_x, p.system_y, p.system_z
      ORDER BY
        md5(concat_ws(
          ':',
          'SPACETICA-UNIVERSE-SEED-V1:VOCATION-ORDER',
          p.system_x::text,
          p.system_y::text,
          p.system_z::text,
          p.planet_number::text
        )),
        p.planet_number
    ) AS vocation_rank,
    md5(concat_ws(
      ':',
      'SPACETICA-UNIVERSE-SEED-V1:VOCATION-EXTRA',
      p.system_x::text,
      p.system_y::text,
      p.system_z::text,
      p.planet_number::text
    )) AS extra_vocation_hash
  FROM public.planets AS p
  JOIN public.systems AS s
    ON s.x = p.system_x
   AND s.y = p.system_y
   AND s.z = p.system_z
  WHERE p.planet_number <> s.jump_port_planet
),
vocation_assignments AS (
  SELECT
    ranked.system_x,
    ranked.system_y,
    ranked.system_z,
    ranked.planet_number,
    CASE
      WHEN ranked.vocation_rank <= 5
        THEN catalog.branches[ranked.vocation_rank::integer]
      ELSE catalog.branches[
        1 + (
          get_byte(decode(ranked.extra_vocation_hash, 'hex'), 0)
          % cardinality(catalog.branches)
        )
      ]
    END AS vocation
  FROM ranked_non_port_planets AS ranked
  CROSS JOIN branch_catalog AS catalog

  UNION ALL

  SELECT
    p.system_x,
    p.system_y,
    p.system_z,
    p.planet_number,
    'neutral'::text AS vocation
  FROM public.planets AS p
  JOIN public.systems AS s
    ON s.x = p.system_x
   AND s.y = p.system_y
   AND s.z = p.system_z
  WHERE p.planet_number = s.jump_port_planet
)
UPDATE public.planets AS p
SET vocation = assignments.vocation
FROM vocation_assignments AS assignments
WHERE p.system_x = assignments.system_x
  AND p.system_y = assignments.system_y
  AND p.system_z = assignments.system_z
  AND p.planet_number = assignments.planet_number
  AND p.vocation IS DISTINCT FROM assignments.vocation;

DO $migration$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.planets'::regclass
      AND conname = 'planets_vocation_check'
  ) THEN
    ALTER TABLE public.planets
      ADD CONSTRAINT planets_vocation_check
      CHECK (vocation IN (
        'neutral',
        'agriculture',
        'mining',
        'engineering',
        'science',
        'warfare'
      ));
  END IF;
END;
$migration$;

ALTER TABLE public.planets
  ALTER COLUMN vocation SET NOT NULL;

COMMENT ON COLUMN public.planets.vocation IS
  'Deterministic primary planetary vocation: neutral at the system jump port; agriculture, mining, engineering, science or warfare elsewhere.';
