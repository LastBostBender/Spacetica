-- Deterministic secondary vocations for non-port planets.
-- Per-system hash ranking keeps small systems close to the 40/40/20 distribution.
-- The primary vocation is read-only input here and is never modified.

ALTER TABLE public.planets
  ADD COLUMN IF NOT EXISTS secondary_vocations text[] NOT NULL DEFAULT ARRAY[]::text[];

WITH non_port_planets AS (
  SELECT
    p.system_x,
    p.system_y,
    p.system_z,
    p.planet_number,
    p.vocation,
    count(*) OVER (
      PARTITION BY p.system_x, p.system_y, p.system_z
    ) AS non_port_count,
    md5(concat_ws(
      ':',
      'SPACETICA-UNIVERSE-SEED-V1:SECONDARY-VOCATION-DISTRIBUTION',
      p.system_x::text,
      p.system_y::text,
      p.system_z::text,
      p.planet_number::text
    )) AS distribution_hash
  FROM public.planets AS p
  JOIN public.systems AS s
    ON s.x = p.system_x
   AND s.y = p.system_y
   AND s.z = p.system_z
  WHERE p.planet_number <> s.jump_port_planet
),
ranked_non_port_planets AS (
  SELECT
    non_port.*,
    row_number() OVER (
      PARTITION BY system_x, system_y, system_z
      ORDER BY distribution_hash, planet_number
    ) AS distribution_rank
  FROM non_port_planets AS non_port
),
classified_non_port_planets AS (
  SELECT
    ranked.*,
    CASE
      WHEN distribution_rank <= floor(non_port_count::numeric * 0.40 + 0.5)
        THEN 0
      WHEN distribution_rank <= floor(non_port_count::numeric * 0.80 + 0.5)
        THEN 1
      ELSE 2
    END AS secondary_count
  FROM ranked_non_port_planets AS ranked
),
ranked_branch_candidates AS (
  SELECT
    classified.system_x,
    classified.system_y,
    classified.system_z,
    classified.planet_number,
    classified.secondary_count,
    branches.branch,
    row_number() OVER (
      PARTITION BY
        classified.system_x,
        classified.system_y,
        classified.system_z,
        classified.planet_number
      ORDER BY
        md5(concat_ws(
          ':',
          'SPACETICA-UNIVERSE-SEED-V1:SECONDARY-VOCATION-BRANCH',
          classified.system_x::text,
          classified.system_y::text,
          classified.system_z::text,
          classified.planet_number::text,
          branches.branch
        )),
        branches.branch
    ) AS branch_rank
  FROM classified_non_port_planets AS classified
  CROSS JOIN LATERAL unnest(ARRAY[
    'agriculture',
    'mining',
    'engineering',
    'science',
    'warfare'
  ]::text[]) AS branches(branch)
  WHERE branches.branch <> classified.vocation
),
non_port_assignments AS (
  SELECT
    system_x,
    system_y,
    system_z,
    planet_number,
    COALESCE(
      array_agg(branch ORDER BY branch_rank)
        FILTER (WHERE branch_rank <= secondary_count),
      ARRAY[]::text[]
    ) AS secondary_vocations
  FROM ranked_branch_candidates
  GROUP BY system_x, system_y, system_z, planet_number
),
vocation_assignments AS (
  SELECT
    p.system_x,
    p.system_y,
    p.system_z,
    p.planet_number,
    ARRAY[]::text[] AS secondary_vocations
  FROM public.planets AS p
  JOIN public.systems AS s
    ON s.x = p.system_x
   AND s.y = p.system_y
   AND s.z = p.system_z
  WHERE p.planet_number = s.jump_port_planet

  UNION ALL

  SELECT
    system_x,
    system_y,
    system_z,
    planet_number,
    secondary_vocations
  FROM non_port_assignments
)
UPDATE public.planets AS p
SET secondary_vocations = assignments.secondary_vocations
FROM vocation_assignments AS assignments
WHERE p.system_x = assignments.system_x
  AND p.system_y = assignments.system_y
  AND p.system_z = assignments.system_z
  AND p.planet_number = assignments.planet_number
  AND p.secondary_vocations IS DISTINCT FROM assignments.secondary_vocations;

DO $migration$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.planets'::regclass
      AND conname = 'planets_secondary_vocations_check'
  ) THEN
    ALTER TABLE public.planets
      ADD CONSTRAINT planets_secondary_vocations_check
      CHECK (
        cardinality(secondary_vocations) BETWEEN 0 AND 2
        AND secondary_vocations <@ ARRAY[
          'agriculture',
          'mining',
          'engineering',
          'science',
          'warfare'
        ]::text[]
        AND NOT (vocation = ANY (secondary_vocations))
        AND (vocation <> 'neutral' OR cardinality(secondary_vocations) = 0)
        AND CASE
          WHEN cardinality(secondary_vocations) = 0 THEN true
          WHEN array_ndims(secondary_vocations) = 1
            AND array_lower(secondary_vocations, 1) = 1
          THEN
            array_position(secondary_vocations, NULL::text) IS NULL
            AND secondary_vocations[1] IS DISTINCT FROM secondary_vocations[2]
          ELSE false
        END
      );
  END IF;
END;
$migration$;

ALTER TABLE public.planets
  ALTER COLUMN secondary_vocations SET DEFAULT ARRAY[]::text[];

ALTER TABLE public.planets
  ALTER COLUMN secondary_vocations SET NOT NULL;

COMMENT ON COLUMN public.planets.secondary_vocations IS
  'Deterministic secondary planetary vocations: zero to two distinct branches, excluding the primary vocation; neutral jump ports have none.';
