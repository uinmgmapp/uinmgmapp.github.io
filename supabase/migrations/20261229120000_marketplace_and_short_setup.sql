-- Marketplace (2026-12-29 user "Build it this way"): Admin starts a 30-day trial or asks to buy; uinmgm turns paid plans on in App Backend.
-- App licences become read-only for the company's own Admin.
alter table app.licences add column if not exists trial_used_on date;

create table if not exists app.licence_requests (
  id uuid primary key default gen_random_uuid(),
  app text not null references app.licences (app) on delete cascade,
  plan text not null check (plan in ('standard', 'enterprise')),
  seats int check (seats is null or seats > 0),
  note text,
  status text not null default 'pending' check (status in ('pending', 'approved', 'declined', 'cancelled')),
  requested_by uuid references people.employees (id) on delete set null,
  requested_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_note text
);
create unique index if not exists licence_requests_one_pending on app.licence_requests (app) where status = 'pending';
alter table app.licence_requests enable row level security;
revoke all on app.licence_requests from public, anon, authenticated;

-- the company's Admin can no longer change licences directly
revoke execute on function public.admin_licence_save(jsonb) from authenticated;
revoke execute on function public.admin_licence_off(text, text) from authenticated;

create or replace function public.mk_info() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_admin() then raise exception 'Only an admin can do this.' using errcode = '42501'; end if;
  return jsonb_build_object(
    'prices', coalesce((select jsonb_agg(jsonb_build_object('app', p.app, 'plan', p.plan, 'base_fee', p.base_fee, 'seat_fee', p.seat_fee)) from app.licence_prices p), '[]'::jsonb),
    'trials', coalesce((select jsonb_object_agg(l.app, l.trial_used_on) from app.licences l where l.trial_used_on is not null), '{}'::jsonb),
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'app', r.app, 'plan', r.plan, 'seats', r.seats, 'note', r.note, 'status', r.status,
        'requested_at', r.requested_at, 'by', app.person_name(r.requested_by), 'decided_at', r.decided_at, 'decided_note', r.decided_note) order by r.requested_at desc)
      from app.licence_requests r where r.requested_at > now() - interval '180 days'), '[]'::jsonb),
    'trial_days', 30);
end $$;

create or replace function public.mk_trial(p_app text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); l app.licences; today date := (now() at time zone 'Asia/Bangkok')::date;
begin
  select * into l from app.licences where app = p_app for update;
  if l.app is null then raise exception 'Unknown app.'; end if;
  if l.active and (l.ends_on is null or l.ends_on >= today) then raise exception 'This app is already on.'; end if;
  if l.trial_used_on is not null then raise exception 'The free trial for this app was already used. Ask to buy it instead.'; end if;
  update app.licences set plan = 'trial', seats = null, starts_on = today, ends_on = today + 30, active = true,
    note = 'Free trial from Marketplace', trial_used_on = today, licence_key = coalesce(nullif(licence_key, ''), app.licence_key()), updated_by = me
  where app = p_app;
  perform audit.write('app.licences', p_app, 'trial started', null, jsonb_build_object('ends_on', today + 30));
end $$;

create or replace function public.mk_request(p_app text, p_plan text, p_seats int, p_note text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); rid uuid;
begin
  if not exists (select 1 from app.licences where app = p_app) then raise exception 'Unknown app.'; end if;
  if p_plan not in ('standard', 'enterprise') then raise exception 'Pick Standard or Enterprise.'; end if;
  if p_seats is not null and p_seats < 1 then raise exception 'Seats must be 1 or more.'; end if;
  if exists (select 1 from app.licence_requests where app = p_app and status = 'pending') then raise exception 'A request for this app is already waiting.'; end if;
  insert into app.licence_requests (app, plan, seats, note, requested_by) values (p_app, p_plan, p_seats, nullif(trim(p_note), ''), me) returning id into rid;
  perform audit.write('app.licence_requests', rid::text, 'buy requested', null, jsonb_build_object('app', p_app, 'plan', p_plan, 'seats', p_seats));
  return rid;
end $$;

create or replace function public.mk_cancel(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin();
begin
  update app.licence_requests set status = 'cancelled', decided_at = now() where id = p_id and status = 'pending';
  if not found then raise exception 'That request is no longer waiting.'; end if;
  perform audit.write('app.licence_requests', p_id::text, 'buy request cancelled', null, null);
end $$;

do $$ declare f text; begin
  foreach f in array array['mk_info()', 'mk_trial(text)', 'mk_request(text,text,int,text)', 'mk_cancel(uuid)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- App Backend side: licences and buy requests (owner for changes, support may look)
create or replace function public.vb_licences() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform vendor.me();
  return jsonb_build_object(
    'licences', coalesce((select jsonb_agg(jsonb_build_object('app', l.app, 'plan', l.plan, 'seats', l.seats, 'starts_on', l.starts_on, 'ends_on', l.ends_on,
        'active', l.active, 'note', l.note, 'trial_used_on', l.trial_used_on, 'seats_used', app.licence_seats_used(l.app)) order by l.app) from app.licences l), '[]'::jsonb),
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'app', r.app, 'plan', r.plan, 'seats', r.seats, 'note', r.note, 'status', r.status,
        'requested_at', r.requested_at, 'by', app.person_name(r.requested_by), 'decided_at', r.decided_at, 'decided_note', r.decided_note)
        order by (r.status = 'pending') desc, r.requested_at desc) from app.licence_requests r), '[]'::jsonb));
end $$;

create or replace function public.vb_licence_save(p_app text, p_plan text, p_seats int, p_starts date, p_ends date, p_active boolean, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(true);
begin
  if not exists (select 1 from app.licences where app = p_app) then raise exception 'Unknown app.'; end if;
  if p_plan not in ('trial', 'standard', 'enterprise') then raise exception 'Unknown plan.'; end if;
  if p_starts is null then raise exception 'Enter a start date.'; end if;
  if p_ends is not null and p_ends < p_starts then raise exception 'The end date is before the start date.'; end if;
  if p_seats is not null and p_seats < 1 then raise exception 'Seats must be 1 or more.'; end if;
  update app.licences set plan = p_plan, seats = p_seats, starts_on = p_starts, ends_on = p_ends, active = coalesce(p_active, false),
    note = nullif(trim(p_note), ''), licence_key = coalesce(nullif(licence_key, ''), app.licence_key()), updated_by = null
  where app = p_app;
  perform vendor.note('licence.save', jsonb_build_object('app', p_app, 'plan', p_plan, 'seats', p_seats, 'starts_on', p_starts, 'ends_on', p_ends, 'active', p_active));
end $$;

create or replace function public.vb_request_decide(p_id uuid, p_ok boolean, p_ends date, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(true); r app.licence_requests; today date := (now() at time zone 'Asia/Bangkok')::date;
begin
  select * into r from app.licence_requests where id = p_id for update;
  if r.id is null or r.status <> 'pending' then raise exception 'That request is no longer waiting.'; end if;
  if p_ok then
    if p_ends is not null and p_ends < today then raise exception 'The end date is in the past.'; end if;
    update app.licences set plan = r.plan, seats = r.seats, starts_on = today, ends_on = p_ends, active = true,
      note = coalesce(nullif(trim(p_note), ''), 'Bought through Marketplace'), licence_key = coalesce(nullif(licence_key, ''), app.licence_key()), updated_by = null
    where app = r.app;
  end if;
  update app.licence_requests set status = case when p_ok then 'approved' else 'declined' end, decided_at = now(), decided_note = nullif(trim(p_note), '') where id = p_id;
  perform vendor.note(case when p_ok then 'request.approve' else 'request.decline' end, jsonb_build_object('app', r.app, 'plan', r.plan, 'seats', r.seats, 'ends_on', p_ends));
end $$;

do $$ declare f text; begin
  foreach f in array array['vb_licences()', 'vb_licence_save(text,text,int,date,date,boolean,text)', 'vb_request_decide(uuid,boolean,date,text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- first-run setup: code, authenticator, own details only (company details stay in Admin > Organization, units come with HR)
drop function if exists public.setup_finish(text, jsonb, jsonb, jsonb);
create or replace function public.setup_finish(p_code text, p_me jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); m text; mail text; emp uuid; cname text;
begin
  if uid is null or app.session_id() is null
     or not exists (select 1 from auth.sessions s where s.id = app.session_id() and s.user_id = uid) then
    raise exception 'Sign in first.';
  end if;
  if not app.aal2() then raise exception 'Finish the second step first.'; end if;
  if not app.setup_open() then raise exception 'Setup is already done. Ask your admin for an invite.'; end if;
  m := app.setup_try(p_code);
  if m is not null then return jsonb_build_object('ok', false, 'msg', m); end if;
  if exists (select 1 from people.employees e where e.user_id = uid) then raise exception 'This login already has an employee record.'; end if;
  select lower(u.email) into mail from auth.users u where u.id = uid;
  if mail is null then raise exception 'This login has no email address.'; end if;
  if exists (select 1 from people.employees e where e.email = mail) then
    raise exception 'An employee record already uses %. Remove it first, or sign in with another login.', mail;
  end if;
  if nullif(trim(p_me ->> 'full_name'), '') is null then raise exception 'Enter your name.'; end if;
  if nullif(trim(p_me ->> 'employee_no'), '') is not null
     and exists (select 1 from people.employees e where e.employee_no = trim(p_me ->> 'employee_no')) then
    raise exception 'Employee ID % is already used.', trim(p_me ->> 'employee_no');
  end if;

  -- the company name from the invitation, when Admin > Organization has none yet
  select c.name into cname from vendor.companies c where c.system = 'this';
  if cname is not null and nullif(coalesce((select value ->> 'name' from app.settings where key = 'org.profile'), ''), '') is null then
    insert into app.settings (key, value) values ('org.profile', jsonb_build_object('name', cname))
    on conflict (key) do update set value = coalesce(app.settings.value, '{}'::jsonb) || jsonb_build_object('name', cname);
  end if;

  insert into people.employees (user_id, employee_no, full_name, full_name_th, email, phone, position, status, joined_on)
  values (uid, nullif(trim(p_me ->> 'employee_no'), ''), trim(p_me ->> 'full_name'), nullif(trim(p_me ->> 'full_name_th'), ''),
    mail, nullif(trim(p_me ->> 'phone'), ''), nullif(trim(p_me ->> 'position'), ''), 'active', (now() at time zone 'Asia/Bangkok')::date)
  returning id into emp;

  insert into people.access (employee_id, platform, role) values
    (emp, 'admin', 'admin'), (emp, 'portal', 'member'), (emp, 'hr', 'member'), (emp, 'it', 'member'),
    (emp, 'facility', 'member'), (emp, 'documents', 'admin'), (emp, 'training', 'admin'), (emp, 'projects', 'admin'),
    (emp, 'suppliers', 'admin'), (emp, 'procurement', 'admin'), (emp, 'bizdev', 'head'), (emp, 'field', 'supervisor');

  update app.setup set done_at = now(), done_by = uid, fails = 0, locked_until = null where id = 1;
  update vendor.companies set status = 'active', updated_at = now() where system = 'this' and status = 'setup_pending';
  perform audit.write('app.setup', emp::text, 'first_run', null, jsonb_build_object('employee', trim(p_me ->> 'full_name'), 'email', mail));
  return jsonb_build_object('ok', true, 'employee_id', emp);
end $$;
revoke all on function public.setup_finish(text, jsonb) from public, anon;
grant execute on function public.setup_finish(text, jsonb) to authenticated;
