-- Directional fixed fares for the interstellar carrier network.
-- A carrier serves both directions, so a ticket price is attached to the
-- departure endpoint rather than to the carrier as a whole.

ALTER TABLE public.interstellar_carriers
  ADD COLUMN fare_from_a_credits bigint,
  ADD COLUMN fare_from_b_credits bigint;

ALTER TABLE public.interstellar_carriers
  ADD CONSTRAINT interstellar_carriers_fare_from_a_nonnegative
    CHECK (fare_from_a_credits IS NULL OR fare_from_a_credits >= 0),
  ADD CONSTRAINT interstellar_carriers_fare_from_b_nonnegative
    CHECK (fare_from_b_credits IS NULL OR fare_from_b_credits >= 0);

COMMENT ON COLUMN public.interstellar_carriers.fare_from_a_credits IS
  'Ticket fare in credits for departures from endpoint A. NULL means that the fare has not yet been configured.';
COMMENT ON COLUMN public.interstellar_carriers.fare_from_b_credits IS
  'Ticket fare in credits for departures from endpoint B. NULL means that the fare has not yet been configured.';

-- Temporary balance rule: every departure from the central system [A,A,A]
-- costs exactly 250,000 credits, regardless of direction or occupancy.
UPDATE public.interstellar_carriers AS c
SET fare_from_a_credits = CASE
      WHEN c.a_x = 0 AND c.a_y = 0 AND c.a_z = 0 THEN 250000
      ELSE c.fare_from_a_credits
    END,
    fare_from_b_credits = CASE
      WHEN c.b_x = 0 AND c.b_y = 0 AND c.b_z = 0 THEN 250000
      ELSE c.fare_from_b_credits
    END
WHERE
  (c.a_x = 0 AND c.a_y = 0 AND c.a_z = 0)
  OR (c.b_x = 0 AND c.b_y = 0 AND c.b_z = 0);
