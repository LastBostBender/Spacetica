-- Server-authoritative state machine for the interstellar carrier cycle.
-- Loading is 105 minutes, last call is 15 minutes, and each jump is 6 hours.
-- Scheduled phase boundaries are preserved so worker delays do not accumulate drift.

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
  current_phase text;
  current_port_side text;
  current_phase_started_at timestamptz;
  current_passenger_count smallint;
  current_seat_capacity smallint;
  phase_deadline timestamptz;
  next_phase_started_at timestamptz;
  transitions_count integer := 0;
BEGIN
  FOR due_carrier IN
    SELECT
      id,
      phase,
      current_port_side,
      phase_started_at,
      passenger_count,
      seat_capacity
    FROM public.interstellar_carriers
    WHERE
      (
        phase = 'loading'
        AND (
          passenger_count >= seat_capacity
          OR phase_started_at <= tick_time - interval '105 minutes'
        )
      )
      OR (
        phase = 'last_call'
        AND (
          passenger_count >= seat_capacity
          OR phase_started_at <= tick_time - interval '15 minutes'
        )
      )
      OR (
        phase = 'in_transit'
        AND phase_started_at <= tick_time - interval '6 hours'
      )
    ORDER BY phase_started_at, id
    FOR UPDATE SKIP LOCKED
  LOOP
    current_phase := due_carrier.phase;
    current_port_side := due_carrier.current_port_side;
    current_phase_started_at := due_carrier.phase_started_at;
    current_passenger_count := due_carrier.passenger_count;
    current_seat_capacity := due_carrier.seat_capacity;

    -- Catch up a carrier through every elapsed phase in one invocation.
    -- This keeps the schedule anchored to its theoretical phase boundaries.
    LOOP
      IF current_phase = 'loading' THEN
        phase_deadline := current_phase_started_at + interval '105 minutes';

        IF current_passenger_count >= current_seat_capacity THEN
          -- A full carrier leaves during loading without waiting for the window.
          next_phase_started_at := tick_time;

          UPDATE public.interstellar_carriers
          SET phase = 'in_transit',
              phase_started_at = next_phase_started_at
          WHERE id = due_carrier.id;

          current_phase := 'in_transit';
          current_phase_started_at := next_phase_started_at;
          transitions_count := transitions_count + 1;
          CONTINUE;
        ELSIF tick_time >= phase_deadline THEN
          UPDATE public.interstellar_carriers
          SET phase = 'last_call',
              phase_started_at = phase_deadline
          WHERE id = due_carrier.id;

          current_phase := 'last_call';
          current_phase_started_at := phase_deadline;
          transitions_count := transitions_count + 1;
          CONTINUE;
        END IF;

        EXIT;

      ELSIF current_phase = 'last_call' THEN
        phase_deadline := current_phase_started_at + interval '15 minutes';

        IF current_passenger_count >= current_seat_capacity
           OR tick_time >= phase_deadline THEN
          -- A full carrier leaves immediately; otherwise it leaves at the
          -- exact end of the last-call window, even if the worker ran late.
          next_phase_started_at := CASE
            WHEN tick_time >= phase_deadline THEN phase_deadline
            ELSE tick_time
          END;

          UPDATE public.interstellar_carriers
          SET phase = 'in_transit',
              phase_started_at = next_phase_started_at
          WHERE id = due_carrier.id;

          current_phase := 'in_transit';
          current_phase_started_at := next_phase_started_at;
          transitions_count := transitions_count + 1;
          CONTINUE;
        END IF;

        EXIT;

      ELSIF current_phase = 'in_transit' THEN
        phase_deadline := current_phase_started_at + interval '6 hours';

        IF tick_time >= phase_deadline THEN
          -- Arrival automatically empties the carrier and begins loading at
          -- the opposite endpoint. The next phase starts at the exact arrival.
          current_port_side := CASE
            WHEN current_port_side = 'a' THEN 'b'
            ELSE 'a'
          END;

          UPDATE public.interstellar_carriers
          SET phase = 'loading',
              current_port_side = current_port_side,
              phase_started_at = phase_deadline,
              passenger_count = 0
          WHERE id = due_carrier.id;

          current_phase := 'loading';
          current_phase_started_at := phase_deadline;
          current_passenger_count := 0;
          transitions_count := transitions_count + 1;
          CONTINUE;
        END IF;

        EXIT;

      ELSE
        RAISE EXCEPTION 'INVALID_INTERSTELLAR_CARRIER_PHASE: %', current_phase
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

-- This is a server-only worker. The three travel workers now share a five-second
-- cadence; no connected client is needed for a carrier to advance its cycle.
SELECT cron.schedule(
  'spacetica-process-interstellar-carriers',
  '5 seconds',
  $$SELECT private.process_interstellar_carrier_cycles();$$
);
