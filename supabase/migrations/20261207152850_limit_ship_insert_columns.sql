-- Limit new ship inserts to the columns used by the creation RPC.
-- The client cannot choose hull, fuel, credits or ship class during creation.

revoke insert on table public.ships from authenticated;
grant insert (player_id, name) on table public.ships to authenticated;
