-- Expand physical orbital geometry by galactic ring.
-- Ring factors: 0=1, 1=3, 2=5, 3=7, 4=11, 5=13.
-- One normalized distance unit takes 180 seconds (3 minutes).
-- Fuel cost is 30 units per normalized distance unit = 10 units per minute.

DO $safety$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.ship_planetary_travels WHERE completed_at IS NULL
  ) OR EXISTS (
    SELECT 1 FROM public.ship_interplanetary_travels WHERE completed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'ORBITAL_GEOMETRY_MIGRATION_REQUIRES_NO_ACTIVE_TRAVEL';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.ships
    WHERE space_x IS NOT NULL OR space_y IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'ORBITAL_GEOMETRY_MIGRATION_REQUIRES_DOCKED_SHIPS';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.systems
    WHERE greatest(abs(x), abs(y), abs(z)) NOT BETWEEN 0 AND 5
  ) THEN
    RAISE EXCEPTION 'ORBITAL_GEOMETRY_RING_OUT_OF_SUPPORTED_RANGE';
  END IF;
END;
$safety$;

-- Rebuild the two travel start functions so time derives from physical
-- distance alone. Their fuel projection already derives from fuel_per_distance.
DO $travel_functions$
DECLARE
  v_definition text;
  v_original text;
  v_replacement text;
BEGIN
  v_original := $old$
  travel_seconds := orbital_distance
    / travel_config.ship_speed::double precision
    * travel_config.local_travel_seconds_per_distance_by_ring[
        greatest(abs(current_ship.x), abs(current_ship.y), abs(current_ship.z))::integer + 1
      ]::double precision;
$old$;
  v_replacement := $new$
  travel_seconds := orbital_distance
    / travel_config.ship_speed::double precision
    * travel_config.orbital_time_unit_seconds::double precision;
$new$;

  v_definition := pg_get_functiondef('private.start_planetary_travel(smallint)'::regprocedure);
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'PLANETARY_TRAVEL_DURATION_ANCHOR_NOT_FOUND';
  END IF;
  EXECUTE replace(v_definition, v_original, v_replacement);

  v_original := $old$
  travel_seconds := travel_distance::double precision
    / travel_config.ship_speed::double precision
    * travel_config.local_travel_seconds_per_distance_by_ring[
        greatest(abs(current_ship.x), abs(current_ship.y), abs(current_ship.z))::integer + 1
      ]::double precision;
$old$;
  v_replacement := $new$
  travel_seconds := travel_distance::double precision
    / travel_config.ship_speed::double precision
    * travel_config.orbital_time_unit_seconds::double precision;
$new$;

  v_definition := pg_get_functiondef('private.start_interplanetary_travel(text)'::regprocedure);
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'INTERPLANETARY_TRAVEL_DURATION_ANCHOR_NOT_FOUND';
  END IF;
  EXECUTE replace(v_definition, v_original, v_replacement);
END;
$travel_functions$;

-- Apply the prime-number geometry to every planet. Planet 1 in ring 0
-- remains at radius 1; each additional planet is spaced by the same ring factor.
UPDATE public.planets
SET orbital_radius = (
  planet_number::numeric
  * CASE greatest(abs(system_x), abs(system_y), abs(system_z))
      WHEN 0 THEN 1
      WHEN 1 THEN 3
      WHEN 2 THEN 5
      WHEN 3 THEN 7
      WHEN 4 THEN 11
      WHEN 5 THEN 13
    END
)::numeric(8,3);

ALTER TABLE public.planetary_travel_config
  DROP CONSTRAINT IF EXISTS planetary_travel_config_ring_travel_seconds_valid,
  DROP COLUMN IF EXISTS local_travel_seconds_per_distance_by_ring;

UPDATE public.planetary_travel_config
SET orbital_time_unit_seconds = 180,
    ship_speed = 1,
    fuel_per_distance = 30,
    updated_at = clock_timestamp()
WHERE singleton = true;

COMMENT ON COLUMN public.planets.orbital_radius IS
  'Physical orbital radius in normalized distance units. Base planet ordinal multiplied by galactic ring factor: 1, 3, 5, 7, 11, 13 for rings 0 through 5.';
COMMENT ON COLUMN public.planetary_travel_config.orbital_time_unit_seconds IS
  'Seconds per normalized physical distance unit. 180 seconds = 3 minutes at ship_speed 1.';
COMMENT ON COLUMN public.planetary_travel_config.fuel_per_distance IS
  'Fuel units consumed per normalized physical distance unit. 30 units at 180 seconds per unit equals 10 units per minute.';
