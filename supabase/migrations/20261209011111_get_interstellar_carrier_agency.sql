CREATE OR REPLACE FUNCTION public.get_interstellar_carrier_agency()
RETURNS TABLE (
  carrier_id uuid,
  destination_x smallint,
  destination_y smallint,
  destination_z smallint,
  destination_system_name text,
  phase_system_name text,
  phase text,
  current_port_side text,
  is_current_port boolean,
  phase_started_at timestamptz,
  passenger_count smallint,
  seat_capacity smallint,
  available_seats smallint,
  availability_is_next_cycle boolean,
  fare_credits bigint,
  next_departure_at timestamptz,
  reservation_closes_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  WITH player_ship AS (
    SELECT s.x, s.y, s.z
    FROM public.ships AS s
    WHERE s.player_id = (SELECT auth.uid())
    LIMIT 1
  ),
  local_routes AS (
    SELECT
      c.*,
      CASE
        WHEN c.a_x = ps.x AND c.a_y = ps.y AND c.a_z = ps.z THEN 'a'
        ELSE 'b'
      END AS player_port_side
    FROM public.interstellar_carriers AS c
    CROSS JOIN player_ship AS ps
    WHERE (
      c.a_x = ps.x AND c.a_y = ps.y AND c.a_z = ps.z
    ) OR (
      c.b_x = ps.x AND c.b_y = ps.y AND c.b_z = ps.z
    )
  )
  SELECT
    route.id AS carrier_id,
    destination_system.x AS destination_x,
    destination_system.y AS destination_y,
    destination_system.z AS destination_z,
    destination_system.name AS destination_system_name,
    phase_system.name AS phase_system_name,
    route.phase,
    route.current_port_side,
    route.current_port_side = route.player_port_side AS is_current_port,
    route.phase_started_at,
    route.passenger_count,
    route.seat_capacity,
    CASE
      WHEN route.current_port_side = route.player_port_side
        AND route.phase IN ('loading', 'last_call')
      THEN GREATEST(
        0,
        route.seat_capacity::integer
          - route.passenger_count::integer
          - (
            SELECT COUNT(*)::integer
            FROM public.interstellar_carrier_reservations AS reservation
            WHERE reservation.carrier_id = route.id
              AND reservation.departure_port_side = route.current_port_side
              AND reservation.cycle_started_at = CASE
                WHEN route.phase = 'loading' THEN route.phase_started_at
                ELSE route.phase_started_at - interval '105 minutes'
              END
              AND reservation.status = 'reserved'
              AND reservation.reservation_expires_at > statement_timestamp()
          )
      )::smallint
      ELSE route.seat_capacity
    END AS available_seats,
    NOT (
      route.current_port_side = route.player_port_side
      AND route.phase IN ('loading', 'last_call')
    ) AS availability_is_next_cycle,
    CASE
      WHEN route.player_port_side = 'a' THEN route.fare_from_a_credits
      ELSE route.fare_from_b_credits
    END AS fare_credits,
    CASE
      WHEN route.phase IN ('loading', 'last_call')
        AND route.passenger_count >= route.seat_capacity
      THEN statement_timestamp()
        + CASE
            WHEN route.current_port_side = route.player_port_side
              THEN interval '0 seconds'
            ELSE interval '8 hours'
          END
      WHEN route.phase = 'loading'
      THEN route.phase_started_at
        + CASE
            WHEN route.current_port_side = route.player_port_side
              THEN interval '2 hours'
            ELSE interval '10 hours'
          END
      WHEN route.phase = 'last_call'
      THEN route.phase_started_at
        + CASE
            WHEN route.current_port_side = route.player_port_side
              THEN interval '15 minutes'
            ELSE interval '8 hours 15 minutes'
          END
      ELSE route.phase_started_at
        + CASE
            WHEN route.current_port_side = route.player_port_side
              THEN interval '16 hours'
            ELSE interval '8 hours'
          END
    END AS next_departure_at,
    CASE
      WHEN route.current_port_side = route.player_port_side
        AND route.phase = 'loading'
      THEN route.phase_started_at + interval '105 minutes'
      WHEN route.current_port_side = route.player_port_side
        AND route.phase = 'last_call'
      THEN route.phase_started_at
      ELSE NULL
    END AS reservation_closes_at
  FROM local_routes AS route
  JOIN public.systems AS destination_system
    ON destination_system.x = CASE
      WHEN route.player_port_side = 'a' THEN route.b_x
      ELSE route.a_x
    END
    AND destination_system.y = CASE
      WHEN route.player_port_side = 'a' THEN route.b_y
      ELSE route.a_y
    END
    AND destination_system.z = CASE
      WHEN route.player_port_side = 'a' THEN route.b_z
      ELSE route.a_z
    END
  JOIN public.systems AS phase_system
    ON phase_system.x = CASE
      WHEN route.current_port_side = 'a' THEN route.a_x
      ELSE route.b_x
    END
    AND phase_system.y = CASE
      WHEN route.current_port_side = 'a' THEN route.a_y
      ELSE route.b_y
    END
    AND phase_system.z = CASE
      WHEN route.current_port_side = 'a' THEN route.a_z
      ELSE route.b_z
    END
  WHERE (SELECT auth.uid()) IS NOT NULL
  ORDER BY destination_system.x, destination_system.y, destination_system.z;
$function$;

COMMENT ON FUNCTION public.get_interstellar_carrier_agency()
IS 'Returns only the adjacent carrier routes for the authenticated player ship, with aggregate seat availability and the next scheduled departure from the player system. Does not expose other players reservations.';

REVOKE ALL ON FUNCTION public.get_interstellar_carrier_agency() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_interstellar_carrier_agency() TO authenticated;
