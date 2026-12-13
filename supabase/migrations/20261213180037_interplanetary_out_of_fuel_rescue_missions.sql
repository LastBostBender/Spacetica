ALTER TABLE public.ship_rescue_missions
  ALTER COLUMN travel_id DROP NOT NULL,
  ALTER COLUMN position_x DROP NOT NULL,
  ALTER COLUMN position_y DROP NOT NULL,
  ADD COLUMN interplanetary_travel_id uuid
    REFERENCES public.ship_interplanetary_travels(id) ON DELETE CASCADE,
  ADD CONSTRAINT ship_rescue_missions_travel_source_check
    CHECK (
      (travel_id IS NOT NULL AND interplanetary_travel_id IS NULL)
      OR
      (travel_id IS NULL AND interplanetary_travel_id IS NOT NULL)
    );

CREATE UNIQUE INDEX ship_rescue_missions_interplanetary_travel_uidx
  ON public.ship_rescue_missions (interplanetary_travel_id)
  WHERE interplanetary_travel_id IS NOT NULL;

COMMENT ON COLUMN public.ship_rescue_missions.interplanetary_travel_id IS
  'Interplanetary-zone travel that generated this rescue signal; mutually exclusive with travel_id.';
COMMENT ON COLUMN public.ship_rescue_missions.position_x IS
  'Exact heliocentric X for planetary-flight rescues; NULL for interplanetary grid-cell rescues.';
COMMENT ON COLUMN public.ship_rescue_missions.position_y IS
  'Exact heliocentric Y for planetary-flight rescues; NULL for interplanetary grid-cell rescues.';

CREATE OR REPLACE FUNCTION private.process_interplanetary_travel_ticks(
  p_player_id uuid DEFAULT NULL::uuid
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  tick_time timestamptz := clock_timestamp();
  active_trip record;
  current_ship public.ships%ROWTYPE;
  effective_until timestamptz;
  elapsed_seconds numeric;
  total_seconds numeric;
  total_fuel numeric;
  new_consumed numeric;
  fuel_delta numeric;
  progress numeric;
  stopped_at timestamptz;
  rescue_side text;
  rescue_coordinate text;
  completed_count integer := 0;
BEGIN
  FOR active_trip IN
    SELECT t.*
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.completed_at IS NULL
      AND (p_player_id IS NULL OR s.player_id = p_player_id)
    ORDER BY t.arrives_at
    FOR UPDATE OF t, s SKIP LOCKED
  LOOP
    SELECT * INTO current_ship
    FROM public.ships
    WHERE id = active_trip.ship_id
    FOR UPDATE;

    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    effective_until := LEAST(tick_time, active_trip.arrives_at);
    elapsed_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (effective_until - active_trip.fuel_accounted_until))::numeric
    );
    total_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (active_trip.arrives_at - active_trip.departed_at))::numeric
    );
    total_fuel := active_trip.fuel_cost;

    -- Fuel consumption follows the actual trip duration, including the system's ring scale.
    new_consumed := CASE
      WHEN total_seconds > 0 THEN LEAST(
        total_fuel,
        active_trip.fuel_consumed + elapsed_seconds * total_fuel / total_seconds
      )
      ELSE total_fuel
    END;
    fuel_delta := GREATEST(0, new_consumed - active_trip.fuel_consumed);

    IF new_consumed < total_fuel
       AND fuel_delta >= current_ship.fuel THEN
      -- Stop at the exact point where the remaining fuel is exhausted.
      new_consumed := active_trip.fuel_consumed + current_ship.fuel;
      progress := CASE
        WHEN total_fuel > 0 THEN LEAST(1, new_consumed / total_fuel)
        ELSE 1
      END;
      stopped_at := active_trip.departed_at
        + make_interval(secs => (total_seconds * progress)::double precision);

      rescue_side := COALESCE(current_ship.local_zone_side, active_trip.side);
      rescue_coordinate := COALESCE(current_ship.local_zone_coordinate, active_trip.coordinate);

      UPDATE public.ships
      SET fuel = 0,
          local_zone_side = CASE
            WHEN active_trip.direction = 'outbound' THEN active_trip.side
            ELSE local_zone_side
          END,
          local_zone_coordinate = CASE
            WHEN active_trip.direction = 'outbound' THEN active_trip.coordinate
            ELSE local_zone_coordinate
          END,
          local_zone_trip_id = CASE
            WHEN active_trip.direction = 'outbound' THEN active_trip.id
            ELSE local_zone_trip_id
          END
      WHERE id = active_trip.ship_id;

      UPDATE public.ship_interplanetary_travels
      SET fuel_consumed = new_consumed,
          fuel_accounted_until = stopped_at,
          completed_at = stopped_at,
          status = 'out_of_fuel'
      WHERE id = active_trip.id
        AND completed_at IS NULL;

      INSERT INTO public.ship_rescue_missions (
        interplanetary_travel_id,
        ship_id,
        stranded_player_id,
        system_x,
        system_y,
        system_z,
        reference_planet_number,
        side,
        coordinate,
        position_x,
        position_y,
        stranded_at
      )
      VALUES (
        active_trip.id,
        active_trip.ship_id,
        current_ship.player_id,
        active_trip.system_x,
        active_trip.system_y,
        active_trip.system_z,
        active_trip.origin_planet,
        rescue_side,
        rescue_coordinate,
        NULL,
        NULL,
        stopped_at
      )
      ON CONFLICT (interplanetary_travel_id) DO NOTHING;

      completed_count := completed_count + 1;
    ELSE
      UPDATE public.ships
      SET fuel = GREATEST(0, fuel - fuel_delta)
      WHERE id = active_trip.ship_id;

      UPDATE public.ship_interplanetary_travels
      SET fuel_consumed = new_consumed,
          fuel_accounted_until = effective_until
      WHERE id = active_trip.id
        AND completed_at IS NULL;

      IF effective_until >= active_trip.arrives_at
         OR new_consumed >= total_fuel THEN
        IF active_trip.direction = 'returning' THEN
          UPDATE public.ships
          SET local_zone_side = NULL,
              local_zone_coordinate = NULL,
              local_zone_trip_id = NULL,
              space_x = NULL,
              space_y = NULL
          WHERE id = active_trip.ship_id;
        ELSE
          UPDATE public.ships
          SET local_zone_side = active_trip.side,
              local_zone_coordinate = active_trip.coordinate,
              local_zone_trip_id = active_trip.id,
              space_x = NULL,
              space_y = NULL
          WHERE id = active_trip.ship_id;
        END IF;

        UPDATE public.ship_interplanetary_travels
        SET fuel_consumed = total_fuel,
            fuel_accounted_until = active_trip.arrives_at,
            completed_at = active_trip.arrives_at,
            status = 'arrived'
        WHERE id = active_trip.id
          AND completed_at IS NULL;

        completed_count := completed_count + 1;
      END IF;
    END IF;
  END LOOP;

  RETURN completed_count;
END;
$function$;

DO $remove_interplanetary_fuel_prechecks$
DECLARE
  v_signature text;
  v_definition text;
  v_anchor text;
BEGIN
  FOREACH v_signature IN ARRAY ARRAY[
    'private.start_interplanetary_travel(text)',
    'private.start_interplanetary_return()'
  ]
  LOOP
    v_definition := pg_get_functiondef(v_signature::regprocedure);

    v_anchor := $anchor$  IF current_ship.fuel <= 0 THEN
    RAISE EXCEPTION 'NO_FUEL_TO_MOVE' USING ERRCODE = '22023';
  END IF;

$anchor$;
    IF position(v_anchor IN v_definition) = 0 THEN
      RAISE EXCEPTION 'INTERPLANETARY_ZERO_FUEL_GUARD_NOT_FOUND: %', v_signature;
    END IF;
    v_definition := replace(v_definition, v_anchor, '');

    v_anchor := $anchor$  IF projected_fuel > current_ship.fuel THEN
    RAISE EXCEPTION 'INSUFFICIENT_FUEL' USING ERRCODE = '22023';
  END IF;

$anchor$;
    IF position(v_anchor IN v_definition) = 0 THEN
      RAISE EXCEPTION 'INTERPLANETARY_PROJECTED_FUEL_GUARD_NOT_FOUND: %', v_signature;
    END IF;
    v_definition := replace(v_definition, v_anchor, '');

    EXECUTE v_definition;
  END LOOP;
END;
$remove_interplanetary_fuel_prechecks$;

REVOKE ALL ON FUNCTION private.process_interplanetary_travel_ticks(uuid)
  FROM PUBLIC, anon, authenticated;
