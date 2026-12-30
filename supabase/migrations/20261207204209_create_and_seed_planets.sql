-- Immutable planetary topology and initial orbital configuration.
-- Uses the same fixed universe seed as the systems migration.
-- Orbital radius is normalized to the planet ordinal: planet 1 has radius 1, planet 2 radius 2, etc.
-- Initial phase is deterministic and anchored to each system's single orbit_epoch.

ALTER TABLE public.systems
  ADD COLUMN orbit_epoch timestamptz NOT NULL DEFAULT transaction_timestamp();

COMMENT ON COLUMN public.systems.orbit_epoch IS
  'Shared epoch used to advance all planet phases in this system. Set once during universe generation.';

CREATE TABLE public.planets (
  system_x smallint NOT NULL,
  system_y smallint NOT NULL,
  system_z smallint NOT NULL,
  planet_number smallint NOT NULL
    CHECK (planet_number BETWEEN 1 AND 13),
  orbital_radius numeric(8,3) NOT NULL
    CHECK (orbital_radius > 0),
  initial_phase numeric(18,17) NOT NULL
    CHECK (initial_phase >= 0 AND initial_phase < 1),
  CONSTRAINT planets_pkey
    PRIMARY KEY (system_x, system_y, system_z, planet_number),
  CONSTRAINT planets_system_fkey
    FOREIGN KEY (system_x, system_y, system_z)
    REFERENCES public.systems (x, y, z)
    ON UPDATE RESTRICT
    ON DELETE RESTRICT
);

COMMENT ON TABLE public.planets IS
  'Permanent planetary geography. Planet positions are calculated from orbital parameters, not stored as mutable coordinates.';
COMMENT ON COLUMN public.planets.orbital_radius IS
  'Normalized orbital distance; equal to planet_number until a different scale is defined.';
COMMENT ON COLUMN public.planets.initial_phase IS
  'Deterministic normalized orbital phase at the parent system orbit_epoch.';

ALTER TABLE public.planets ENABLE ROW LEVEL SECURITY;

REVOKE ALL PRIVILEGES ON TABLE public.planets
  FROM anon, authenticated, PUBLIC;

GRANT SELECT ON TABLE public.planets TO authenticated;

CREATE POLICY "Authenticated users can read planets"
  ON public.planets
  FOR SELECT
  TO authenticated
  USING (true);

WITH systems_and_planets AS (
  SELECT
    s.x,
    s.y,
    s.z,
    n AS planet_number,
    md5(
      'SPACETICA-UNIVERSE-SEED-V1:PLANET:' ||
      s.x || ':' || s.y || ':' || s.z || ':' || n
    ) AS h
  FROM public.systems AS s
  CROSS JOIN LATERAL generate_series(1, s.planet_count) AS n
),
phases AS (
  SELECT
    x,
    y,
    z,
    planet_number,
    (
      get_byte(decode(h, 'hex'), 0)::numeric * 1099511627776 +
      get_byte(decode(h, 'hex'), 1)::numeric * 4294967296 +
      get_byte(decode(h, 'hex'), 2)::numeric * 16777216 +
      get_byte(decode(h, 'hex'), 3)::numeric * 65536 +
      get_byte(decode(h, 'hex'), 4)::numeric * 256 +
      get_byte(decode(h, 'hex'), 5)::numeric
    ) / 281474976710656 AS phase
  FROM systems_and_planets
)
INSERT INTO public.planets (
  system_x,
  system_y,
  system_z,
  planet_number,
  orbital_radius,
  initial_phase
)
SELECT
  p.x,
  p.y,
  p.z,
  p.planet_number,
  p.planet_number::numeric(8,3),
  p.phase::numeric(18,17)
FROM phases AS p
ORDER BY p.x, p.y, p.z, p.planet_number
ON CONFLICT (system_x, system_y, system_z, planet_number) DO NOTHING;
