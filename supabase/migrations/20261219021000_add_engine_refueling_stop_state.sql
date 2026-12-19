
ALTER TABLE public.ship_planetary_travels
  ADD COLUMN IF NOT EXISTS fuel_paused_seconds numeric(14,3) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS fuel_warning_at timestamptz,
  ADD COLUMN IF NOT EXISTS refueling_started_at timestamptz,
  ADD COLUMN IF NOT EXISTS refueling_until timestamptz;

ALTER TABLE public.ship_interplanetary_travels
  ADD COLUMN IF NOT EXISTS fuel_paused_seconds numeric(14,3) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS fuel_warning_at timestamptz,
  ADD COLUMN IF NOT EXISTS refueling_started_at timestamptz,
  ADD COLUMN IF NOT EXISTS refueling_until timestamptz;

ALTER TABLE public.ship_planetary_travels
  DROP CONSTRAINT IF EXISTS ship_planetary_travels_status_check,
  ADD CONSTRAINT ship_planetary_travels_status_check
    CHECK (status = ANY (ARRAY['in_transit','refueling','arrived','stopped','out_of_fuel'])),
  ADD CONSTRAINT ship_planetary_travels_fuel_paused_seconds_check
    CHECK (fuel_paused_seconds >= 0),
  ADD CONSTRAINT ship_planetary_travels_refueling_state_check
    CHECK (
      (status = 'refueling' AND refueling_started_at IS NOT NULL AND refueling_until > refueling_started_at)
      OR
      (status <> 'refueling' AND refueling_started_at IS NULL AND refueling_until IS NULL)
    );

ALTER TABLE public.ship_interplanetary_travels
  DROP CONSTRAINT IF EXISTS ship_interplanetary_travels_status_check,
  ADD CONSTRAINT ship_interplanetary_travels_status_check
    CHECK (status = ANY (ARRAY['in_transit','refueling','arrived','out_of_fuel'])),
  ADD CONSTRAINT ship_interplanetary_travels_fuel_paused_seconds_check
    CHECK (fuel_paused_seconds >= 0),
  ADD CONSTRAINT ship_interplanetary_travels_refueling_state_check
    CHECK (
      (status = 'refueling' AND refueling_started_at IS NOT NULL AND refueling_until > refueling_started_at)
      OR
      (status <> 'refueling' AND refueling_started_at IS NULL AND refueling_until IS NULL)
    );

COMMENT ON COLUMN public.ship_planetary_travels.fuel_paused_seconds IS
  'Cumulative stationary refueling time excluded from the route fuel-consumption rate.';
COMMENT ON COLUMN public.ship_interplanetary_travels.fuel_paused_seconds IS
  'Cumulative stationary refueling time excluded from the route fuel-consumption rate.';
COMMENT ON COLUMN public.ship_planetary_travels.fuel_warning_at IS
  'Timestamp when the engine reserve first crossed the 10 percent warning threshold for this trip.';
COMMENT ON COLUMN public.ship_interplanetary_travels.fuel_warning_at IS
  'Timestamp when the engine reserve first crossed the 10 percent warning threshold for this trip.';
COMMENT ON COLUMN public.ship_planetary_travels.refueling_until IS
  'End of a one-minute technical refueling stop; this is not an out-of-fuel or rescue state.';
COMMENT ON COLUMN public.ship_interplanetary_travels.refueling_until IS
  'End of a one-minute technical refueling stop; this is not an out-of-fuel or rescue state.';

CREATE UNIQUE INDEX IF NOT EXISTS goods_single_fuel_profile_per_type
  ON public.goods (fuel_type)
  WHERE functional_type = 'fuel';

CREATE TABLE IF NOT EXISTS private.ship_refueling_sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  player_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  travel_type text NOT NULL CHECK (travel_type IN ('planetary','interplanetary')),
  travel_id uuid NOT NULL,
  good_code text NOT NULL REFERENCES public.goods(code) ON DELETE RESTRICT,
  quantity_unit text NOT NULL,
  quantity_native numeric(18,6) NOT NULL CHECK (quantity_native > 0),
  fuel_units_added numeric(18,8) NOT NULL CHECK (fuel_units_added > 0),
  source_tanks jsonb NOT NULL DEFAULT '[]'::jsonb,
  started_at timestamptz NOT NULL,
  completes_at timestamptz NOT NULL,
  completed_at timestamptz,
  CHECK (completes_at > started_at)
);

CREATE UNIQUE INDEX IF NOT EXISTS ship_refueling_sessions_one_pending_per_trip
  ON private.ship_refueling_sessions (travel_type,travel_id)
  WHERE completed_at IS NULL;

CREATE UNIQUE INDEX IF NOT EXISTS ship_refueling_sessions_one_pending_per_ship
  ON private.ship_refueling_sessions (ship_id)
  WHERE completed_at IS NULL;

ALTER TABLE private.ship_refueling_sessions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.ship_refueling_sessions FROM PUBLIC,anon,authenticated;
