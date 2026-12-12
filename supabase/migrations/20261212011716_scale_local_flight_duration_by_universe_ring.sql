ALTER TABLE public.planetary_travel_config
  ADD COLUMN IF NOT EXISTS local_travel_seconds_per_distance_by_ring numeric[]
  NOT NULL
  DEFAULT ARRAY[120, 180, 300, 420, 660, 780]::numeric[];

ALTER TABLE public.planetary_travel_config
  DROP CONSTRAINT IF EXISTS planetary_travel_config_ring_travel_seconds_valid,
  ADD CONSTRAINT planetary_travel_config_ring_travel_seconds_valid
    CHECK (
      cardinality(local_travel_seconds_per_distance_by_ring) = 6
      AND array_lower(local_travel_seconds_per_distance_by_ring, 1) = 1
      AND 0 < ALL(local_travel_seconds_per_distance_by_ring)
    );

UPDATE public.planetary_travel_config
SET local_travel_seconds_per_distance_by_ring =
      ARRAY[120, 180, 300, 420, 660, 780]::numeric[],
    updated_at = clock_timestamp()
WHERE singleton = true;

COMMENT ON COLUMN public.planetary_travel_config.local_travel_seconds_per_distance_by_ring IS
  'Seconds required for one normalized local-flight distance unit in universe rings 0..5. Values correspond to A, B, C, D, E and F: 120, 180, 300, 420, 660 and 780 seconds. Orbital phase progression continues to use orbital_time_unit_seconds.';

DO $ring_travel_functions$
DECLARE
  v_definition text;
  v_original text;
  v_replacement text;
BEGIN
  v_original := $old$
  travel_seconds := orbital_distance
    / travel_config.ship_speed::double precision
    * travel_config.orbital_time_unit_seconds::double precision;
$old$;
  v_replacement := $new$
  travel_seconds := orbital_distance
    / travel_config.ship_speed::double precision
    * travel_config.local_travel_seconds_per_distance_by_ring[
        greatest(abs(current_ship.x), abs(current_ship.y), abs(current_ship.z))::integer + 1
      ]::double precision;
$new$;

  v_definition := pg_get_functiondef('private.start_planetary_travel(smallint)'::regprocedure);
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'PLANETARY_TRAVEL_DURATION_ANCHOR_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_original, v_replacement);
  EXECUTE v_definition;

  v_original := $old$
  travel_seconds := travel_distance::double precision
    / travel_config.ship_speed::double precision
    * travel_config.orbital_time_unit_seconds::double precision;
$old$;
  v_replacement := $new$
  travel_seconds := travel_distance::double precision
    / travel_config.ship_speed::double precision
    * travel_config.local_travel_seconds_per_distance_by_ring[
        greatest(abs(current_ship.x), abs(current_ship.y), abs(current_ship.z))::integer + 1
      ]::double precision;
$new$;

  v_definition := pg_get_functiondef('private.start_interplanetary_travel(text)'::regprocedure);
  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'INTERPLANETARY_TRAVEL_DURATION_ANCHOR_NOT_FOUND';
  END IF;
  v_definition := replace(v_definition, v_original, v_replacement);
  EXECUTE v_definition;
END;
$ring_travel_functions$;
