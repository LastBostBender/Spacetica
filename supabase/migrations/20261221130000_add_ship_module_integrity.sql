alter table public.ship_modules
  add column integrity numeric(5,2) not null default 100.00,
  add constraint ship_modules_integrity_range
    check (integrity >= 0.00 and integrity <= 100.00);

update public.ship_modules
set integrity = 100.00
where module_code in (
  select module_code
  from public.ship_module_catalog
  where generation = 1
);

create or replace view public.ship_hull_integrity
with (security_invoker = true)
as
select
  s.id as ship_id,
  count(sm.id)::integer as installed_module_count,
  avg(sm.integrity)::numeric(5,2) as hull_integrity
from public.ships s
left join public.ship_modules sm on sm.ship_id = s.id
group by s.id;

grant select on public.ship_hull_integrity to authenticated;

notify pgrst, 'reload schema';
