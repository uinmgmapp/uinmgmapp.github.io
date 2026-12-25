-- Facility > Sites gets eGRC Facility Management's site details. Name, code, type, status, address and map point
-- stay in core Admin (shared master data); the profile below is kept by Facility.
create table ops.site_profiles (
  site_id         uuid primary key references ops.sites(id) on delete cascade,
  criticality     text check (criticality in ('Critical', 'High', 'Medium', 'Low')),
  manager_id      uuid references people.employees(id) on delete set null,
  description     text,
  ownership       text check (ownership in ('Owned', 'Leased', 'Co-location', 'Third-party managed', 'Shared / serviced office')),
  landlord        text,
  lease_end       date,
  floor_area      numeric check (floor_area >= 0),
  floors          text,
  people_count    integer check (people_count >= 0),
  hours           text,
  measures        text[] not null default '{}',
  last_drill      date,
  last_inspection date,
  contacts        jsonb not null default '[]',
  notes           text,
  updated_at      timestamptz not null default now(),
  updated_by      uuid references people.employees(id)
);
alter table ops.site_profiles enable row level security;
create policy read_site_profiles on ops.site_profiles for select to authenticated using ((select app.is_fac()));
grant select on ops.site_profiles to authenticated;
create or replace function audit.track_site_profile() returns trigger
language plpgsql security definer set search_path = '' as $$
declare j jsonb := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
begin
  perform audit.write('ops.site_profiles', j ->> 'site_id', lower(tg_op),
    case when tg_op = 'INSERT' then null else to_jsonb(old) end, case when tg_op = 'DELETE' then null else to_jsonb(new) end);
  return coalesce(new, old);
end $$;
create trigger track after insert or update or delete on ops.site_profiles for each row execute function audit.track_site_profile();

-- starting values copied once from eGRC's site records (criticality, ownership, security measures, last drill)
insert into ops.site_profiles (site_id, criticality, ownership, measures, last_drill)
select s.id, v.c, v.o, v.m, v.dr from (values
  ('mxzihc2b4ag9ci','High','Leased','{}'::text[],null::date), ('mxzihc2b4ulquu','Critical','Leased','{}',null), ('mxzihc2b920yrn','High','Leased','{}',null),
  ('mxzihc2bczwdoa','Medium','Leased','{}',null), ('mxzihc2bebb82w','High','Third-party managed','{}',null), ('mxzihc2bfepnwa','Medium','Leased','{}',null),
  ('mxzihc2bksxvmg','Medium','Leased','{}',null), ('mxzihc2bkxsa0p','Medium','Leased','{}',null), ('mxzihc2blv4rrj','High','Third-party managed','{}',null),
  ('mxzihc2bphg5iu','High','Leased','{"Access card","CCTV","Guards","Visitor registration","Locked server room","Fire detection / suppression","UPS","Generator","Flood protection","Environmental monitoring","Clean desk"}','2026-11-07'),
  ('mxzihc2bq27g6r','Medium','Leased','{}',null), ('mxzihc2bs31o58','High','Leased','{}',null), ('mxzihc2bt3pdjn','High','Third-party managed','{}',null),
  ('mxzihc2c2ge09p','Critical','Third-party managed','{}',null), ('mxzihc2c33pwle','High','Third-party managed','{}',null), ('mxzihc2c3skwum','High','Third-party managed','{}',null),
  ('mxzihc2c6bu1ny','High','Third-party managed','{}',null), ('mxzihc2cawsr9i','High','Third-party managed','{}',null), ('mxzihc2cd4v1ff','High','Third-party managed','{}',null),
  ('mxzihc2ceo2ww5','High','Third-party managed','{}',null), ('mxzihc2cf1omy8','High','Third-party managed','{}',null), ('mxzihc2cg5q1e1','High','Third-party managed','{}',null),
  ('mxzihc2ch6ifh9','High','Third-party managed','{}',null), ('mxzihc2chuzxep','High','Third-party managed','{}',null), ('mxzihc2cm9gwxl','High','Third-party managed','{}',null),
  ('mxzihc2cmiff47','High','Third-party managed','{}',null), ('mxzihc2cmldji1','High','Third-party managed','{}',null), ('mxzihc2cslh1s3','High','Third-party managed','{}',null),
  ('mxzihc2cv83njy','High','Third-party managed','{}',null), ('mxzihc2cxkd2ac','High','Third-party managed','{}',null)
) v(eid, c, o, m, dr) join ops.sites s on s.egrc_id = v.eid
on conflict (site_id) do nothing;

-- every site with its shared details, its Facility profile and what Facility tracks there
create or replace function public.fac_site_details()
returns table (id uuid, code text, name text, name_th text, site_type text, status text, active boolean, unit_name text,
  address text, province text, postcode text, country text, lat double precision, lng double precision,
  criticality text, manager_id uuid, manager_name text, description text, ownership text, landlord text, lease_end date,
  floor_area numeric, floors text, people_count integer, hours text, measures text[], last_drill date, last_inspection date,
  contacts jsonb, notes text, visitors_in integer, keys_out integer, checkpoints integer)
language sql stable security definer set search_path = '' as $$
  select s.id, s.code, s.name, s.name_th, s.site_type, s.status, s.active, u.name,
    s.address, s.province, s.postcode, s.country, s.lat, s.lng,
    p.criticality, p.manager_id, app.person_name(p.manager_id), p.description, p.ownership, p.landlord, p.lease_end,
    p.floor_area, p.floors, p.people_count, p.hours, coalesce(p.measures, '{}'), p.last_drill, p.last_inspection,
    coalesce(p.contacts, '[]'), p.notes,
    (select count(*) from ops.visitors v where v.site_id = s.id and v.status = 'in')::int,
    (select count(*) from ops.keys k where k.site_id = s.id and k.status = 'issued')::int,
    (select count(*) from ops.checkpoints c where c.site_id = s.id and c.active)::int
  from ops.sites s left join ops.site_profiles p on p.site_id = s.id left join people.units u on u.id = s.unit_id
  where app.is_fac() order by s.code;
$$;

create or replace function public.fac_site_save(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); sid uuid := (p->>'site_id')::uuid; c jsonb;
begin
  if not exists (select 1 from ops.sites where id = sid) then raise exception 'Choose a site.'; end if;
  if jsonb_typeof(coalesce(p->'contacts', '[]')) <> 'array' then raise exception 'Contacts must be a list.'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('name', left(trim(x->>'name'), 120), 'role', left(trim(coalesce(x->>'role', '')), 120), 'phone', left(trim(coalesce(x->>'phone', '')), 40))), '[]')
    into c from jsonb_array_elements(coalesce(p->'contacts', '[]')) x where coalesce(trim(x->>'name'), '') <> '';
  insert into ops.site_profiles (site_id, criticality, manager_id, description, ownership, landlord, lease_end, floor_area, floors, people_count,
    hours, measures, last_drill, last_inspection, contacts, notes, updated_at, updated_by)
  values (sid, nullif(p->>'criticality', ''), nullif(p->>'manager_id', '')::uuid, nullif(trim(p->>'description'), ''), nullif(p->>'ownership', ''),
    nullif(trim(p->>'landlord'), ''), nullif(p->>'lease_end', '')::date, nullif(p->>'floor_area', '')::numeric, nullif(trim(p->>'floors'), ''),
    nullif(p->>'people_count', '')::int, nullif(trim(p->>'hours'), ''),
    coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(p->'measures', '[]')) x), '{}'),
    nullif(p->>'last_drill', '')::date, nullif(p->>'last_inspection', '')::date, c, nullif(trim(p->>'notes'), ''), now(), me)
  on conflict (site_id) do update set criticality = excluded.criticality, manager_id = excluded.manager_id, description = excluded.description,
    ownership = excluded.ownership, landlord = excluded.landlord, lease_end = excluded.lease_end, floor_area = excluded.floor_area,
    floors = excluded.floors, people_count = excluded.people_count, hours = excluded.hours, measures = excluded.measures,
    last_drill = excluded.last_drill, last_inspection = excluded.last_inspection, contacts = excluded.contacts, notes = excluded.notes,
    updated_at = now(), updated_by = me;
end $$;

revoke execute on function public.fac_site_details(), public.fac_site_save(jsonb) from public, anon;
grant execute on function public.fac_site_details(), public.fac_site_save(jsonb) to authenticated;
