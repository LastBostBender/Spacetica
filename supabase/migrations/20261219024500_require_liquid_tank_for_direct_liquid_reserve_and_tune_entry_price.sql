
-- Entry-level price: neutral shipyard buy price is 8,800 credits.
-- This makes the first reserve tank attainable with a 9,080-credit starter balance,
-- while leaving little spare liquidity for the initial Petreoro purchase.
UPDATE public.ship_module_catalog
SET reference_price_credits = 8000
WHERE module_code = 'liquid_tank_basic';

-- Liquid stock must pass through a dedicated installed tank before reaching
-- the operational engine or water reservoir. Retire the legacy direct-refill RPCs.
REVOKE ALL ON FUNCTION public.unpack_ship_fuel(text,numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.unpack_ship_fuel(text,numeric) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.unpack_ship_water(text,numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.unpack_ship_water(text,numeric) FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION public.unpack_ship_fuel(text,numeric) IS
  'Retired. Use store_ship_liquid_tank and transfer_liquid_tank_to_engine so liquid reserves pass through an installed tank module.';
COMMENT ON FUNCTION public.unpack_ship_water(text,numeric) IS
  'Retired. Use store_ship_liquid_tank and transfer_liquid_tank_to_water so liquid reserves pass through an installed tank module.';

NOTIFY pgrst, 'reload schema';
