-- Spacetica / initial authentication and ship schema
-- Apply only after reviewing the target Supabase environment.

create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  username text,
  faction text not null default 'fundadores',
  created_at timestamptz not null default now(),
  constraint profiles_username_format
    check (username is null or username ~ '^[a-z0-9_]{3,24}$'),
  constraint profiles_faction_valid
    check (faction in ('fundadores', 'chicxulub'))
);

create unique index profiles_username_lower_uidx
  on public.profiles (lower(username))
  where username is not null;

create table public.ships (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.profiles (id) on delete cascade,
  name text not null,
  class text not null default 'cangrejo',
  hull_integrity smallint not null default 100,
  max_hull smallint not null default 100,
  fuel smallint not null default 100,
  max_fuel smallint not null default 100,
  credits bigint not null default 0,
  created_at timestamptz not null default now(),
  constraint ships_one_per_player unique (player_id),
  constraint ships_name_valid check (
    name = btrim(name)
    and char_length(name) between 1 and 30
    and name ~ '^[[:alnum:]][[:alnum:] ]{0,29}$'
  ),
  constraint ships_class_valid check (class in ('cangrejo')),
  constraint ships_hull_valid check (max_hull between 1 and 1000 and hull_integrity between 0 and max_hull),
  constraint ships_fuel_valid check (max_fuel between 1 and 1000 and fuel between 0 and max_fuel),
  constraint ships_credits_nonnegative check (credits >= 0)
);

alter table public.profiles enable row level security;
alter table public.ships enable row level security;

create policy profiles_select_own
  on public.profiles for select to authenticated
  using ((select auth.uid()) = id);

create policy ships_select_own
  on public.ships for select to authenticated
  using ((select auth.uid()) = player_id);

create policy ships_insert_own
  on public.ships for insert to authenticated
  with check ((select auth.uid()) = player_id);

-- Explicit grants are required for Data API access; RLS separately limits rows.
grant usage on schema public to authenticated;
grant select on table public.profiles to authenticated;
grant select, insert on table public.ships to authenticated;

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  requested_username text;
begin
  requested_username := nullif(lower(btrim(new.raw_user_meta_data ->> 'username')), '');
  insert into public.profiles (id, username) values (new.id, requested_username);
  return new;
end;
$$;

revoke all on function public.handle_new_user() from public, anon, authenticated;

drop trigger if exists on_auth_user_created on auth.users;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

create or replace function public.create_ship(p_ship_name text)
returns public.ships
language plpgsql
security invoker
set search_path = ''
as $$
declare
  current_player_id uuid;
  clean_ship_name text;
  created_ship public.ships;
begin
  current_player_id := auth.uid();
  if current_player_id is null then
    raise exception 'AUTHENTICATION_REQUIRED' using errcode = '42501';
  end if;

  clean_ship_name := btrim(p_ship_name);
  if clean_ship_name is null
     or char_length(clean_ship_name) not between 1 and 30
     or clean_ship_name !~ '^[[:alnum:]][[:alnum:] ]{0,29}$' then
    raise exception 'INVALID_SHIP_NAME' using errcode = '22023';
  end if;

  insert into public.ships (player_id, name)
  values (current_player_id, clean_ship_name)
  returning * into created_ship;

  return created_ship;
exception
  when unique_violation then
    raise exception 'SHIP_ALREADY_EXISTS' using errcode = '23505';
end;
$$;

revoke all on function public.create_ship(text) from public, anon;
grant execute on function public.create_ship(text) to authenticated;
