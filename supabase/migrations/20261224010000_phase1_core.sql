-- =====================================================================
-- uinmgm core, phase 1: employees, units, platform access, sites,
-- attendance punches, leave requests, append-only audit log.
--
-- Design
--  * Tables live in schemas that the Data API does not expose
--    (people, ops, audit, outbox, app). The apps read through
--    security_invoker views in public (row rules still apply) and write
--    only through public functions that check who is calling.
--  * Every person is an employee row. Access to each platform is a row in
--    people.access. Admin is the platform 'admin'.
--  * Field check-ins work with a password session (aal1). Approvals,
--    voids and admin changes need MFA (aal2).
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

create schema if not exists app;
create schema if not exists people;
create schema if not exists ops;
create schema if not exists audit;
create schema if not exists outbox;

-- ---------- people ----------
create table people.units (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  name       text not null,
  name_th    text,
  parent_id  uuid references people.units(id) on delete set null,
  active     boolean not null default true,
  created_at timestamptz not null default now()
);
create index on people.units (parent_id);

create table people.employees (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid unique references auth.users(id) on delete set null,
  employee_no   text unique,
  full_name     text not null,
  full_name_th  text,
  email         text not null unique check (email = lower(email)),
  phone         text,
  unit_id       uuid references people.units(id) on delete set null,
  position      text,
  supervisor_id uuid references people.employees(id) on delete set null,
  status        text not null default 'invited' check (status in ('invited', 'active', 'left')),
  joined_on     date,
  left_on       date,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  check (supervisor_id is distinct from id)
);
create index on people.employees (supervisor_id);
create index on people.employees (unit_id);

create table people.access (
  employee_id uuid not null references people.employees(id) on delete cascade,
  platform    text not null check (platform in ('portal', 'field', 'it', 'procurement', 'bizdev', 'admin')),
  role        text not null,
  granted_by  uuid references people.employees(id) on delete set null,
  granted_at  timestamptz not null default now(),
  primary key (employee_id, platform)
);

create table people.leave_types (
  code        text primary key,
  name        text not null,
  name_th     text,
  sensitive   boolean not null default false,   -- reason is health data (sick leave)
  annual_days numeric(5,1),
  active      boolean not null default true
);
insert into people.leave_types (code, name, name_th, sensitive, annual_days) values
  ('annual',   'Annual leave',   'ลาพักร้อน', false, 6),
  ('sick',     'Sick leave',     'ลาป่วย',    true,  30),
  ('personal', 'Personal leave', 'ลากิจ',     false, 3)
on conflict (code) do nothing;

create table people.leave_requests (
  id                uuid primary key,                 -- made on the phone, so a retry never doubles
  employee_id       uuid not null references people.employees(id) on delete cascade,
  leave_type        text not null references people.leave_types(code),
  start_date        date not null,
  end_date          date not null,
  part              text not null default 'full' check (part in ('full', 'am', 'pm')),
  days              numeric(5,1) not null,
  reason            text,
  status            text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  decided_by        uuid references people.employees(id) on delete set null,
  decided_at        timestamptz,
  decision_note     text,
  client_created_at timestamptz,
  created_at        timestamptz not null default now(),
  check (end_date >= start_date),
  check (part = 'full' or start_date = end_date)
);
create index on people.leave_requests (employee_id, start_date desc);
create index on people.leave_requests (status) where status = 'pending';

-- ---------- ops ----------
create table ops.sites (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  name       text not null,
  name_th    text,
  lat        double precision check (lat between -90 and 90),
  lng        double precision check (lng between -180 and 180),
  radius_m   integer not null default 150 check (radius_m between 20 and 5000),
  gate_code  text not null unique default upper(substr(encode(extensions.gen_random_bytes(6), 'hex'), 1, 8)),
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

create table ops.site_members (
  site_id     uuid not null references ops.sites(id) on delete cascade,
  employee_id uuid not null references people.employees(id) on delete cascade,
  primary key (site_id, employee_id)
);
create index on ops.site_members (employee_id);

create table ops.punches (
  id           uuid primary key,                     -- made on the phone
  employee_id  uuid not null references people.employees(id) on delete cascade,
  kind         text not null check (kind in ('in', 'out')),
  site_id      uuid references ops.sites(id) on delete set null,
  method       text not null check (method in ('gps', 'code', 'none')),
  lat          double precision,
  lng          double precision,
  accuracy_m   double precision,
  distance_m   double precision,
  inside_fence boolean not null default false,
  device_time  timestamptz not null,
  received_at  timestamptz not null default now(),
  offline      boolean not null default false,
  note         text,
  voided       boolean not null default false,
  voided_by    uuid references people.employees(id) on delete set null,
  voided_at    timestamptz,
  void_reason  text
);
create index on ops.punches (employee_id, device_time desc);
create index on ops.punches (site_id, device_time desc);

-- ---------- outbox (events for eGRC, used from phase 2) ----------
create table outbox.events (
  event_id    uuid primary key default gen_random_uuid(),
  type        text not null,
  version     integer not null default 1,
  source      text not null,
  occurred_at timestamptz not null default now(),
  subject     jsonb not null,
  data        jsonb not null default '{}'::jsonb,
  sent_at     timestamptz
);
create index on outbox.events (occurred_at) where sent_at is null;

-- ---------- audit: append only, hash chained ----------
create table audit.log (
  id        bigint generated always as identity primary key,
  at        timestamptz not null default now(),
  actor     uuid,                 -- auth user
  entity    text not null,
  entity_id text not null,
  action    text not null,
  old       jsonb,
  new       jsonb,
  prev_hash text,
  hash      text not null
);

create or replace function audit.write(p_entity text, p_entity_id text, p_action text, p_old jsonb, p_new jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare prev text; h text; ts timestamptz := clock_timestamp();
begin
  perform pg_advisory_xact_lock(hashtext('audit.log'));
  select l.hash into prev from audit.log l order by l.id desc limit 1;
  h := encode(extensions.digest(coalesce(prev, '') || '|' || ts::text || '|' || coalesce(auth.uid()::text, '') || '|' ||
        p_entity || '|' || p_entity_id || '|' || p_action || '|' || coalesce(p_old::text, '') || '|' || coalesce(p_new::text, ''), 'sha256'), 'hex');
  insert into audit.log (at, actor, entity, entity_id, action, old, new, prev_hash, hash)
  values (ts, auth.uid(), p_entity, p_entity_id, p_action, p_old, p_new, prev, h);
end $$;

create or replace function audit.no_change() returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'The audit log cannot be changed.';
end $$;
create trigger audit_log_frozen before update or delete or truncate on audit.log
  for each statement execute function audit.no_change();

create or replace function audit.track() returns trigger language plpgsql security definer set search_path = '' as $$
declare j jsonb; k text;
begin
  j := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
  k := case when tg_table_name = 'access' then (j ->> 'employee_id') || '/' || (j ->> 'platform') else j ->> 'id' end;
  perform audit.write(tg_table_schema || '.' || tg_table_name, k, lower(tg_op),
    case when tg_op = 'INSERT' then null else to_jsonb(old) end,
    case when tg_op = 'DELETE' then null else to_jsonb(new) end);
  return coalesce(new, old);
end $$;

create trigger track after insert or update or delete on people.employees   for each row execute function audit.track();
create trigger track after insert or update or delete on people.access      for each row execute function audit.track();
create trigger track after update or delete on people.leave_requests        for each row execute function audit.track();
create trigger track after update or delete on ops.punches                  for each row execute function audit.track();
create trigger track after insert or update or delete on ops.sites          for each row execute function audit.track();

create or replace function app.touch() returns trigger language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;
create trigger touch before update on people.employees for each row execute function app.touch();

-- ---------- owner (first admin) ----------
create table app.owner (
  singleton  boolean primary key default true check (singleton),
  user_id    uuid not null references auth.users(id) on delete cascade,
  claimed_at timestamptz not null default now()
);

-- ---------- helpers ----------
create or replace function app.me() returns uuid
language sql stable security definer set search_path = '' as $$
  select e.id from people.employees e
  where e.user_id = (select auth.uid()) and e.status = 'active';
$$;

create or replace function app.aal2() returns boolean
language sql stable set search_path = '' as $$
  select coalesce((select auth.jwt()) ->> 'aal', '') = 'aal2';
$$;

create or replace function app.has_access(p_platform text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from people.access a where a.employee_id = app.me() and a.platform = p_platform);
$$;

create or replace function app.is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select app.has_access('admin');
$$;

-- direct reports only, or an admin
create or replace function app.manages(p_employee uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_admin() or exists (
    select 1 from people.employees e where e.id = p_employee and e.supervisor_id = app.me() and e.supervisor_id is not null);
$$;

create or replace function app.need_mfa() returns void
language plpgsql stable set search_path = '' as $$
begin
  if not app.aal2() then raise exception 'This step needs two-step sign-in (MFA).' using errcode = '42501'; end if;
end $$;

-- ---------- grants: no direct writes; reads through views under RLS ----------
revoke all on all tables in schema people, ops, audit, outbox, app from anon, authenticated;
grant usage on schema people, ops to authenticated;
grant usage on schema app to authenticated;
grant select on people.units, people.employees, people.access, people.leave_types, people.leave_requests,
                ops.site_members, ops.punches to authenticated;
grant select (id, code, name, name_th, lat, lng, radius_m, active, created_at) on ops.sites to authenticated;
revoke execute on all functions in schema app, audit from public, anon;
grant execute on function app.me(), app.aal2(), app.has_access(text), app.is_admin(), app.manages(uuid) to authenticated;

alter table people.units          enable row level security;
alter table people.employees      enable row level security;
alter table people.access         enable row level security;
alter table people.leave_types    enable row level security;
alter table people.leave_requests enable row level security;
alter table ops.sites             enable row level security;
alter table ops.site_members      enable row level security;
alter table ops.punches           enable row level security;
alter table outbox.events         enable row level security;
alter table audit.log             enable row level security;
alter table app.owner             enable row level security;

create policy read_units on people.units for select to authenticated using ((select app.me()) is not null);
create policy read_types on people.leave_types for select to authenticated using ((select app.me()) is not null);
create policy read_employees on people.employees for select to authenticated using (
  user_id = (select auth.uid()) or (select app.is_admin()) or supervisor_id = (select app.me()));
create policy read_access on people.access for select to authenticated using (
  employee_id = (select app.me()) or (select app.is_admin()));
create policy read_leave on people.leave_requests for select to authenticated using (
  employee_id = (select app.me()) or (select app.is_admin())
  or employee_id in (select e.id from people.employees e where e.supervisor_id = (select app.me())));
create policy read_sites on ops.sites for select to authenticated using ((select app.me()) is not null);
create policy read_site_members on ops.site_members for select to authenticated using (
  employee_id = (select app.me()) or (select app.is_admin()));
create policy read_punches on ops.punches for select to authenticated using (
  employee_id = (select app.me()) or (select app.is_admin())
  or employee_id in (select e.id from people.employees e where e.supervisor_id = (select app.me())));

-- ---------- public views (row rules of the tables apply) ----------
create view public.units with (security_invoker = on) as
  select id, code, name, name_th, parent_id, active from people.units;
create view public.leave_types with (security_invoker = on) as
  select code, name, name_th, sensitive, annual_days from people.leave_types where active;
create view public.sites with (security_invoker = on) as
  select id, code, name, name_th, lat, lng, radius_m, active from ops.sites;
create view public.my_sites with (security_invoker = on) as
  select s.id, s.code, s.name, s.name_th, s.lat, s.lng, s.radius_m
  from ops.sites s join ops.site_members m on m.site_id = s.id
  where m.employee_id = (select app.me()) and s.active;
create view public.employees with (security_invoker = on) as
  select e.id, e.employee_no, e.full_name, e.full_name_th, e.email, e.phone, e.unit_id, e.position,
         e.supervisor_id, e.status, e.joined_on, e.left_on, (e.user_id is not null) as has_account
  from people.employees e;
create view public.access with (security_invoker = on) as
  select employee_id, platform, role, granted_at from people.access;
create view public.leave_requests with (security_invoker = on) as
  select r.id, r.employee_id, e.full_name as employee_name, r.leave_type, r.start_date, r.end_date, r.part, r.days,
         r.reason, r.status, r.decided_by, r.decided_at, r.decision_note, r.created_at
  from people.leave_requests r join people.employees e on e.id = r.employee_id;
create view public.punches with (security_invoker = on) as
  select p.id, p.employee_id, e.full_name as employee_name, p.kind, p.site_id, s.name as site_name, p.method,
         p.accuracy_m, p.distance_m, p.inside_fence, p.device_time, p.received_at, p.offline, p.note,
         p.voided, p.void_reason
  from ops.punches p join people.employees e on e.id = p.employee_id left join ops.sites s on s.id = p.site_id;

revoke all on public.units, public.leave_types, public.sites, public.my_sites, public.employees, public.access,
              public.leave_requests, public.punches from anon;
grant select on public.units, public.leave_types, public.sites, public.my_sites, public.employees, public.access,
              public.leave_requests, public.punches to authenticated;

-- ---------- public functions ----------

-- Called after sign-in. Links the account to its employee row by email, and
-- makes the very first person who signs in with MFA the owner and admin.
create or replace function public.whoami() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); mail text := lower(coalesce((select auth.jwt()) ->> 'email', '')); emp people.employees;
begin
  if uid is null then raise exception 'Not signed in.'; end if;
  select * into emp from people.employees where user_id = uid;
  if not found and mail <> '' then
    update people.employees set user_id = uid, status = case when status = 'invited' then 'active' else status end
      where email = mail and user_id is null and status <> 'left'
      returning * into emp;
  end if;
  if emp.id is null and app.aal2() and not exists (select 1 from app.owner) then
    insert into app.owner (user_id) values (uid);
    insert into people.employees (user_id, full_name, email, status)
      values (uid, coalesce(nullif(split_part(mail, '@', 1), ''), 'Owner'), mail, 'active') returning * into emp;
    insert into people.access (employee_id, platform, role) values
      (emp.id, 'admin', 'admin'), (emp.id, 'portal', 'member'), (emp.id, 'field', 'supervisor');
  end if;
  return jsonb_build_object(
    'user_id', uid,
    'aal', coalesce((select auth.jwt()) ->> 'aal', 'aal1'),
    'owner_claimed', exists (select 1 from app.owner),
    'employee', case when emp.id is null then null else jsonb_build_object(
        'id', emp.id, 'full_name', emp.full_name, 'full_name_th', emp.full_name_th, 'email', emp.email,
        'employee_no', emp.employee_no, 'position', emp.position, 'unit_id', emp.unit_id, 'status', emp.status) end,
    'access', coalesce((select jsonb_object_agg(a.platform, a.role) from people.access a
                        where a.employee_id = emp.id and emp.status = 'active'), '{}'::jsonb),
    'reports', (select count(*) from people.employees r where r.supervisor_id = emp.id and r.status = 'active'));
end $$;

-- distance in metres between two points
create or replace function app.metres(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision)
returns double precision language sql immutable set search_path = '' as $$
  select 2 * 6371000 * asin(sqrt(power(sin(radians(lat2 - lat1) / 2), 2)
       + cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2)));
$$;

-- Check in or out. Safe to send again: the same id is stored once.
create or replace function public.punch(
  p_id uuid, p_kind text, p_device_time timestamptz,
  p_site uuid default null, p_lat double precision default null, p_lng double precision default null,
  p_accuracy double precision default null, p_gate_code text default null,
  p_offline boolean default false, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); s ops.sites; d double precision; inside boolean := false; how text := 'none'; r ops.punches;
begin
  if me is null or not app.has_access('field') then raise exception 'You do not have access to the field app.' using errcode = '42501'; end if;
  select * into r from ops.punches where id = p_id;
  if found then
    if r.employee_id <> me then raise exception 'This entry belongs to someone else.' using errcode = '42501'; end if;
    return to_jsonb(r);
  end if;
  if p_kind not in ('in', 'out') then raise exception 'Unknown punch type.'; end if;
  if p_device_time > now() + interval '10 minutes' then raise exception 'The phone clock is ahead of the server. Check the phone time.'; end if;
  if p_device_time < now() - interval '14 days' then raise exception 'This entry is more than 14 days old. Ask your supervisor to record it.'; end if;

  if nullif(trim(p_gate_code), '') is not null then
    select * into s from ops.sites where gate_code = upper(trim(p_gate_code)) and active;
    if not found then raise exception 'That site code is not right.'; end if;
    inside := true; how := 'code';
  elsif p_site is not null then
    select * into s from ops.sites where id = p_site and active;
    if not found then raise exception 'Unknown site.'; end if;
  end if;

  if p_lat is not null and p_lng is not null then
    if s.id is null then  -- nearest of my sites
      select x.* into s from ops.sites x join ops.site_members m on m.site_id = x.id
       where m.employee_id = me and x.active and x.lat is not null
       order by app.metres(p_lat, p_lng, x.lat, x.lng) limit 1;
    end if;
    if s.id is not null and s.lat is not null then
      d := app.metres(p_lat, p_lng, s.lat, s.lng);
      if how <> 'code' then
        inside := d <= s.radius_m + least(coalesce(p_accuracy, 0), 100);
        how := 'gps';
      end if;
    end if;
  end if;

  insert into ops.punches (id, employee_id, kind, site_id, method, lat, lng, accuracy_m, distance_m, inside_fence,
                           device_time, offline, note)
  values (p_id, me, p_kind, s.id, how, p_lat, p_lng, p_accuracy, round(d::numeric, 1), inside,
          p_device_time, coalesce(p_offline, false), left(p_note, 500))
  returning * into r;
  return to_jsonb(r) - 'lat' - 'lng';
end $$;

-- Working days between two dates (Mon to Fri). Public holidays come later.
create or replace function app.workdays(p_start date, p_end date) returns numeric
language sql immutable set search_path = '' as $$
  select count(*)::numeric from generate_series(p_start, p_end, interval '1 day') g(d)
  where extract(isodow from g.d) < 6;
$$;

create or replace function public.request_leave(
  p_id uuid, p_type text, p_start date, p_end date, p_part text default 'full',
  p_reason text default null, p_client_created_at timestamptz default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r people.leave_requests; n numeric;
begin
  if me is null then raise exception 'Your account is not active yet.' using errcode = '42501'; end if;
  select * into r from people.leave_requests where id = p_id;
  if found then
    if r.employee_id <> me then raise exception 'This request belongs to someone else.' using errcode = '42501'; end if;
    return to_jsonb(r);
  end if;
  if not exists (select 1 from people.leave_types where code = p_type and active) then raise exception 'Unknown leave type.'; end if;
  if p_end < p_start then raise exception 'The end date is before the start date.'; end if;
  if p_end - p_start > 60 then raise exception 'A request can cover at most 60 days.'; end if;
  if exists (select 1 from people.leave_requests x where x.employee_id = me and x.status in ('pending', 'approved')
             and daterange(x.start_date, x.end_date, '[]') && daterange(p_start, p_end, '[]')
             and (x.part = 'full' or p_part = 'full' or x.part = p_part)) then
    raise exception 'You already have leave on one of these days.';
  end if;
  n := case when coalesce(p_part, 'full') = 'full' then app.workdays(p_start, p_end) else 0.5 end;
  if n = 0 then raise exception 'These dates are all weekend days.'; end if;
  insert into people.leave_requests (id, employee_id, leave_type, start_date, end_date, part, days, reason, client_created_at)
  values (p_id, me, p_type, p_start, p_end, coalesce(p_part, 'full'), n, left(p_reason, 1000), p_client_created_at)
  returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.cancel_leave(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r people.leave_requests;
begin
  update people.leave_requests set status = 'cancelled'
   where id = p_id and employee_id = app.me() and status = 'pending' returning * into r;
  if not found then raise exception 'Only your own pending requests can be cancelled.'; end if;
  return to_jsonb(r);
end $$;

create or replace function public.decide_leave(p_id uuid, p_decision text, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r people.leave_requests;
begin
  perform app.need_mfa();
  if p_decision not in ('approved', 'rejected') then raise exception 'Choose approve or reject.'; end if;
  select * into r from people.leave_requests where id = p_id for update;
  if not found then raise exception 'Request not found.'; end if;
  if r.employee_id = me then raise exception 'You cannot decide your own request.' using errcode = '42501'; end if;
  if not app.manages(r.employee_id) then raise exception 'Only their supervisor or an admin can decide this.' using errcode = '42501'; end if;
  if r.status <> 'pending' then raise exception 'This request was already %.', r.status; end if;
  update people.leave_requests set status = p_decision, decided_by = me, decided_at = now(), decision_note = left(p_note, 500)
   where id = p_id returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.void_punch(p_id uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r ops.punches;
begin
  perform app.need_mfa();
  if nullif(trim(p_reason), '') is null then raise exception 'Give a reason.'; end if;
  select * into r from ops.punches where id = p_id for update;
  if not found then raise exception 'Entry not found.'; end if;
  if r.employee_id = me then raise exception 'You cannot void your own entry.' using errcode = '42501'; end if;
  if not app.manages(r.employee_id) then raise exception 'Only their supervisor or an admin can do this.' using errcode = '42501'; end if;
  update ops.punches set voided = true, voided_by = me, voided_at = now(), void_reason = left(p_reason, 500)
   where id = p_id returning * into r;
  return to_jsonb(r) - 'lat' - 'lng';
end $$;

-- ---------- admin functions (admin + MFA) ----------
create or replace function app.need_admin() returns uuid
language plpgsql stable security definer set search_path = '' as $$
begin
  perform app.need_mfa();
  if not app.is_admin() then raise exception 'Only an admin can do this.' using errcode = '42501'; end if;
  return app.me();
end $$;

create or replace function public.admin_save_unit(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r people.units;
begin
  perform app.need_admin();
  insert into people.units (id, code, name, name_th, parent_id, active)
  values (coalesce((p->>'id')::uuid, gen_random_uuid()), p->>'code', p->>'name', p->>'name_th',
          nullif(p->>'parent_id', '')::uuid, coalesce((p->>'active')::boolean, true))
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th,
    parent_id = excluded.parent_id, active = excluded.active
  returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.admin_save_employee(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r people.employees;
begin
  perform app.need_admin();
  insert into people.employees (id, employee_no, full_name, full_name_th, email, phone, unit_id, position,
                                supervisor_id, status, joined_on, left_on)
  values (coalesce((p->>'id')::uuid, gen_random_uuid()), nullif(p->>'employee_no', ''), p->>'full_name',
          nullif(p->>'full_name_th', ''), lower(trim(p->>'email')), nullif(p->>'phone', ''),
          nullif(p->>'unit_id', '')::uuid, nullif(p->>'position', ''), nullif(p->>'supervisor_id', '')::uuid,
          coalesce(nullif(p->>'status', ''), 'invited'), nullif(p->>'joined_on', '')::date, nullif(p->>'left_on', '')::date)
  on conflict (id) do update set employee_no = excluded.employee_no, full_name = excluded.full_name,
    full_name_th = excluded.full_name_th, email = excluded.email, phone = excluded.phone, unit_id = excluded.unit_id,
    position = excluded.position, supervisor_id = excluded.supervisor_id, status = excluded.status,
    joined_on = excluded.joined_on, left_on = excluded.left_on
  returning * into r;
  if r.status = 'left' then
    delete from people.access where employee_id = r.id;
  end if;
  return to_jsonb(r);
end $$;

create or replace function public.admin_set_access(p_employee uuid, p_platform text, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin();
begin
  if p_employee = me and p_platform = 'admin' and coalesce(p_role, '') = '' then
    raise exception 'You cannot remove your own admin access.';
  end if;
  if p_role is null or p_role = '' then
    delete from people.access where employee_id = p_employee and platform = p_platform;
  else
    insert into people.access (employee_id, platform, role, granted_by) values (p_employee, p_platform, p_role, me)
    on conflict (employee_id, platform) do update set role = excluded.role, granted_by = me, granted_at = now();
  end if;
end $$;

create or replace function public.admin_save_site(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r ops.sites;
begin
  perform app.need_admin();
  insert into ops.sites (id, code, name, name_th, lat, lng, radius_m, active)
  values (coalesce((p->>'id')::uuid, gen_random_uuid()), p->>'code', p->>'name', nullif(p->>'name_th', ''),
          nullif(p->>'lat', '')::double precision, nullif(p->>'lng', '')::double precision,
          coalesce(nullif(p->>'radius_m', '')::integer, 150), coalesce((p->>'active')::boolean, true))
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th,
    lat = excluded.lat, lng = excluded.lng, radius_m = excluded.radius_m, active = excluded.active
  returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.admin_site_codes() returns table (site_id uuid, code text, name text, gate_code text)
language plpgsql security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return query select s.id, s.code, s.name, s.gate_code from ops.sites s order by s.code;
end $$;

create or replace function public.admin_new_gate_code(p_site uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare c text;
begin
  perform app.need_admin();
  update ops.sites set gate_code = upper(substr(encode(extensions.gen_random_bytes(6), 'hex'), 1, 8))
   where id = p_site returning gate_code into c;
  return c;
end $$;

create or replace function public.admin_set_site_member(p_site uuid, p_employee uuid, p_member boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform app.need_admin();
  if p_member then
    insert into ops.site_members (site_id, employee_id) values (p_site, p_employee) on conflict do nothing;
  else
    delete from ops.site_members where site_id = p_site and employee_id = p_employee;
  end if;
end $$;

-- function access
revoke execute on all functions in schema public from public, anon;
grant execute on function public.whoami(), public.punch(uuid, text, timestamptz, uuid, double precision, double precision,
  double precision, text, boolean, text), public.request_leave(uuid, text, date, date, text, text, timestamptz),
  public.cancel_leave(uuid), public.decide_leave(uuid, text, text), public.void_punch(uuid, text),
  public.admin_save_unit(jsonb), public.admin_save_employee(jsonb), public.admin_set_access(uuid, text, text),
  public.admin_save_site(jsonb), public.admin_site_codes(), public.admin_new_gate_code(uuid),
  public.admin_set_site_member(uuid, uuid, boolean) to authenticated;

alter default privileges for role postgres in schema public revoke execute on functions from public, anon;

-- helpers created above after the first revoke
revoke execute on all functions in schema app, audit from public, anon;
grant execute on function app.me(), app.aal2(), app.has_access(text), app.is_admin(), app.manages(uuid) to authenticated;
