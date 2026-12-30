-- Balance the fifth-and-later specialized planets across all five vocation branches.
WITH vocation_catalog AS (
  SELECT ARRAY['agriculture','engineering','science','warfare','defense']::text[] AS vocations
),
ranked_specialized AS (
  SELECT p.system_x,p.system_y,p.system_z,p.planet_number,
    row_number() OVER (
      PARTITION BY p.system_x,p.system_y,p.system_z
      ORDER BY md5('SPACETICA-UNIVERSE-SEED-V2:PRIMARY-ORDER:' ||
        p.system_x || ':' || p.system_y || ':' || p.system_z || ':' || p.planet_number)
    ) AS system_rank
  FROM public.planets p
  JOIN public.systems s ON s.x=p.system_x AND s.y=p.system_y AND s.z=p.system_z
  WHERE p.planet_number<>s.jump_port_planet
),
assigned_primary AS (
  SELECT r.system_x,r.system_y,r.system_z,r.planet_number,
    CASE WHEN r.system_rank<=5 THEN c.vocations[r.system_rank]
    ELSE c.vocations[
      ((hashtextextended('SPACETICA-UNIVERSE-SEED-V2:PRIMARY-EXTRA:' ||
        r.system_x || ':' || r.system_y || ':' || r.system_z || ':' || r.planet_number,0)
        & 9223372036854775807) % 5)+1
    ] END AS primary_vocation
  FROM ranked_specialized r CROSS JOIN vocation_catalog c
),
assigned_complete AS (
  SELECT a.system_x,a.system_y,a.system_z,a.planet_number,a.primary_vocation,
    ARRAY(
      SELECT candidate.vocation
      FROM unnest(c.vocations) AS candidate(vocation)
      WHERE candidate.vocation<>a.primary_vocation
      ORDER BY md5('SPACETICA-UNIVERSE-SEED-V2:SECONDARY:' ||
        a.system_x || ':' || a.system_y || ':' || a.system_z || ':' ||
        a.planet_number || ':' || candidate.vocation)
      LIMIT 2
    ) AS secondary_vocations
  FROM assigned_primary a CROSS JOIN vocation_catalog c
)
UPDATE public.planets p
SET vocation=a.primary_vocation,secondary_vocations=a.secondary_vocations
FROM assigned_complete a
WHERE p.system_x=a.system_x AND p.system_y=a.system_y AND p.system_z=a.system_z
  AND p.planet_number=a.planet_number;
