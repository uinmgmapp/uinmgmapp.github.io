-- App Backend staff logins and Workplace employee logins are kept apart.
-- staff.dual marks the one login that is still both, until App Backend's owner moves to its own login.
alter table vendor.staff add column if not exists dual boolean not null default false;
update vendor.staff s set dual = true where exists (select 1 from people.employees e where e.user_id = s.user_id);

create or replace function vendor.is_backend_login(p_uid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from vendor.staff s where s.user_id = p_uid and not s.dual);
$$;
revoke all on function vendor.is_backend_login(uuid) from public, anon, authenticated;

create or replace function vendor.is_workplace_login(p_uid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from people.employees e where e.user_id = p_uid)
     and not exists (select 1 from vendor.staff s where s.user_id = p_uid and s.dual);
$$;
revoke all on function vendor.is_workplace_login(uuid) from public, anon, authenticated;

-- Workplace: a backend login is never an employee session.
create or replace function app.me_session() returns uuid
language sql stable security definer set search_path to '' as $function$
  select e.id from people.employees e
  where e.user_id = (select auth.uid()) and e.status = 'active'
    and not (select vendor.is_backend_login(auth.uid()))
    and exists (select 1 from auth.sessions s where s.id = (select app.session_id()));
$function$;

-- No employee record can be linked to a backend login, by any path.
create or replace function people.no_backend_login() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.user_id is not null and vendor.is_backend_login(new.user_id) then
    raise exception 'This login is an App Backend login. Use another email for the employee.';
  end if;
  return new;
end $$;
drop trigger if exists no_backend_login on people.employees;
create trigger no_backend_login before insert or update of user_id on people.employees
  for each row execute function people.no_backend_login();

-- App Backend: an employee login is never staff.
create or replace function vendor.no_workplace_login() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not new.dual and (exists (select 1 from people.employees e where e.user_id = new.user_id)
      or exists (select 1 from people.employees e where lower(e.email) = lower(new.email))) then
    raise exception 'This email belongs to a Workplace employee. App Backend staff need a login of their own.';
  end if;
  return new;
end $$;
drop trigger if exists no_workplace_login on vendor.staff;
create trigger no_workplace_login before insert or update on vendor.staff
  for each row execute function vendor.no_workplace_login();

create or replace function vendor.me(p_owner boolean default false) returns vendor.staff
language plpgsql stable security definer set search_path to '' as $function$
declare s vendor.staff;
begin
  select * into s from vendor.staff where user_id = auth.uid() and active;
  if s.user_id is null then raise exception 'This login has no App Backend access.'; end if;
  if vendor.is_workplace_login(s.user_id) then raise exception 'This is a Workplace login. App Backend needs its own login.'; end if;
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then raise exception 'Enter your authenticator code first.'; end if;
  if p_owner and s.role <> 'owner' then raise exception 'Only an owner can do this.'; end if;
  return s;
end $function$;

create or replace function public.vb_whoami() returns jsonb
language sql stable security definer set search_path to '' as $function$
  select case when s.user_id is null or (select vendor.is_workplace_login(s.user_id)) then
      jsonb_build_object('staff', false, 'workplace', exists (select 1 from people.employees e where e.user_id = u.uid))
    else jsonb_build_object('staff', true, 'role', s.role, 'name', s.name, 'email', s.email, 'dual', s.dual) end
  from (select auth.uid() uid) u left join vendor.staff s on s.user_id = u.uid and s.active;
$function$;

-- Sign-in page: say plainly when a backend login is used on Workplace.
create or replace function public.setup_state() returns jsonb
language plpgsql stable security definer set search_path to '' as $function$
declare uid uuid := auth.uid(); op boolean;
begin
  if uid is null then return null; end if;
  if vendor.is_backend_login(uid) then return jsonb_build_object('linked', false, 'backend', true, 'open', false); end if;
  if app.me_session() is not null then return jsonb_build_object('linked', true); end if;
  op := app.setup_open();
  return jsonb_build_object('linked', false, 'open', op,
    'email', case when op then (select u.email from auth.users u where u.id = uid) end,
    'org', case when op then (select value from app.settings where key = 'org.profile') end);
end $function$;

-- First-run setup can't be claimed by a backend login.
create or replace function public.setup_check_code(p_code text) returns jsonb
language plpgsql security definer set search_path to '' as $function$
declare m text;
begin
  if auth.uid() is null then raise exception 'Sign in first.'; end if;
  if vendor.is_backend_login(auth.uid()) then return jsonb_build_object('ok', false, 'msg', 'This is an App Backend login. Set up Workplace with the customer admin''s own login.'); end if;
  if not app.setup_open() then return jsonb_build_object('ok', false, 'msg', 'Setup is already done. Ask your admin for an invite.'); end if;
  m := app.setup_try(p_code);
  return case when m is null then jsonb_build_object('ok', true) else jsonb_build_object('ok', false, 'msg', m) end;
end $function$;

-- Customer admin logins made from App Backend can't reuse a staff email.
create or replace function public.vb_login_allowed(p_email text) returns boolean
language plpgsql security definer set search_path to '' as $function$
declare me vendor.staff := vendor.me(true); mail text := lower(trim(p_email));
begin
  if not exists (select 1 from vendor.companies c where c.admin_email = mail) then
    raise exception 'Only a company''s customer admin email can get a login here.';
  end if;
  if exists (select 1 from vendor.staff s where lower(s.email) = mail) or exists (select 1 from vendor.staff_pending p where p.email = mail) then
    raise exception 'That email is an App Backend staff login. The customer admin needs their own email.';
  end if;
  if exists (select 1 from auth.users u where lower(u.email) = mail) then return false; end if;
  return true;
end $function$;

create or replace function public.setup_finish(p_code text, p_me jsonb) returns jsonb
language plpgsql security definer set search_path to '' as $function$
declare uid uuid := auth.uid(); m text; mail text; emp uuid; cname text;
begin
  if uid is null or app.session_id() is null
     or not exists (select 1 from auth.sessions s where s.id = app.session_id() and s.user_id = uid) then
    raise exception 'Sign in first.';
  end if;
  if vendor.is_backend_login(uid) then raise exception 'This is an App Backend login. Set up Workplace with the customer admin''s own login.'; end if;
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
end $function$;

-- Staff can be added by email before their login exists; the row is claimed at their first sign-in.
create table if not exists vendor.staff_pending (
  email text primary key, name text, role text not null check (role in ('owner', 'support')),
  added_by uuid, added_at timestamptz not null default now());
alter table vendor.staff_pending enable row level security;
revoke all on vendor.staff_pending from public, anon, authenticated;
insert into vendor.staff_pending (email, name, role) values ('chayaninc@gmail.com', 'Chayanin', 'owner') on conflict (email) do nothing;

drop function if exists public.vb_whoami();
create function public.vb_whoami() returns jsonb
language plpgsql security definer set search_path to '' as $function$
declare uid uuid := auth.uid(); mail text; p vendor.staff_pending; s vendor.staff;
begin
  if uid is null then return jsonb_build_object('staff', false); end if;
  select lower(u.email) into mail from auth.users u where u.id = uid and u.email_confirmed_at is not null;
  if not exists (select 1 from vendor.staff where user_id = uid) and mail is not null then
    select * into p from vendor.staff_pending where email = mail;
    if p.email is not null and not exists (select 1 from people.employees e where e.user_id = uid or lower(e.email) = mail) then
      insert into vendor.staff (user_id, email, name, role, active, added_by) values (uid, mail, p.name, p.role, true, p.added_by);
      delete from vendor.staff_pending where email = mail;
      perform vendor.note('staff.joined', jsonb_build_object('email', mail, 'role', p.role));
    end if;
  end if;
  select * into s from vendor.staff where user_id = uid and active;
  if s.user_id is null or vendor.is_workplace_login(uid) then
    return jsonb_build_object('staff', false, 'workplace', exists (select 1 from people.employees e where e.user_id = uid));
  end if;
  return jsonb_build_object('staff', true, 'role', s.role, 'name', s.name, 'email', s.email, 'dual', s.dual);
end $function$;

-- After the second step: once an owner with a login of their own is in, the shared Workplace login loses App Backend.
create or replace function public.vb_ready() returns void
language plpgsql security definer set search_path to '' as $function$
declare me vendor.staff := vendor.me(); gone text;
begin
  if me.role = 'owner' and not me.dual then
    delete from vendor.staff where dual returning email into gone;
    if gone is not null then perform vendor.note('staff.separated', jsonb_build_object('removed', gone)); end if;
  end if;
end $function$;

create or replace function public.vb_staff_save(p_email text, p_name text, p_role text, p_active boolean) returns void
language plpgsql security definer set search_path to '' as $function$
declare me vendor.staff := vendor.me(true); uid uuid; mail text := lower(trim(p_email));
begin
  if p_role not in ('owner', 'support') then raise exception 'Unknown role.'; end if;
  if mail !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter a valid email.'; end if;
  if exists (select 1 from people.employees e where lower(e.email) = mail) then
    raise exception 'This email belongs to a Workplace employee. App Backend staff need a login of their own.';
  end if;
  select id into uid from auth.users where lower(email) = mail;
  if uid is null then
    insert into vendor.staff_pending (email, name, role, added_by) values (mail, nullif(trim(p_name), ''), p_role, me.user_id)
    on conflict (email) do update set name = excluded.name, role = excluded.role;
    perform vendor.note('staff.save', jsonb_build_object('email', mail, 'role', p_role, 'pending', true));
    return;
  end if;
  if uid = me.user_id and (p_role <> 'owner' or not p_active) then raise exception 'You can''t remove your own owner access.'; end if;
  insert into vendor.staff (user_id, email, name, role, active, added_by) values (uid, mail, nullif(trim(p_name), ''), p_role, coalesce(p_active, true), me.user_id)
  on conflict (user_id) do update set name = excluded.name, role = excluded.role, active = excluded.active;
  perform vendor.note('staff.save', jsonb_build_object('email', mail, 'role', p_role, 'active', p_active));
end $function$;

create or replace function public.vb_staff() returns jsonb
language plpgsql security definer set search_path to '' as $function$
begin
  perform vendor.me(true);
  return coalesce((select jsonb_agg(x order by x->>'added_at') from (
    select jsonb_build_object('user_id', s.user_id, 'email', s.email, 'name', s.name, 'role', s.role, 'active', s.active, 'added_at', s.added_at, 'dual', s.dual,
      'mfa', exists (select 1 from auth.mfa_factors f where f.user_id = s.user_id and f.status = 'verified')) x from vendor.staff s
    union all
    select jsonb_build_object('user_id', null, 'email', p.email, 'name', p.name, 'role', p.role, 'active', true, 'added_at', p.added_at, 'pending', true, 'mfa', false)
    from vendor.staff_pending p) q), '[]'::jsonb);
end $function$;

revoke all on function public.vb_whoami() from public, anon;
grant execute on function public.vb_whoami() to authenticated;
revoke all on function public.vb_ready() from public, anon;
grant execute on function public.vb_ready() to authenticated;
