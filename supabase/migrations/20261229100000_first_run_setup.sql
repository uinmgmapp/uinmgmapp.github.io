-- First-run setup: the first person to sign in to an empty system sets it up and becomes Admin.
create table if not exists app.setup (
  id int primary key default 1 check (id = 1),
  code text not null,
  created_at timestamptz not null default now(),
  done_at timestamptz,
  done_by uuid,
  fails int not null default 0,
  locked_until timestamptz
);
comment on table app.setup is 'First-run setup. "code" is the one-time setup code: read it here (Supabase Table editor) to set up an empty system. Not readable from the app.';
alter table app.setup enable row level security;
revoke all on app.setup from public, anon, authenticated;

insert into app.setup (code)
select upper(substr(x, 1, 4) || '-' || substr(x, 5, 4) || '-' || substr(x, 9, 4))
from (select replace(gen_random_uuid()::text, '-', '') x) s
on conflict (id) do nothing;

-- open while setup was never finished and no active employee has a login
create or replace function app.setup_open() returns boolean
language sql stable security definer set search_path = '' as $$
  select not exists (select 1 from app.setup where done_at is not null)
     and not exists (select 1 from people.employees e where e.user_id is not null and e.status = 'active');
$$;
revoke all on function app.setup_open() from public, anon, authenticated;

-- checks the code; counts wrong tries (5 wrong = locked 15 minutes). Returns null when right, else the message.
create or replace function app.setup_try(p_code text) returns text
language plpgsql security definer set search_path = '' as $$
declare s app.setup;
begin
  select * into s from app.setup where id = 1 for update;
  if s.id is null then return 'Setup is not available.'; end if;
  if s.locked_until is not null and s.locked_until > now() then
    return 'Too many wrong tries. Try again after ' || to_char(s.locked_until at time zone 'Asia/Bangkok', 'HH24:MI') || '.';
  end if;
  if upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g')) = replace(s.code, '-', '') then
    update app.setup set fails = 0, locked_until = null where id = 1;
    return null;
  end if;
  if s.fails + 1 >= 5 then
    update app.setup set fails = 0, locked_until = now() + interval '15 minutes' where id = 1;
    return 'That setup code is wrong. Setup is locked for 15 minutes.';
  end if;
  update app.setup set fails = s.fails + 1 where id = 1;
  return 'That setup code is wrong.';
end $$;
revoke all on function app.setup_try(text) from public, anon, authenticated;

-- what the sign-in page needs: is this login linked to an employee, and is first-run setup open
create or replace function public.setup_state() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare uid uuid := auth.uid(); op boolean;
begin
  if uid is null then return null; end if;
  if app.me_session() is not null then return jsonb_build_object('linked', true); end if;
  op := app.setup_open();
  return jsonb_build_object('linked', false, 'open', op,
    'email', case when op then (select u.email from auth.users u where u.id = uid) end,
    'org', case when op then (select value from app.settings where key = 'org.profile') end);
end $$;
revoke all on function public.setup_state() from public, anon;
grant execute on function public.setup_state() to authenticated;

create or replace function public.setup_check_code(p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare m text;
begin
  if auth.uid() is null then raise exception 'Sign in first.'; end if;
  if not app.setup_open() then return jsonb_build_object('ok', false, 'msg', 'Setup is already done. Ask your admin for an invite.'); end if;
  m := app.setup_try(p_code);
  return case when m is null then jsonb_build_object('ok', true) else jsonb_build_object('ok', false, 'msg', m) end;
end $$;
revoke all on function public.setup_check_code(text) from public, anon;
grant execute on function public.setup_check_code(text) to authenticated;

create or replace function public.setup_finish(p_code text, p_org jsonb, p_unit jsonb, p_me jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); m text; mail text; unit_id uuid; emp uuid; org jsonb; k text;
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
  if nullif(trim(p_org ->> 'name'), '') is null then raise exception 'Enter the company name.'; end if;
  if nullif(trim(p_unit ->> 'name'), '') is null or nullif(trim(p_unit ->> 'code'), '') is null then raise exception 'Enter the unit name and code.'; end if;
  if nullif(trim(p_me ->> 'full_name'), '') is null then raise exception 'Enter your name.'; end if;
  if nullif(trim(p_me ->> 'employee_no'), '') is not null
     and exists (select 1 from people.employees e where e.employee_no = trim(p_me ->> 'employee_no')) then
    raise exception 'Employee ID % is already used.', trim(p_me ->> 'employee_no');
  end if;

  -- company details: only these keys, kept with what was there
  org := coalesce((select value from app.settings where key = 'org.profile'), '{}'::jsonb);
  foreach k in array array['name', 'legal_name', 'address', 'phone', 'email', 'reg_no', 'website'] loop
    if p_org ? k then org := org || jsonb_build_object(k, nullif(trim(p_org ->> k), '')); end if;
  end loop;
  insert into app.settings (key, value) values ('org.profile', jsonb_strip_nulls(org))
  on conflict (key) do update set value = excluded.value;

  insert into people.units (code, name, name_th)
  values (upper(trim(p_unit ->> 'code')), trim(p_unit ->> 'name'), nullif(trim(p_unit ->> 'name_th'), ''))
  returning id into unit_id;

  insert into people.employees (user_id, employee_no, full_name, full_name_th, email, phone, unit_id, position, status, joined_on)
  values (uid, nullif(trim(p_me ->> 'employee_no'), ''), trim(p_me ->> 'full_name'), nullif(trim(p_me ->> 'full_name_th'), ''),
    mail, nullif(trim(p_me ->> 'phone'), ''), unit_id, nullif(trim(p_me ->> 'position'), ''), 'active', (now() at time zone 'Asia/Bangkok')::date)
  returning id into emp;

  insert into people.access (employee_id, platform, role) values
    (emp, 'admin', 'admin'), (emp, 'portal', 'member'), (emp, 'hr', 'member'), (emp, 'it', 'member'),
    (emp, 'facility', 'member'), (emp, 'documents', 'admin'), (emp, 'training', 'admin'), (emp, 'projects', 'admin'),
    (emp, 'suppliers', 'admin'), (emp, 'procurement', 'admin'), (emp, 'bizdev', 'head'), (emp, 'field', 'supervisor');

  update app.setup set done_at = now(), done_by = uid, fails = 0, locked_until = null where id = 1;
  perform audit.write('app.setup', emp::text, 'first_run', null,
    jsonb_build_object('unit', upper(trim(p_unit ->> 'code')), 'employee', trim(p_me ->> 'full_name'), 'email', mail));
  return jsonb_build_object('ok', true, 'employee_id', emp);
end $$;
revoke all on function public.setup_finish(text, jsonb, jsonb, jsonb) from public, anon;
grant execute on function public.setup_finish(text, jsonb, jsonb, jsonb) to authenticated;
