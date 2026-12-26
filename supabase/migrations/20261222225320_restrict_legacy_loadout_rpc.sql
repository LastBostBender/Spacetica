REVOKE ALL ON FUNCTION public.get_ship_loadout_base() FROM PUBLIC, anon, authenticated;
NOTIFY pgrst, 'reload schema';
