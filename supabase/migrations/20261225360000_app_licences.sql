-- App licences (a mock of selling the workplace as SaaS; the user asked on 25 Dec 2026).
-- Each Functional App, with the Self Apps it serves, needs an active licence. Without one the app and its Self Apps
-- are hidden from staff (portal, field app, Employee portal) and the app's site says it is not licensed.
-- Workplace core (portal, Admin, field app, Employee portal, Report an incident, My phone, Profile) is always on.
-- Nothing is deleted when a licence ends; turning it on again brings everything back.
-- This is a mock: there is no payment, and the server does not refuse calls for unlicensed apps.
create table app.licences (
  app        text primary key check (app in ('egrc', 'hr', 'facility', 'assets', 'it', 'training', 'procurement', 'suppliers', 'bizdev', 'projects')),
  plan       text not null default 'standard' check (plan in ('trial', 'standard', 'enterprise')),
  licence_key text not null,
  seats      int check (seats is null or seats between 1 and 100000),
  starts_on  date not null default (now() at time zone 'Asia/Bangkok')::date,
  ends_on    date,
  active     boolean not null default true,
  note       text,
  updated_by uuid references people.employees(id) on delete set null,
  updated_at timestamptz not null default now()
);
create trigger touch before update on app.licences for each row execute function app.touch();
alter table app.licences enable row level security;

create or replace function app.licence_key() returns text language sql volatile set search_path = '' as $$
  select 'UIN-' || upper(substr(md5(random()::text), 1, 4)) || '-' || upper(substr(md5(random()::text), 1, 4)) || '-' || upper(substr(md5(random()::text), 1, 4));
$$;

-- Everything in use today is licensed for a year, so nothing disappears.
insert into app.licences (app, plan, licence_key, ends_on)
select a, 'standard', app.licence_key(), ((now() at time zone 'Asia/Bangkok')::date + interval '1 year')::date
from unnest(array['egrc', 'hr', 'facility', 'assets', 'it', 'training', 'procurement', 'suppliers', 'bizdev', 'projects']) a
on conflict (app) do nothing;

-- The apps whose licence is valid today.
create or replace function app.licensed_apps() returns text[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(l.app order by l.app), '{}') from app.licences l
  where l.active and l.starts_on <= (now() at time zone 'Asia/Bangkok')::date
    and (l.ends_on is null or l.ends_on >= (now() at time zone 'Asia/Bangkok')::date);
$$;
create or replace function public.licensed_apps() returns text[]
language sql stable security definer set search_path = '' as $$ select app.licensed_apps() where auth.uid() is not null; $$;

-- Admin's list: each licence with its state and how many people have access to the app (seats used).
create or replace function public.admin_licences() returns table (app text, plan text, licence_key text, seats int, starts_on date, ends_on date, active boolean, note text,
  state text, seats_used int, updated_by_name text, updated_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select l.app, l.plan, l.licence_key, l.seats, l.starts_on, l.ends_on, l.active, l.note,
    case when not l.active then 'off' when l.starts_on > (now() at time zone 'Asia/Bangkok')::date then 'future'
         when l.ends_on is not null and l.ends_on < (now() at time zone 'Asia/Bangkok')::date then 'expired'
         when l.ends_on is not null and l.ends_on < (now() at time zone 'Asia/Bangkok')::date + 30 then 'ending' else 'active' end,
    (select count(distinct a.employee_id) from people.access a join people.employees e on e.id = a.employee_id and e.status = 'active'
      where (l.app = 'egrc' and a.platform = 'portal' and a.role = 'grc') or (l.app <> 'egrc' and a.platform = l.app))::int,
    app.person_name(l.updated_by), l.updated_at
  from app.licences l where app.is_admin() order by l.app;
$$;

create or replace function public.admin_licence_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); l app.licences;
begin
  perform app.need_mfa();
  if coalesce(p->>'plan', 'standard') not in ('trial', 'standard', 'enterprise') then raise exception 'Unknown plan.'; end if;
  if nullif(p->>'ends_on', '') is not null and nullif(p->>'starts_on', '') is not null and (p->>'ends_on')::date < (p->>'starts_on')::date then
    raise exception 'The end date is before the start date.'; end if;
  insert into app.licences (app, plan, licence_key, seats, starts_on, ends_on, active, note, updated_by)
  values (p->>'app', coalesce(p->>'plan', 'standard'), coalesce(nullif(trim(p->>'licence_key'), ''), app.licence_key()), nullif(p->>'seats', '')::int,
    coalesce(nullif(p->>'starts_on', '')::date, (now() at time zone 'Asia/Bangkok')::date), nullif(p->>'ends_on', '')::date, true, nullif(trim(p->>'note'), ''), me)
  on conflict (app) do update set plan = excluded.plan, licence_key = excluded.licence_key, seats = excluded.seats, starts_on = excluded.starts_on,
    ends_on = excluded.ends_on, active = true, note = excluded.note, updated_by = me
  returning * into l;
  perform audit.write('app.licences', l.app, 'licence saved', null, to_jsonb(l) - 'licence_key');
  return to_jsonb(l);
end $$;

create or replace function public.admin_licence_off(p_app text, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); l app.licences;
begin
  perform app.need_mfa();
  if coalesce(trim(p_note), '') = '' then raise exception 'Say why the licence is turned off.'; end if;
  update app.licences set active = false, note = trim(p_note), updated_by = me where app = p_app returning * into l;
  if l.app is null then raise exception 'Licence not found.'; end if;
  perform audit.write('app.licences', l.app, 'licence turned off', null, to_jsonb(l) - 'licence_key');
  return to_jsonb(l);
end $$;

-- whoami also says which apps are licensed, so every app can hide what is not.
do $w$
declare def text := pg_get_functiondef('public.whoami()'::regprocedure);
  a text := $a$    'reports', (select count(*) from people.employees r where r.supervisor_id = emp.id and r.status = 'active'));$a$;
  b text := $a$    'reports', (select count(*) from people.employees r where r.supervisor_id = emp.id and r.status = 'active'),
    'apps', to_jsonb(app.licensed_apps()));$a$;
begin
  if position('licensed_apps' in def) > 0 then return; end if;
  if position(a in def) = 0 then raise exception 'whoami changed'; end if;
  execute replace(def, a, b);
end $w$;

revoke all on function app.licensed_apps(), app.licence_key() from public, anon;
revoke all on function public.licensed_apps(), public.admin_licences(), public.admin_licence_save(jsonb), public.admin_licence_off(text, text) from public, anon;
grant execute on function public.licensed_apps(), public.admin_licences(), public.admin_licence_save(jsonb), public.admin_licence_off(text, text) to authenticated;
