ALTER TABLE public.ships
  ADD COLUMN food smallint NOT NULL DEFAULT 100,
  ADD COLUMN max_food smallint NOT NULL DEFAULT 100,
  ADD CONSTRAINT ships_food_valid
    CHECK (max_food BETWEEN 1 AND 1000 AND food BETWEEN 0 AND max_food);

COMMENT ON COLUMN public.ships.food IS
  'Current food reserve carried by the ship.';
COMMENT ON COLUMN public.ships.max_food IS
  'Maximum food reserve capacity. Ship upgrades may increase this value.';
