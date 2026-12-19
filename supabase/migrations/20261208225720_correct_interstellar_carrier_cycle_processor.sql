-- Resolve a PL/pgSQL variable/column name collision in the interstellar
-- carrier worker. The processor retains its original signature and schedule.

CREATE OR REPLACE FUNCTION private.process_interstellar_carrier_cycles(
  p_as_of timestamptz DEFAULT NULL
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  tick_time timestamptz := COALESCE(p_as_of, clock_timestamp());
  due_carrier record;
  working_phase text;
  working_port_side text;
  working_phase_started_at timestamptz;
  working_passenger_count smallint;
  working_seat_capacity smallint;
  phase_deadline timestamptz;
  next_phase_started_at timestamptz;
  transitions_count integer := 0;
BEGIN
  FOR due_carrier IN
    SELECT
      c.id,
      c.phase,
      c.current_port_side,
      c.phase_started_at,
      c.passenger_count,
      c.seat_capacity
    FROM public.interstellar_carriers AS c
    WHERE
      (
        c.phase = 'loading'
        AND (
          c.passenger_count >= c.seat_capacity
          OR c.phase_started_at <= tick_time - interval '105 minutes'
        )
      )
      OR (
        c.phase = 'last_call'
        AND (
          c.passenger_count >= c.seat_capacity
          OR c.phase_started_at <= tick_time - interval '15 minutes'
        )
      )
      OR (
        c.phase = 'in_transit'
        AND c.phase_started_at <= tick_time - interval '6 hours'
      )
    ORDER BY c.phase_started_at, c.id
    FOR UPDATE OF c SKIP LOCKED
  LOOP
    working_phase := due_carrier.phase;
    working_port_side := due_carrier.current_port_side;
    working_phase_started_at := due_carrier.phase_started_at;
    working_passenger_count := due_carrier.passenger_count;
    working_seat_capacity := due_carrier.seat_capacity;

    LOOP
      IF working_phase = 'loading' THEN
        phase_deadline := working_phase_started_at + interval '105 minutes';

        IF working_passenger_count >= working_seat_capacity THEN
          next_phase_started_at := tick_time;

          UPDATE public.interstellar_carriers AS c
          SET phase = 'in_transit',
              phase_started_at = next_phase_started_at
          WHERE c.id = due_carrier.id;

          working_phase := 'in_transit';
          working_phase_started_at := next_phase_started_at;
          transitions_count := transitions_count + 1;
          CONTINUE;
        ELSIF tick_time >= phase_deadline THEN
          UPDATE public.interstellar_carriers AS c
          SET phase = 'last_call',
              phase_started_at = phase_deadline
          WHERE c.id = due_carrier.id;

          working_phase := 'last_call';
          working_phase_started_at := phase_deadline;
          transitions_count := transitions_count + 1;
          CONTINUE;
        END IF;

        EXIT;

      ELSIF working_phase = 'last_call' THEN
        phase_deadline := working_phase_started_at + interval '15 minutes';

        IF working_passenger_count >= working_seat_capacity
           OR tick_time >= phase_deadline THEN
          next_phase_started_at := CASE
            WHEN tick_time >= phase_deadline THEN phase_deadline
            ELSE tick_time
          END;

          UPDATE public.interstellar_carriers AS c
          SET phase = 'in_transit',
              phase_started_at = next_phase_started_at
          WHERE c.id = due_carrier.id;

          working_phase := 'in_transit';
          working_phase_started_at := next_phase_started_at;
          transitions_count := transitions_count + 1;
          CONTINUE;
        END IF;

        EXIT;

      ELSIF working_phase = 'in_transit' THEN
        phase_deadline := working_phase_started_at + interval '6 hours';

        IF tick_time >= phase_deadline THEN
          working_port_side := CASE
            WHEN working_port_side = 'a' THEN 'b'
            ELSE 'a'
          END;

          UPDATE public.interstellar_carriers AS c
          SET phase = 'loading',
              current_port_side = working_port_side,
              phase_started_at = phase_deadline,
              passenger_count = 0
          WHERE c.id = due_carrier.id;

          working_phase := 'loading';
          working_phase_started_at := phase_deadline;
          working_passenger_count := 0;
          transitions_count := transitions_count + 1;
          CONTINUE;
        END IF;

        EXIT;

      ELSE
        RAISE EXCEPTION 'INVALID_INTERSTELLAR_CARRIER_PHASE: %', working_phase
          USING ERRCODE = '22000';
      END IF;
    END LOOP;
  END LOOP;

  RETURN transitions_count;
END;
$function$;

COMMENT ON FUNCTION private.process_interstellar_carrier_cycles(timestamptz) IS
  'Advances due interstellar carrier cycles using server time. Loading lasts 105 minutes, last call 15 minutes, and transit 6 hours. Preserves scheduled phase boundaries and catches up missed cycles.';

REVOKE ALL ON FUNCTION private.process_interstellar_carrier_cycles(timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;
