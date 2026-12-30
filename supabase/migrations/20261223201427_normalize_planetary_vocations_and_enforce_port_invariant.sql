-- Normalize all planetary vocations and enforce the jump-port invariant.
ALTER TABLE public.planets
  DROP CONSTRAINT IF EXISTS planets_vocation_check,
  DROP CONSTRAINT IF EXISTS planets_secondary_vocations_check;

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
    c.vocations[CASE WHEN r.system_rank<=5 THEN r.system_rank ELSE ((r.system_rank-6) % 5)+1 END] AS primary_vocation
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

UPDATE public.planets p
SET vocation='neutral',secondary_vocations=ARRAY[]::text[]
FROM public.systems s
WHERE s.x=p.system_x AND s.y=p.system_y AND s.z=p.system_z
  AND p.planet_number=s.jump_port_planet;

ALTER TABLE public.planets
  ADD CONSTRAINT planets_vocation_check
  CHECK (vocation IS NOT NULL AND vocation IN ('neutral','agriculture','engineering','science','warfare','defense')),
  ADD CONSTRAINT planets_secondary_vocations_check
  CHECK (
    secondary_vocations IS NOT NULL
    AND CASE WHEN vocation='neutral' THEN cardinality(secondary_vocations)=0
    ELSE cardinality(secondary_vocations)=2
      AND array_ndims(secondary_vocations)=1
      AND array_lower(secondary_vocations,1)=1
      AND secondary_vocations <@ ARRAY['agriculture','engineering','science','warfare','defense']::text[]
      AND array_position(secondary_vocations,NULL::text) IS NULL
      AND secondary_vocations[1]<>secondary_vocations[2]
      AND vocation<>ALL(secondary_vocations)
    END
  );

CREATE OR REPLACE FUNCTION private.enforce_planet_port_vocation()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public
AS $$
DECLARE v_jump_port_planet smallint;
BEGIN
  SELECT s.jump_port_planet INTO v_jump_port_planet
  FROM public.systems s
  WHERE s.x=NEW.system_x AND s.y=NEW.system_y AND s.z=NEW.system_z;
  IF NOT FOUND THEN RAISE EXCEPTION 'Planet system does not exist'; END IF;
  IF NEW.planet_number=v_jump_port_planet THEN
    IF NEW.vocation IS DISTINCT FROM 'neutral' THEN
      RAISE EXCEPTION 'The jump-port planet must have neutral vocation';
    END IF;
  ELSIF NEW.vocation='neutral' THEN
    RAISE EXCEPTION 'Neutral vocation is reserved for jump-port planets';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS planets_enforce_port_vocation ON public.planets;
CREATE TRIGGER planets_enforce_port_vocation
BEFORE INSERT OR UPDATE OF system_x,system_y,system_z,planet_number,vocation
ON public.planets FOR EACH ROW
EXECUTE FUNCTION private.enforce_planet_port_vocation();

CREATE OR REPLACE FUNCTION private.prevent_populated_system_jump_port_change()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public
AS $$
BEGIN
  IF OLD.jump_port_planet IS DISTINCT FROM NEW.jump_port_planet
     AND EXISTS (SELECT 1 FROM public.planets p
       WHERE p.system_x=OLD.x AND p.system_y=OLD.y AND p.system_z=OLD.z)
  THEN
    RAISE EXCEPTION 'Cannot change a system jump port after its planets have been generated';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS systems_protect_populated_jump_port ON public.systems;
CREATE TRIGGER systems_protect_populated_jump_port
BEFORE UPDATE OF jump_port_planet ON public.systems
FOR EACH ROW EXECUTE FUNCTION private.prevent_populated_system_jump_port_change();
