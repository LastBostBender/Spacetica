DO $migration$
DECLARE
  trip_record record;
BEGIN
  FOR trip_record IN
    SELECT id,'planetary'::text AS travel_type
    FROM public.ship_planetary_travels
    WHERE completed_at IS NULL
    UNION ALL
    SELECT id,'interplanetary'::text
    FROM public.ship_interplanetary_travels
    WHERE completed_at IS NULL
  LOOP
    PERFORM private.reschedule_ship_travel_tick(
      trip_record.id,
      trip_record.travel_type
    );
  END LOOP;
END
$migration$;
