-- Restrict table-level privileges to the minimum required by the client.
-- RLS controls rows; SQL privileges control which operations can be attempted.

revoke all privileges on table public.profiles, public.ships
  from anon, authenticated, public;

grant usage on schema public to authenticated;
grant select on table public.profiles to authenticated;
grant select, insert on table public.ships to authenticated;
