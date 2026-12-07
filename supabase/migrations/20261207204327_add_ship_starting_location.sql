-- Place every new ship at the central system's jump port.
-- The defaults also migrate existing ships to this same valid starting location.

ALTER TABLE public.ships
  ADD COLUMN system_x smallint NOT NULL DEFAULT 0,
  ADD COLUMN system_y smallint NOT NULL DEFAULT 0,
  ADD COLUMN system_z smallint NOT NULL DEFAULT 0,
  ADD COLUMN planet_number smallint NOT NULL DEFAULT 3;

ALTER TABLE public.ships
  ADD CONSTRAINT ships_planet_location_fkey
    FOREIGN KEY (system_x, system_y, system_z, planet_number)
    REFERENCES public.planets (system_x, system_y, system_z, planet_number)
    ON UPDATE RESTRICT
    ON DELETE RESTRICT;

COMMENT ON COLUMN public.ships.system_x IS
  'Current solar-system coordinate on the persistent universe grid.';
COMMENT ON COLUMN public.ships.system_y IS
  'Current solar-system coordinate on the persistent universe grid.';
COMMENT ON COLUMN public.ships.system_z IS
  'Current solar-system coordinate on the persistent universe grid.';
COMMENT ON COLUMN public.ships.planet_number IS
  'Current planet occupied by the ship. New ships start at [A,A,A], planet 3, the central jump port.';
