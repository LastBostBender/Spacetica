-- One persistent carrier serves each undirected edge of the seeded 11x11x11 universe.
-- Endpoint A is always lexicographically lower than endpoint B.
-- The carrier bounces between those two systems; there is no separate vehicle per direction.

CREATE TABLE public.interstellar_carriers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  a_x smallint NOT NULL,
  a_y smallint NOT NULL,
  a_z smallint NOT NULL,
  b_x smallint NOT NULL,
  b_y smallint NOT NULL,
  b_z smallint NOT NULL,

  phase text NOT NULL DEFAULT 'loading'
    CHECK (phase IN ('loading', 'last_call', 'in_transit')),
  current_port_side text NOT NULL DEFAULT 'a'
    CHECK (current_port_side IN ('a', 'b')),
  phase_started_at timestamptz NOT NULL DEFAULT transaction_timestamp(),

  passenger_count smallint NOT NULL DEFAULT 0
    CHECK (passenger_count BETWEEN 0 AND 50),
  seat_capacity smallint NOT NULL DEFAULT 50
    CHECK (seat_capacity = 50),

  CONSTRAINT interstellar_carriers_route_key
    UNIQUE (a_x, a_y, a_z, b_x, b_y, b_z),
  CONSTRAINT interstellar_carriers_endpoints_ordered
    CHECK (ROW(a_x, a_y, a_z) < ROW(b_x, b_y, b_z)),
  CONSTRAINT interstellar_carriers_endpoints_adjacent
    CHECK (
      abs(b_x - a_x) + abs(b_y - a_y) + abs(b_z - a_z) = 1
    ),
  CONSTRAINT interstellar_carriers_passengers_within_capacity
    CHECK (passenger_count <= seat_capacity),

  CONSTRAINT interstellar_carriers_endpoint_a_fkey
    FOREIGN KEY (a_x, a_y, a_z)
    REFERENCES public.systems (x, y, z)
    ON UPDATE RESTRICT
    ON DELETE RESTRICT,
  CONSTRAINT interstellar_carriers_endpoint_b_fkey
    FOREIGN KEY (b_x, b_y, b_z)
    REFERENCES public.systems (x, y, z)
    ON UPDATE RESTRICT
    ON DELETE RESTRICT
);

COMMENT ON TABLE public.interstellar_carriers IS
  'One persistent carrier per undirected edge connecting two orthogonally adjacent solar systems. Each carrier travels the route in both directions.';
COMMENT ON COLUMN public.interstellar_carriers.a_x IS
  'X coordinate of endpoint A. Endpoint A is lexicographically lower than endpoint B.';
COMMENT ON COLUMN public.interstellar_carriers.b_x IS
  'X coordinate of endpoint B. Endpoint B is lexicographically higher than endpoint A.';
COMMENT ON COLUMN public.interstellar_carriers.phase IS
  'Carrier cycle phase: loading, last_call, or in_transit. Phase transitions are handled by the server-side cycle processor.';
COMMENT ON COLUMN public.interstellar_carriers.current_port_side IS
  'Current docked endpoint (a or b). During transit this remains the departure endpoint and flips only when arrival is resolved.';
COMMENT ON COLUMN public.interstellar_carriers.phase_started_at IS
  'Authoritative server timestamp when the current carrier phase began.';
COMMENT ON COLUMN public.interstellar_carriers.passenger_count IS
  'Number of player ships currently aboard this carrier. The server maintains this counter atomically with boarding and arrival.';
COMMENT ON COLUMN public.interstellar_carriers.seat_capacity IS
  'Fixed passenger capacity per carrier. Constrained to exactly 50 seats.';

CREATE INDEX interstellar_carriers_endpoint_a_idx
  ON public.interstellar_carriers (a_x, a_y, a_z);
CREATE INDEX interstellar_carriers_endpoint_b_idx
  ON public.interstellar_carriers (b_x, b_y, b_z);
CREATE INDEX interstellar_carriers_phase_started_at_idx
  ON public.interstellar_carriers (phase, phase_started_at);

ALTER TABLE public.interstellar_carriers ENABLE ROW LEVEL SECURITY;

REVOKE ALL PRIVILEGES ON TABLE public.interstellar_carriers
  FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.interstellar_carriers TO authenticated;

CREATE POLICY "Authenticated users can read interstellar carriers"
  ON public.interstellar_carriers
  FOR SELECT
  TO authenticated
  USING (true);

-- An 11x11x11 orthogonal grid has 3 * 10 * 11 * 11 = 3,630 undirected edges.
-- Joining only each positive-axis neighbour creates each edge exactly once.
WITH edges AS (
  SELECT a.x AS a_x, a.y AS a_y, a.z AS a_z,
         b.x AS b_x, b.y AS b_y, b.z AS b_z
  FROM public.systems AS a
  JOIN public.systems AS b
    ON b.x = a.x + 1
   AND b.y = a.y
   AND b.z = a.z

  UNION ALL

  SELECT a.x, a.y, a.z, b.x, b.y, b.z
  FROM public.systems AS a
  JOIN public.systems AS b
    ON b.x = a.x
   AND b.y = a.y + 1
   AND b.z = a.z

  UNION ALL

  SELECT a.x, a.y, a.z, b.x, b.y, b.z
  FROM public.systems AS a
  JOIN public.systems AS b
    ON b.x = a.x
   AND b.y = a.y
   AND b.z = a.z + 1
)
INSERT INTO public.interstellar_carriers (
  a_x, a_y, a_z,
  b_x, b_y, b_z,
  phase, current_port_side, phase_started_at,
  passenger_count, seat_capacity
)
SELECT
  a_x, a_y, a_z,
  b_x, b_y, b_z,
  'loading', 'a', transaction_timestamp(),
  0, 50
FROM edges
ORDER BY a_x, a_y, a_z, b_x, b_y, b_z
ON CONFLICT (a_x, a_y, a_z, b_x, b_y, b_z) DO NOTHING;

DO $$
DECLARE
  system_total bigint;
  carrier_total bigint;
BEGIN
  SELECT count(*) INTO system_total FROM public.systems;
  SELECT count(*) INTO carrier_total FROM public.interstellar_carriers;

  IF system_total <> 1331 THEN
    RAISE EXCEPTION 'EXPECTED_1331_SYSTEMS_FOUND_%', system_total;
  END IF;

  IF carrier_total <> 3630 THEN
    RAISE EXCEPTION 'EXPECTED_3630_CARRIERS_FOUND_%', carrier_total;
  END IF;
END;
$$;
