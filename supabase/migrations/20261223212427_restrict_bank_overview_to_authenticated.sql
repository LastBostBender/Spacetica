-- Restrict the bank overview RPC to authenticated players.
REVOKE ALL ON FUNCTION public.get_bank_overview() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_bank_overview() TO authenticated;
