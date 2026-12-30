CREATE OR REPLACE FUNCTION private.process_planetary_travel_ticks(p_player_id uuid DEFAULT NULL::uuid)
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
  stopped_x numeric;
  stopped_y numeric;
  rescue_progress numeric;
  rescue_start_x numeric;
  rescue_start_y numeric;
  rescue_origin_planet smallint;
  segment_progress numeric;
  rescue_reference_planet smallint;
  rescue_side text;
  rescue_coordinate text;
  completed_count integer := 0;
BEGIN
  FOR active_trip IN
    SELECT t.*
    FROM public.ship_planetary_travels AS t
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
      EXTRACT(EPOCH FROM (
        effective_until - active_trip.fuel_accounted_until
      ))::numeric
    );
    total_seconds := GREATEST(
      0,
      EXTRACT(EPOCH FROM (
        active_trip.arrives_at - active_trip.departed_at
      ))::numeric - active_trip.fuel_paused_seconds
    );
    total_fuel := active_trip.fuel_cost;

    -- Consume the projected route cost evenly across its actual duration.
    -- This keeps depletion aligned with arrival time for every universe ring.
    new_consumed := CASE
      WHEN total_seconds > 0 THEN LEAST(
        total_fuel,
        active_trip.fuel_consumed
          + elapsed_seconds * total_fuel / total_seconds
      )
      ELSE total_fuel
    END;
    fuel_delta := GREATEST(0, new_consumed - active_trip.fuel_consumed);


    IF new_consumed < total_fuel
       AND fuel_delta >= current_ship.fuel THEN

      -- The ship reaches zero fuel before arrival. Freeze its exact route point.
      new_consumed := active_trip.fuel_consumed + current_ship.fuel;
      progress := CASE
        WHEN total_fuel > 0 THEN LEAST(1, new_consumed / total_fuel)
        ELSE 1
      END;
      stopped_at := active_trip.departed_at
        + make_interval(secs => (
            total_seconds*progress+active_trip.fuel_paused_seconds
          )::double precision);
      IF active_trip.refueling_progress IS NOT NULL
         AND active_trip.refueling_position_x IS NOT NULL
         AND active_trip.refueling_position_y IS NOT NULL
         AND active_trip.refueling_reference_planet_number IS NOT NULL
         AND progress>=active_trip.refueling_progress
         AND active_trip.refueling_progress<1 THEN
        segment_progress:=LEAST(
          1,
          GREATEST(
            0,
            (progress-active_trip.refueling_progress)/(1-active_trip.refueling_progress)
          )
        );
        rescue_progress:=segment_progress;
        rescue_start_x:=active_trip.refueling_position_x;
        rescue_start_y:=active_trip.refueling_position_y;
        rescue_origin_planet:=active_trip.refueling_reference_planet_number;
        stopped_x:=rescue_start_x
          +rescue_progress*(active_trip.route_end_x-rescue_start_x);
        stopped_y:=rescue_start_y
          +rescue_progress*(active_trip.route_end_y-rescue_start_y);
      ELSE
        rescue_progress:=progress;
        rescue_start_x:=active_trip.route_start_x;
        rescue_start_y:=active_trip.route_start_y;
        rescue_origin_planet:=active_trip.origin_planet;
        stopped_x:=rescue_start_x
          +rescue_progress*(active_trip.route_end_x-rescue_start_x);
        stopped_y:=rescue_start_y
          +rescue_progress*(active_trip.route_end_y-rescue_start_y);
      END IF;

      SELECT c.reference_planet_number, c.side, c.coordinate
      INTO rescue_reference_planet, rescue_side, rescue_coordinate
      FROM private.get_planetary_rescue_coordinate(
        active_trip.system_x,
        active_trip.system_y,
        active_trip.system_z,
        rescue_origin_planet,
        active_trip.destination_planet,
        rescue_start_x,
        rescue_start_y,
        active_trip.route_end_x,
        active_trip.route_end_y,
        rescue_progress,
        stopped_at,
        active_trip.orbital_time_unit_seconds
      ) AS c;

      UPDATE public.ships
      SET fuel = 0,
          fuel_type = NULL,
          space_x = round(stopped_x, 8),
          space_y = round(stopped_y, 8)
      WHERE id = active_trip.ship_id;

      UPDATE public.ship_planetary_travels
      SET fuel_consumed = new_consumed,
          fuel_accounted_until = stopped_at,
          completed_at = stopped_at,
          status = 'out_of_fuel'
      WHERE id = active_trip.id
        AND completed_at IS NULL;

      INSERT INTO public.ship_rescue_missions (
        travel_id,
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
        rescue_reference_planet,
        rescue_side,
        rescue_coordinate,
        round(stopped_x, 8),
        round(stopped_y, 8),
        stopped_at
      )
      ON CONFLICT (travel_id) DO NOTHING;

      completed_count := completed_count + 1;
    ELSE
      UPDATE public.ships
      SET fuel = GREATEST(0, fuel - fuel_delta),
          fuel_type = CASE
            WHEN GREATEST(0, fuel - fuel_delta) <= 0 THEN NULL
            ELSE fuel_type
          END
      WHERE id = active_trip.ship_id;

      UPDATE public.ship_planetary_travels
      SET fuel_consumed = new_consumed,
          fuel_accounted_until = effective_until
      WHERE id = active_trip.id
        AND completed_at IS NULL;

      IF effective_until >= active_trip.arrives_at
         OR new_consumed >= total_fuel THEN
        UPDATE public.ships
        SET x = active_trip.system_x,
            y = active_trip.system_y,
            z = active_trip.system_z,
            planet_number = active_trip.destination_planet,
            space_x = NULL,
            space_y = NULL
        WHERE id = active_trip.ship_id;

        UPDATE public.ship_planetary_travels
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
$function$
;

CREATE OR REPLACE FUNCTION private.process_interplanetary_travel_ticks(p_player_id uuid DEFAULT NULL::uuid)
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
        - active_trip.fuel_paused_seconds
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
        + make_interval(secs => (
            total_seconds*progress+active_trip.fuel_paused_seconds
          )::double precision);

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
          fuel_type = NULL,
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
      SET fuel = GREATEST(0, fuel - fuel_delta),
          fuel_type = CASE
            WHEN GREATEST(0, fuel - fuel_delta) <= 0 THEN NULL
            ELSE fuel_type
          END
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
$function$
;

REVOKE ALL ON FUNCTION private.begin_ship_refueling(text, uuid, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.complete_ship_refueling(text, uuid, timestamptz) FROM PUBLIC, anon, authenticated;
