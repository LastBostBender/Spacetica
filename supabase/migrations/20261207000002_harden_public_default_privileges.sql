-- Harden future public objects created by either administrative role.
-- New tables, sequences and functions must receive explicit grants in their own migrations.

alter default privileges for role postgres in schema public
  revoke all privileges on tables from anon, authenticated;

alter default privileges for role postgres in schema public
  revoke all privileges on sequences from anon, authenticated;

alter default privileges for role postgres in schema public
  revoke execute on functions from public, anon, authenticated;

alter default privileges for role supabase_admin in schema public
  revoke all privileges on tables from anon, authenticated;

alter default privileges for role supabase_admin in schema public
  revoke all privileges on sequences from anon, authenticated;

alter default privileges for role supabase_admin in schema public
  revoke execute on functions from public, anon, authenticated;
