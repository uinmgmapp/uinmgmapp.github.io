-- Facility, part 2: site security (user, Dec 25 08:38 Bangkok "Yes, start security").
--  * Visitors: reception checks people in and out with a badge; any employee can pre-register their own visitor.
--    No ID card numbers are kept, only that an ID was checked.
--  * Key cards and keys: a register, who holds what, returns, lost items; leavers still holding one are flagged.
--  * Patrols: QR checkpoints per site, routes with round times; guards scan in the field app; missed rounds show.

-- ---------- visitors ----------
create sequence ops.visitor_no;
create table ops.visitors (
  id            uuid primary key default gen_random_uuid(),
  ref           text not null unique default 'VS-' || lpad(nextval('ops.visitor_no')::text, 5, '0'),
  site_id       uuid not null references ops.sites(id),
  full_name     text not null,
  company       text,
  phone         text,
  purpose       text,
  host_id       uuid references people.employees(id),
  expected_on   date not null default (now() at time zone 'Asia/Bangkok')::date,
  status        text not null default 'expected' check (status in ('expected', 'in', 'out', 'cancelled')),
  badge_no      text,
  id_checked    boolean not null default false,
  checked_in_at timestamptz, checked_in_by uuid,
  checked_out_at timestamptz, checked_out_by uuid,
  note          text,
  created_by    uuid not null references people.employees(id),
  created_at    timestamptz not null default now()
);
create index on ops.visitors (expected_on);
create index on ops.visitors (status) where status in ('expected', 'in');

-- ---------- key cards and keys ----------
create table ops.keys (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  kind       text not null default 'card' check (kind in ('card', 'key', 'remote', 'other')),
  label      text not null,
  site_id    uuid references ops.sites(id),
  area       text,
  status     text not null default 'available' check (status in ('available', 'issued', 'lost', 'retired')),
  note       text,
  created_at timestamptz not null default now()
);
create table ops.key_issues (
  id          uuid primary key default gen_random_uuid(),
  key_id      uuid not null references ops.keys(id) on delete cascade,
  employee_id uuid not null references people.employees(id),
  issued_at   timestamptz not null default now(),
  issued_by   uuid,
  due_back    date,
  returned_at timestamptz,
  returned_to uuid,
  lost        boolean not null default false,
  note        text
);
create unique index key_issues_open on ops.key_issues (key_id) where returned_at is null;
create index on ops.key_issues (employee_id) where returned_at is null;

-- ---------- patrols ----------
create table ops.checkpoints (
  id         uuid primary key default gen_random_uuid(),
  site_id    uuid not null references ops.sites(id),
  code       text not null unique,
  name       text not null,
  location   text,
  active     boolean not null default true,
  created_at timestamptz not null default now()
);
create table ops.patrol_routes (
  id          uuid primary key default gen_random_uuid(),
  site_id     uuid not null references ops.sites(id),
  name        text not null,
  checkpoints uuid[] not null default '{}',
  times       text[] not null default '{}',          -- round start times, HH:MM, Bangkok
  days        int[] not null default '{1,2,3,4,5,6,7}', -- ISO weekdays
  window_min  int not null default 60 check (window_min between 10 and 600),
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);
create table ops.patrol_scans (
  id            uuid primary key,                      -- made on the phone, so a resend never doubles
  checkpoint_id uuid not null references ops.checkpoints(id) on delete cascade,
  employee_id   uuid not null references people.employees(id),
  scanned_at    timestamptz not null default now(),
  device_time   timestamptz,
  lat double precision, lng double precision,
  note          text
);
create index on ops.patrol_scans (checkpoint_id, device_time);

do $$ declare t text; begin
  foreach t in array array['visitors', 'keys', 'key_issues', 'checkpoints', 'patrol_routes', 'patrol_scans'] loop
    execute format('create trigger track after insert or update or delete on ops.%I for each row execute function audit.track()', t);
    execute format('alter table ops.%I enable row level security', t);
  end loop;
end $$;

create policy read_vis on ops.visitors for select to authenticated using (
  (select app.is_fac()) or host_id = (select app.me()) or created_by = (select app.me()));
create policy read_keys on ops.keys for select to authenticated using (
  (select app.is_fac()) or exists (select 1 from ops.key_issues i where i.key_id = keys.id and i.returned_at is null and i.employee_id = (select app.me())));
create policy read_ki on ops.key_issues for select to authenticated using ((select app.is_fac()) or employee_id = (select app.me()));
create policy read_cp on ops.checkpoints for select to authenticated using ((select app.me()) is not null);
create policy read_routes on ops.patrol_routes for select to authenticated using ((select app.me()) is not null);
create policy read_scans on ops.patrol_scans for select to authenticated using ((select app.is_fac()) or employee_id = (select app.me()));
grant select on ops.visitors, ops.keys, ops.key_issues, ops.checkpoints, ops.patrol_routes, ops.patrol_scans to authenticated;

create view public.visitors with (security_invoker = on) as
  select v.*, s.code as site_code, s.name as site_name, app.person_name(v.host_id) as host_name, app.person_name(v.created_by) as created_by_name
  from ops.visitors v join ops.sites s on s.id = v.site_id;
create view public.keys with (security_invoker = on) as
  select k.*, s.code as site_code, s.name as site_name, i.id as issue_id, i.employee_id as holder_id,
         (app.emp_brief(i.employee_id)).full_name as holder_name, (app.emp_brief(i.employee_id)).status as holder_status,
         i.issued_at, i.due_back
  from ops.keys k left join ops.sites s on s.id = k.site_id
  left join ops.key_issues i on i.key_id = k.id and i.returned_at is null;
create view public.key_issues with (security_invoker = on) as
  select i.*, k.code as key_code, k.label as key_label, k.kind as key_kind, (app.emp_brief(i.employee_id)).full_name as employee_name,
         app.person_name(i.issued_by) as issued_by_name, app.person_name(i.returned_to) as returned_to_name
  from ops.key_issues i join ops.keys k on k.id = i.key_id;
create view public.checkpoints with (security_invoker = on) as
  select c.*, s.code as site_code, s.name as site_name from ops.checkpoints c join ops.sites s on s.id = c.site_id;
create view public.patrol_routes with (security_invoker = on) as
  select r.*, s.code as site_code, s.name as site_name from ops.patrol_routes r join ops.sites s on s.id = r.site_id;
create view public.patrol_scans with (security_invoker = on) as
  select p.id, p.checkpoint_id, c.code as checkpoint_code, c.name as checkpoint_name, c.site_id, p.employee_id,
         app.person_name(p.employee_id) as employee_name, p.scanned_at, p.device_time, p.note
  from ops.patrol_scans p join ops.checkpoints c on c.id = p.checkpoint_id;
revoke all on public.visitors, public.keys, public.key_issues, public.checkpoints, public.patrol_routes, public.patrol_scans from anon;
grant select on public.visitors, public.keys, public.key_issues, public.checkpoints, public.patrol_routes, public.patrol_scans to authenticated;

-- ---------- visitor functions ----------
-- Reception adds or changes a visitor (with p.check_in true for a walk-in); anyone can pre-register their own visitor.
create or replace function public.visitor_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); fac boolean := app.is_fac(); v ops.visitors; old ops.visitors; host uuid;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if coalesce(trim(p->>'full_name'), '') = '' then raise exception 'Type the visitor''s name.'; end if;
  if nullif(p->>'site_id', '') is null then raise exception 'Choose the site.'; end if;
  host := coalesce(nullif(p->>'host_id', '')::uuid, me);
  if not fac and host <> me then raise exception 'You can register visitors for yourself.' using errcode = '42501'; end if;
  if nullif(p->>'id', '') is not null then
    select * into old from ops.visitors where id = (p->>'id')::uuid for update;
    if not found then raise exception 'Visitor not found.'; end if;
    if not fac and old.created_by <> me then raise exception 'Only reception can change this visitor.' using errcode = '42501'; end if;
    if old.status in ('out', 'cancelled') then raise exception 'This visit is finished.'; end if;
  end if;
  insert into ops.visitors (id, site_id, full_name, company, phone, purpose, host_id, expected_on, note, created_by)
  values (coalesce(old.id, gen_random_uuid()), (p->>'site_id')::uuid, trim(p->>'full_name'), nullif(trim(p->>'company'), ''),
          nullif(trim(p->>'phone'), ''), nullif(trim(p->>'purpose'), ''), host,
          coalesce(nullif(p->>'expected_on', '')::date, (now() at time zone 'Asia/Bangkok')::date), nullif(trim(p->>'note'), ''), me)
  on conflict (id) do update set site_id = excluded.site_id, full_name = excluded.full_name, company = excluded.company,
    phone = excluded.phone, purpose = excluded.purpose, host_id = excluded.host_id, expected_on = excluded.expected_on, note = excluded.note
  returning * into v;
  if coalesce((p->>'check_in')::boolean, false) then
    perform public.visitor_check_in(v.id, p->>'badge_no', coalesce((p->>'id_checked')::boolean, false));
    select * into v from ops.visitors where id = v.id;
  end if;
  return to_jsonb(v);
end $$;

create or replace function public.visitor_check_in(p_id uuid, p_badge text, p_id_checked boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v ops.visitors;
begin
  if not app.is_fac() then raise exception 'Only reception can check visitors in.' using errcode = '42501'; end if;
  update ops.visitors set status = 'in', badge_no = nullif(trim(p_badge), ''), id_checked = coalesce(p_id_checked, false),
         checked_in_at = now(), checked_in_by = app.me()
   where id = p_id and status = 'expected' returning * into v;
  if not found then raise exception 'Only an expected visitor can be checked in.'; end if;
  return to_jsonb(v);
end $$;

create or replace function public.visitor_check_out(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v ops.visitors;
begin
  if not app.is_fac() then raise exception 'Only reception can check visitors out.' using errcode = '42501'; end if;
  update ops.visitors set status = 'out', checked_out_at = now(), checked_out_by = app.me() where id = p_id and status = 'in' returning * into v;
  if not found then raise exception 'This visitor is not checked in.'; end if;
  return to_jsonb(v);
end $$;

create or replace function public.visitor_cancel(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update ops.visitors set status = 'cancelled' where id = p_id and status = 'expected' and (app.is_fac() or created_by = app.me() or host_id = app.me());
  if not found then raise exception 'Only an expected visit can be cancelled.'; end if;
end $$;

-- ---------- key functions ----------
create or replace function public.key_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare k ops.keys;
begin
  perform app.need_fac();
  if coalesce(trim(p->>'code'), '') = '' or coalesce(trim(p->>'label'), '') = '' then raise exception 'Give the item a number and a name.'; end if;
  insert into ops.keys (id, code, kind, label, site_id, area, note, status)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), upper(trim(p->>'code')), coalesce(nullif(p->>'kind', ''), 'card'),
          trim(p->>'label'), nullif(p->>'site_id', '')::uuid, nullif(trim(p->>'area'), ''), nullif(trim(p->>'note'), ''), 'available')
  on conflict (id) do update set code = excluded.code, kind = excluded.kind, label = excluded.label, site_id = excluded.site_id,
    area = excluded.area, note = excluded.note,
    status = case when coalesce((p->>'retired')::boolean, false) and ops.keys.status <> 'issued' then 'retired'
                  when not coalesce((p->>'retired')::boolean, false) and ops.keys.status = 'retired' then 'available' else ops.keys.status end
  returning * into k;
  return to_jsonb(k);
end $$;

create or replace function public.key_issue(p_key uuid, p_employee uuid, p_due date default null, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); k ops.keys; i ops.key_issues;
begin
  select * into k from ops.keys where id = p_key for update;
  if not found then raise exception 'Item not found.'; end if;
  if k.status <> 'available' then raise exception 'This item is %.', k.status; end if;
  if not exists (select 1 from people.employees e where e.id = p_employee and e.status <> 'left') then raise exception 'Choose someone who works here.'; end if;
  insert into ops.key_issues (key_id, employee_id, issued_by, due_back, note) values (p_key, p_employee, me, p_due, nullif(trim(p_note), '')) returning * into i;
  update ops.keys set status = 'issued' where id = p_key;
  return to_jsonb(i);
end $$;

create or replace function public.key_return(p_issue uuid, p_lost boolean default false, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); i ops.key_issues;
begin
  update ops.key_issues set returned_at = now(), returned_to = me, lost = coalesce(p_lost, false),
         note = coalesce(nullif(trim(p_note), ''), note)
   where id = p_issue and returned_at is null returning * into i;
  if not found then raise exception 'This item is already back.'; end if;
  update ops.keys set status = case when p_lost then 'lost' else 'available' end where id = i.key_id;
  return to_jsonb(i);
end $$;

-- ---------- patrol functions ----------
create or replace function public.checkpoint_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c ops.checkpoints; s ops.sites; v_code text; n int;
begin
  perform app.need_fac();
  select * into s from ops.sites where id = (p->>'site_id')::uuid;
  if not found then raise exception 'Choose the site.'; end if;
  if coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the checkpoint a name.'; end if;
  v_code := upper(trim(coalesce(p->>'code', '')));
  if v_code = '' then
    select count(*) + 1 into n from ops.checkpoints where site_id = s.id;
    v_code := 'CP-' || s.code || '-' || lpad(n::text, 2, '0');
    while exists (select 1 from ops.checkpoints k where k.code = v_code) loop n := n + 1; v_code := 'CP-' || s.code || '-' || lpad(n::text, 2, '0'); end loop;
  end if;
  insert into ops.checkpoints (id, site_id, code, name, location, active)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), s.id, v_code, trim(p->>'name'), nullif(trim(p->>'location'), ''), coalesce((p->>'active')::boolean, true))
  on conflict (id) do update set site_id = excluded.site_id, code = excluded.code, name = excluded.name, location = excluded.location, active = excluded.active
  returning * into c;
  return to_jsonb(c);
end $$;

create or replace function public.route_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r ops.patrol_routes; cps uuid[]; tms text[]; ds int[];
begin
  perform app.need_fac();
  if coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the route a name.'; end if;
  select coalesce(array_agg(x::uuid), '{}') into cps from jsonb_array_elements_text(coalesce(p->'checkpoints', '[]')) x;
  if cardinality(cps) = 0 then raise exception 'Choose at least one checkpoint.'; end if;
  if exists (select 1 from unnest(cps) c where not exists (select 1 from ops.checkpoints k where k.id = c and k.site_id = (p->>'site_id')::uuid)) then
    raise exception 'Every checkpoint must be at the route''s site.'; end if;
  select coalesce(array_agg(trim(x) order by trim(x)), '{}') into tms from jsonb_array_elements_text(coalesce(p->'times', '[]')) x where trim(x) <> '';
  if cardinality(tms) = 0 then raise exception 'Add at least one round time.'; end if;
  if exists (select 1 from unnest(tms) t where t !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$') then raise exception 'Write round times like 08:00.'; end if;
  select coalesce(array_agg(x::int order by x::int), '{1,2,3,4,5,6,7}') into ds from jsonb_array_elements_text(coalesce(p->'days', '[1,2,3,4,5,6,7]')) x;
  insert into ops.patrol_routes (id, site_id, name, checkpoints, times, days, window_min, active)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), (p->>'site_id')::uuid, trim(p->>'name'), cps, tms, ds,
          coalesce(nullif(p->>'window_min', '')::int, 60), coalesce((p->>'active')::boolean, true))
  on conflict (id) do update set site_id = excluded.site_id, name = excluded.name, checkpoints = excluded.checkpoints, times = excluded.times,
    days = excluded.days, window_min = excluded.window_min, active = excluded.active
  returning * into r;
  return to_jsonb(r);
end $$;

-- A guard scans a checkpoint (from the field app's outbox, so it can arrive late; device_time is when it was scanned)
create or replace function public.patrol_scan(p_id uuid, p_code text, p_device_time timestamptz default null, p_lat double precision default null,
  p_lng double precision default null, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); c ops.checkpoints;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if not (app.has_access('field') or app.is_fac()) then raise exception 'Patrols are recorded with the field app.' using errcode = '42501'; end if;
  select * into c from ops.checkpoints where upper(code) = upper(trim(p_code)) and active;
  if not found then raise exception 'This QR code is not a checkpoint.'; end if;
  insert into ops.patrol_scans (id, checkpoint_id, employee_id, device_time, lat, lng, note)
  values (p_id, c.id, me, least(coalesce(p_device_time, now()), now()), p_lat, p_lng, nullif(trim(p_note), ''))
  on conflict (id) do nothing;
  return jsonb_build_object('code', c.code, 'name', c.name, 'site_id', c.site_id);
end $$;

-- Today's rounds (or another day's): for each route and round time, how many checkpoints were scanned in the window, and whether it was missed
create or replace function public.patrol_day(p_day date default null) returns table (route_id uuid, route_name text, site_id uuid, site_code text, site_name text,
  round_at text, starts timestamptz, ends timestamptz, total int, scanned int, state text)
language sql stable security definer set search_path = '' as $$
  with d as (select coalesce(p_day, (now() at time zone 'Asia/Bangkok')::date) as day)
  select r.id, r.name, r.site_id, s.code, s.name, t.tm,
         ((d.day + t.tm::time) at time zone 'Asia/Bangkok') - interval '15 minutes',
         ((d.day + t.tm::time) at time zone 'Asia/Bangkok') + make_interval(mins => r.window_min),
         cardinality(r.checkpoints),
         (select count(distinct ps.checkpoint_id)::int from ops.patrol_scans ps
           where ps.checkpoint_id = any(r.checkpoints)
             and coalesce(ps.device_time, ps.scanned_at) between ((d.day + t.tm::time) at time zone 'Asia/Bangkok') - interval '15 minutes'
                                                          and ((d.day + t.tm::time) at time zone 'Asia/Bangkok') + make_interval(mins => r.window_min)),
         null::text
  from ops.patrol_routes r cross join d join ops.sites s on s.id = r.site_id cross join lateral unnest(r.times) t(tm)
  where r.active and extract(isodow from d.day)::int = any(r.days) and app.me() is not null
    and (app.is_fac() or app.on_site(r.site_id) or app.has_access('field'))
  order by s.code, r.name, t.tm;
$$;
-- state is worked out by the caller's view below, since it depends on the clock
create or replace function public.patrol_today() returns table (route_id uuid, route_name text, site_id uuid, site_code text, site_name text,
  round_at text, starts timestamptz, ends timestamptz, total int, scanned int, state text)
language sql stable security definer set search_path = '' as $$
  select route_id, route_name, site_id, site_code, site_name, round_at, starts, ends, total, scanned,
         case when scanned >= total then 'done' when now() > ends then 'missed' when now() >= starts then 'now' else 'later' end
  from public.patrol_day(null);
$$;

-- For Facility: keys still held by people who have left
create or replace function public.fac_leaver_keys() returns table (issue_id uuid, key_code text, key_label text, employee_name text, left_on date, issued_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select i.id, k.code, k.label, e.full_name, e.left_on, i.issued_at
  from ops.key_issues i join ops.keys k on k.id = i.key_id join people.employees e on e.id = i.employee_id
  where i.returned_at is null and e.status = 'left' and app.is_fac()
  order by e.left_on nulls last;
$$;

revoke execute on function public.visitor_save(jsonb), public.visitor_check_in(uuid, text, boolean), public.visitor_check_out(uuid), public.visitor_cancel(uuid),
  public.key_save(jsonb), public.key_issue(uuid, uuid, date, text), public.key_return(uuid, boolean, text), public.checkpoint_save(jsonb), public.route_save(jsonb),
  public.patrol_scan(uuid, text, timestamptz, double precision, double precision, text), public.patrol_day(date), public.patrol_today(), public.fac_leaver_keys() from public, anon;
grant execute on function public.visitor_save(jsonb), public.visitor_check_in(uuid, text, boolean), public.visitor_check_out(uuid), public.visitor_cancel(uuid),
  public.key_save(jsonb), public.key_issue(uuid, uuid, date, text), public.key_return(uuid, boolean, text), public.checkpoint_save(jsonb), public.route_save(jsonb),
  public.patrol_scan(uuid, text, timestamptz, double precision, double precision, text), public.patrol_day(date), public.patrol_today(), public.fac_leaver_keys() to authenticated;

-- names (and units) only, for choosing a visitor's host or who gets a key; Facility only
create or replace function public.fac_staff() returns table (id uuid, full_name text, unit text)
language sql stable security definer set search_path = '' as $$
  select e.id, e.full_name, u.name from people.employees e left join people.units u on u.id = e.unit_id
  where e.status <> 'left' and app.is_fac() order by e.full_name;
$$;
revoke execute on function public.fac_staff() from public, anon;
grant execute on function public.fac_staff() to authenticated;
