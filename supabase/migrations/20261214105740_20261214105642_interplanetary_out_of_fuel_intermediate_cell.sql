-- Resolve interplanetary out-of-fuel location from actual route progress.
-- The coordinate grid uses Manhattan movement: horizontal cells are traversed
-- first, then radial cells. The stored location is the last cell reached before
-- fuel depletion, not the selected destination.

CREATE OR REPLACE FUNCTION private.interplanetary_drift_position(
  p_direction text,
  p_origin_coordinate text,
  p_destination_coordinate text,
  p_progress numeric
)
RETURNS TABLE(side text, coordinate text)
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO ''
AS $function$
DECLARE
  v_progress numeric := greatest(0, least(1, coalesce(p_progress, 0)));
  v_origin_column integer;
  v_origin_row integer;
  v_destination_column integer;
  v_destination_row integer;
  v_lateral_steps integer;
  v_radial_steps integer;
  v_route_steps integer;
  v_completed_steps integer;
  v_steps_after_origin integer;
  v_lateral_completed integer;
  v_radial_completed integer;
  v_current_column integer;
  v_current_row integer;
BEGIN
  IF p_direction NOT IN ('outbound', 'relocating', 'returning') THEN
    RAISE EXCEPTION 'INVALID_INTERPLANETARY_DIRECTION'
      USING ERRCODE = '22023';
  END IF;

  IF p_direction = 'outbound' THEN
    IF p_origin_coordinate IS NOT NULL
       OR p_destination_coordinate IS NULL
       OR p_destination_coordinate !~ '^[A-F]([1-9]|1[0-2])$' THEN
      RAISE EXCEPTION 'INVALID_OUTBOUND_INTERPLANETARY_ROUTE'
        USING ERRCODE = '22023';
    END IF;

    v_destination_column :=
      ascii(substr(p_destination_coordinate, 1, 1)) - ascii('A') + 1;
    v_destination_row := substr(p_destination_coordinate, 2)::integer;

    -- The planet is centered between columns C/D and rows 6/7.
    -- Start from the central cell closest to the selected destination.
    v_origin_column := CASE WHEN v_destination_column <= 3 THEN 3 ELSE 4 END;
    v_origin_row := CASE WHEN v_destination_row <= 6 THEN 6 ELSE 7 END;
    v_lateral_steps := abs(v_destination_column - v_origin_column);
    v_radial_steps := abs(v_destination_row - v_origin_row);
    v_route_steps := 1 + v_lateral_steps + v_radial_steps;

    IF v_route_steps = 1 THEN
      -- There is no intermediate grid cell between the planet and this cell.
      v_current_column := v_destination_column;
      v_current_row := v_destination_row;
    ELSE
      -- The first step leaves the planetary center; subsequent steps move
      -- horizontally, then radially. A partial step does not enter the next cell.
      v_completed_steps := greatest(
        1,
        least(v_route_steps - 1, floor(v_progress * v_route_steps)::integer)
      );
      v_steps_after_origin := v_completed_steps - 1;
      v_lateral_completed := least(v_steps_after_origin, v_lateral_steps);
      v_radial_completed := least(
        greatest(0, v_steps_after_origin - v_lateral_steps),
        v_radial_steps
      );

      v_current_column := v_origin_column
        + CASE
            WHEN v_destination_column > v_origin_column THEN 1
            WHEN v_destination_column < v_origin_column THEN -1
            ELSE 0
          END * v_lateral_completed;
      v_current_row := v_origin_row
        + CASE
            WHEN v_destination_row > v_origin_row THEN 1
            WHEN v_destination_row < v_origin_row THEN -1
            ELSE 0
          END * v_radial_completed;
    END IF;

  ELSIF p_direction = 'relocating' THEN
    IF p_origin_coordinate IS NULL
       OR p_origin_coordinate !~ '^[A-F]([1-9]|1[0-2])$'
       OR p_destination_coordinate IS NULL
       OR p_destination_coordinate !~ '^[A-F]([1-9]|1[0-2])$' THEN
      RAISE EXCEPTION 'INVALID_INTERPLANETARY_RELOCATION_ROUTE'
        USING ERRCODE = '22023';
    END IF;

    v_origin_column :=
      ascii(substr(p_origin_coordinate, 1, 1)) - ascii('A') + 1;
    v_origin_row := substr(p_origin_coordinate, 2)::integer;
    v_destination_column :=
      ascii(substr(p_destination_coordinate, 1, 1)) - ascii('A') + 1;
    v_destination_row := substr(p_destination_coordinate, 2)::integer;

    v_lateral_steps := abs(v_destination_column - v_origin_column);
    v_radial_steps := abs(v_destination_row - v_origin_row);
    v_route_steps := v_lateral_steps + v_radial_steps;

    IF v_route_steps = 0 THEN
      v_current_column := v_origin_column;
      v_current_row := v_origin_row;
    ELSE
      v_completed_steps := least(
        v_route_steps - 1,
        greatest(0, floor(v_progress * v_route_steps)::integer)
      );
      v_lateral_completed := least(v_completed_steps, v_lateral_steps);
      v_radial_completed := least(
        greatest(0, v_completed_steps - v_lateral_steps),
        v_radial_steps
      );

      v_current_column := v_origin_column
        + CASE
            WHEN v_destination_column > v_origin_column THEN 1
            WHEN v_destination_column < v_origin_column THEN -1
            ELSE 0
          END * v_lateral_completed;
      v_current_row := v_origin_row
        + CASE
            WHEN v_destination_row > v_origin_row THEN 1
            WHEN v_destination_row < v_origin_row THEN -1
            ELSE 0
          END * v_radial_completed;
    END IF;

  ELSE
    -- Returning trips travel from their recorded origin cell back to the
    -- central planetary boundary. Keep the ship in the last reached cell
    -- until the return actually completes.
    IF p_origin_coordinate IS NULL
       OR p_origin_coordinate !~ '^[A-F]([1-9]|1[0-2])$'
       OR p_destination_coordinate IS NOT NULL THEN
      RAISE EXCEPTION 'INVALID_INTERPLANETARY_RETURN_ROUTE'
        USING ERRCODE = '22023';
    END IF;

    v_origin_column :=
      ascii(substr(p_origin_coordinate, 1, 1)) - ascii('A') + 1;
    v_origin_row := substr(p_origin_coordinate, 2)::integer;
    v_destination_column := CASE WHEN v_origin_column <= 3 THEN 3 ELSE 4 END;
    v_destination_row := CASE WHEN v_origin_row <= 6 THEN 6 ELSE 7 END;

    v_lateral_steps := abs(v_destination_column - v_origin_column);
    v_radial_steps := abs(v_destination_row - v_origin_row);
    v_route_steps := 1 + v_lateral_steps + v_radial_steps;

    -- The final step is the transition from the central boundary to the planet.
    v_completed_steps := least(
      v_lateral_steps + v_radial_steps,
      greatest(0, floor(v_progress * v_route_steps)::integer)
    );
    v_lateral_completed := least(v_completed_steps, v_lateral_steps);
    v_radial_completed := least(
      greatest(0, v_completed_steps - v_lateral_steps),
      v_radial_steps
    );

    v_current_column := v_origin_column
      + CASE
          WHEN v_destination_column > v_origin_column THEN 1
          WHEN v_destination_column < v_origin_column THEN -1
          ELSE 0
        END * v_lateral_completed;
    v_current_row := v_origin_row
      + CASE
          WHEN v_destination_row > v_origin_row THEN 1
          WHEN v_destination_row < v_origin_row THEN -1
          ELSE 0
        END * v_radial_completed;
  END IF;

  side := CASE WHEN v_current_row <= 6 THEN 'inner' ELSE 'outer' END;
  coordinate := chr(ascii('A') + v_current_column - 1) || v_current_row::text;
  RETURN NEXT;
END;
$function$;

REVOKE ALL ON FUNCTION private.interplanetary_drift_position(text, text, text, numeric)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.process_interplanetary_travel_ticks(
  p_player_id uuid DEFAULT NULL::uuid
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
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
  origin_coordinate text;
  destination_coordinate text;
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

      -- Resolve the last grid cell reached on this route. Outbound legs start
      -- at the planetary center; relocations start at the ship's persisted cell;
      -- return legs move from their origin cell back toward the planetary center.
      origin_coordinate := CASE
        WHEN active_trip.direction = 'outbound' THEN NULL
        WHEN active_trip.direction = 'returning' THEN active_trip.coordinate
        ELSE current_ship.local_zone_coordinate
      END;
      destination_coordinate := CASE
        WHEN active_trip.direction = 'returning' THEN NULL
        ELSE active_trip.coordinate
      END;

      SELECT position.side, position.coordinate
      INTO rescue_side, rescue_coordinate
      FROM private.interplanetary_drift_position(
        active_trip.direction,
        origin_coordinate,
        destination_coordinate,
        progress
      ) AS position;

      UPDATE public.ships
      SET fuel = 0,
          local_zone_side = rescue_side,
          local_zone_coordinate = rescue_coordinate,
          local_zone_trip_id = active_trip.id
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

COMMENT ON FUNCTION private.interplanetary_drift_position(text, text, text, numeric) IS
  'Maps a fractional interplanetary trip position to the last reached Manhattan-grid cell before fuel depletion.';
COMMENT ON FUNCTION private.process_interplanetary_travel_ticks(uuid) IS
  'Charges interplanetary travel incrementally and records the exact last reached grid cell when fuel is exhausted.';
