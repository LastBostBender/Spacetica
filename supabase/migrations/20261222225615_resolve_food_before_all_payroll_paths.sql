CREATE OR REPLACE FUNCTION private.process_crew_payroll_ticks(p_player_id uuid DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  tick_time timestamptz := COALESCE(
    NULLIF(current_setting('spacetica.game_event_as_of',true),'')::timestamptz,
    clock_timestamp()
  );
  trip_row record;
  effective_until timestamptz;
  processed_count integer := 0;
BEGIN
  -- Payroll may be invoked by settlement RPCs as well as scheduled events.
  -- Always resolve food depletion first, regardless of the caller.
  PERFORM private.process_food_consumption_ticks(p_player_id);

  FOR trip_row IN
    SELECT t.id,t.ship_id,t.departed_at,t.arrives_at,t.completed_at,
           t.payroll_accounted_until,s.player_id
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.payroll_accounted_until <
      LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id=p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    effective_until := LEAST(
      tick_time,COALESCE(trip_row.completed_at,trip_row.arrives_at),trip_row.arrives_at
    );
    IF effective_until > trip_row.payroll_accounted_until THEN
      PERFORM private.accrue_crew_payroll_for_trip(
        trip_row.ship_id,trip_row.id,'planetary',
        trip_row.payroll_accounted_until,effective_until
      );

      UPDATE public.ship_planetary_travels AS t
      SET payroll_accounted_until=effective_until
      WHERE t.id=trip_row.id;

      PERFORM private.settle_crew_payroll_arrears(trip_row.ship_id);
      processed_count := processed_count+1;
    END IF;
  END LOOP;

  FOR trip_row IN
    SELECT t.id,t.ship_id,t.departed_at,t.arrives_at,t.completed_at,
           t.payroll_accounted_until,s.player_id
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.payroll_accounted_until <
      LEAST(COALESCE(t.completed_at,t.arrives_at),t.arrives_at)
      AND (p_player_id IS NULL OR s.player_id=p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t,s SKIP LOCKED
  LOOP
    effective_until := LEAST(
      tick_time,COALESCE(trip_row.completed_at,trip_row.arrives_at),trip_row.arrives_at
    );
    IF effective_until > trip_row.payroll_accounted_until THEN
      PERFORM private.accrue_crew_payroll_for_trip(
        trip_row.ship_id,trip_row.id,'interplanetary',
        trip_row.payroll_accounted_until,effective_until
      );

      UPDATE public.ship_interplanetary_travels AS t
      SET payroll_accounted_until=effective_until
      WHERE t.id=trip_row.id;

      PERFORM private.settle_crew_payroll_arrears(trip_row.ship_id);
      processed_count := processed_count+1;
    END IF;
  END LOOP;

  RETURN processed_count;
END;
$function$;

NOTIFY pgrst, 'reload schema';
