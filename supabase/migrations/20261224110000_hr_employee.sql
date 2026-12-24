-- =====================================================================
-- HR platform and Employee portal (user, Dec 24 09:20 "Create them").
--   * HR access (platform 'hr'), everyone gets the Employee portal ('employee' needs no row).
--   * Staff records: employment type, probation and contract end, home site, nickname.
--   * Leave allowances per person per year (default: the leave type's annual days), public holidays
--     (counted out of leave days like weekends).
--   * Joining and leaving checklists from templates; leaving lists the assets still held.
--   * Change requests from employees to HR.
--   * Field app activation: a phone that has never been used for the field app needs a 6-digit code
--     from the Employee portal (or from HR) before the app works. Phones already in use are kept.
-- =====================================================================

-- ---------- who is HR ----------
alter table people.access drop constraint if exists access_platform_check;
alter table people.access add constraint access_platform_check
  check (platform = any (array['portal','field','assets','it','procurement','bizdev','admin','hr','employee']));

create or replace function app.is_hr() returns boolean
language sql stable security definer set search_path = '' as $$ select app.is_admin() or app.has_access('hr'); $$;

create or replace function app.need_hr() returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  if me is null or not app.is_hr() then raise exception 'Only HR can do this.' using errcode = '42501'; end if;
  perform app.need_mfa();
  return me;
end $$;

-- HR decides leave and fixes clock-ins too
create or replace function app.manages(p_employee uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_hr() or exists (
    select 1 from people.employees e where e.id = p_employee and e.supervisor_id = app.me() and e.supervisor_id is not null);
$$;

drop policy if exists read_employees on people.employees;
create policy read_employees on people.employees for select using
  (user_id = (select auth.uid()) or (select app.is_hr()) or supervisor_id = (select app.me()));
drop policy if exists read_access on people.access;
create policy read_access on people.access for select using (employee_id = (select app.me()) or (select app.is_hr()));
drop policy if exists read_leave on people.leave_requests;
create policy read_leave on people.leave_requests for select using
  (employee_id = (select app.me()) or (select app.is_hr()) or employee_id in (select e.id from people.employees e where e.supervisor_id = (select app.me())));
drop policy if exists read_punches on ops.punches;
create policy read_punches on ops.punches for select using
  (employee_id = (select app.me()) or (select app.is_hr()) or employee_id in (select e.id from people.employees e where e.supervisor_id = (select app.me())));

-- ---------- staff record ----------
alter table people.employees
  add column employment_type text check (employment_type in ('permanent','probation','contract','intern','temporary')),
  add column probation_end date,
  add column contract_end date,
  add column site_id uuid references ops.sites(id) on delete set null,
  add column nickname text;

create or replace view public.employees with (security_invoker = on) as
  select id, employee_no, full_name, full_name_th, email, phone, unit_id, "position", supervisor_id, status, joined_on, left_on,
         (user_id is not null) as has_account, employment_type, probation_end, contract_end, site_id, nickname
  from people.employees e;

-- ---------- leave rules ----------
create table people.leave_allowances (
  employee_id uuid not null references people.employees(id) on delete cascade,
  year int not null check (year between 2000 and 2100),
  leave_type text not null,
  days numeric not null check (days >= 0 and days <= 366),
  primary key (employee_id, year, leave_type)
);
create table people.holidays (
  day date primary key,
  name text not null,
  name_th text
);
alter table people.leave_allowances enable row level security;
alter table people.holidays enable row level security;
create policy read_allow on people.leave_allowances for select using (employee_id = (select app.me()) or (select app.is_hr())
  or employee_id in (select e.id from people.employees e where e.supervisor_id = (select app.me())));
create policy read_holidays on people.holidays for select using ((select app.me()) is not null);
create trigger track after insert or update or delete on people.leave_allowances for each row execute function audit.track();
create trigger track after insert or update or delete on people.holidays for each row execute function audit.track();

create or replace function app.workdays(p_start date, p_end date) returns numeric
language sql stable set search_path = '' as $$
  select count(*)::numeric from generate_series(p_start, p_end, interval '1 day') g(d)
  where extract(isodow from g.d) < 6 and not exists (select 1 from people.holidays h where h.day = g.d::date);
$$;

create or replace view public.holidays with (security_invoker = on) as select day, name, name_th from people.holidays;
create or replace view public.leave_allowances with (security_invoker = on) as select employee_id, year, leave_type, days from people.leave_allowances;

-- balance per type for one person and year: allowance (own or the type's default), used (approved), waiting (pending)
create or replace function public.leave_balance(p_employee uuid default null, p_year int default null)
returns table (leave_type text, name text, name_th text, allowance numeric, used numeric, pending numeric, remaining numeric)
language plpgsql stable security definer set search_path = '' as $$
declare emp uuid := coalesce(p_employee, app.me()); yr int := coalesce(p_year, extract(year from now() at time zone 'Asia/Bangkok')::int);
begin
  if app.me() is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if emp <> app.me() and not app.manages(emp) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  return query
    select t.code, t.name, t.name_th,
      coalesce(a.days, t.annual_days, 0) as allowance,
      coalesce(sum(r.days) filter (where r.status = 'approved'), 0) as used,
      coalesce(sum(r.days) filter (where r.status = 'pending'), 0) as pending,
      coalesce(a.days, t.annual_days, 0) - coalesce(sum(r.days) filter (where r.status = 'approved'), 0) as remaining
    from people.leave_types t
    left join people.leave_allowances a on a.employee_id = emp and a.year = yr and a.leave_type = t.code
    left join people.leave_requests r on r.employee_id = emp and r.leave_type = t.code and extract(year from r.start_date) = yr
    where t.active
    group by t.code, t.name, t.name_th, a.days, t.annual_days
    order by t.code;
end $$;

-- ---------- joining and leaving ----------
create table people.lifecycle_templates (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('join','leave')),
  title text not null, title_th text,
  owner text not null default 'hr' check (owner in ('hr','it','ga','supervisor','employee')),
  days_offset int not null default 0,
  sort int not null default 0,
  active boolean not null default true
);
create table people.lifecycle_tasks (
  id uuid primary key default gen_random_uuid(),
  employee_id uuid not null references people.employees(id) on delete cascade,
  kind text not null check (kind in ('join','leave')),
  title text not null, title_th text,
  owner text not null,
  due_on date,
  done_at timestamptz, done_by uuid, note text,
  sort int not null default 0,
  created_at timestamptz not null default now()
);
create index lifecycle_tasks_emp on people.lifecycle_tasks (employee_id);
alter table people.lifecycle_templates enable row level security;
alter table people.lifecycle_tasks enable row level security;
create policy read_tpl on people.lifecycle_templates for select using ((select app.is_hr()));
create policy read_tasks on people.lifecycle_tasks for select using ((select app.is_hr()) or employee_id = (select app.me())
  or employee_id in (select e.id from people.employees e where e.supervisor_id = (select app.me())));
create trigger track after insert or update or delete on people.lifecycle_tasks for each row execute function audit.track();
create trigger track after insert or update or delete on people.lifecycle_templates for each row execute function audit.track();

insert into people.lifecycle_templates (kind, title, title_th, owner, days_offset, sort) values
 ('join', 'Send the sign-in invite', 'ส่งคำเชิญเข้าสู่ระบบ', 'hr', -1, 10),
 ('join', 'Collect signed contract and documents', 'รับสัญญาและเอกสารที่ลงนามแล้ว', 'hr', 0, 20),
 ('join', 'Register with Social Security', 'ขึ้นทะเบียนประกันสังคม', 'hr', 30, 30),
 ('join', 'Prepare laptop and accounts', 'เตรียมคอมพิวเตอร์และบัญชีผู้ใช้', 'it', -1, 40),
 ('join', 'Hand over equipment in the Assets platform', 'ส่งมอบอุปกรณ์ในระบบทรัพย์สิน', 'ga', 0, 50),
 ('join', 'Activate the field app on their phone', 'เปิดใช้แอปภาคสนามบนโทรศัพท์', 'employee', 0, 60),
 ('join', 'First-week introduction and safety briefing', 'ปฐมนิเทศและแนะนำความปลอดภัยสัปดาห์แรก', 'supervisor', 5, 70),
 ('join', 'Probation review', 'ประเมินผลทดลองงาน', 'supervisor', 119, 80),
 ('leave', 'Confirm last working day in writing', 'ยืนยันวันทำงานวันสุดท้ายเป็นลายลักษณ์อักษร', 'hr', -14, 10),
 ('leave', 'Return all assets held', 'คืนทรัพย์สินทั้งหมดที่ถือครอง', 'employee', 0, 20),
 ('leave', 'Remove system access', 'ยกเลิกสิทธิ์เข้าระบบ', 'it', 0, 30),
 ('leave', 'Final pay and Social Security notice', 'จ่ายเงินงวดสุดท้ายและแจ้งประกันสังคม', 'hr', 15, 40),
 ('leave', 'Exit interview', 'สัมภาษณ์ก่อนออก', 'hr', -3, 50);

create or replace view public.lifecycle_templates with (security_invoker = on) as
  select id, kind, title, title_th, owner, days_offset, sort, active from people.lifecycle_templates;
create or replace view public.lifecycle_tasks with (security_invoker = on) as
  select t.id, t.employee_id, e.full_name as employee_name, t.kind, t.title, t.title_th, t.owner, t.due_on, t.done_at, t.done_by,
         app.person_name(t.done_by) as done_by_name, t.note, t.sort
  from people.lifecycle_tasks t join people.employees e on e.id = t.employee_id;

create or replace function app.start_lifecycle(p_employee uuid, p_kind text, p_day date) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if exists (select 1 from people.lifecycle_tasks where employee_id = p_employee and kind = p_kind) then return 0; end if;
  insert into people.lifecycle_tasks (employee_id, kind, title, title_th, owner, due_on, sort)
  select p_employee, p_kind, t.title, t.title_th, t.owner, case when p_day is null then null else p_day + t.days_offset end, t.sort
  from people.lifecycle_templates t where t.kind = p_kind and t.active;
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------- change requests ----------
create table people.change_requests (
  id uuid primary key default gen_random_uuid(),
  employee_id uuid not null references people.employees(id) on delete cascade,
  field text not null check (field in ('full_name','full_name_th','nickname','phone')),
  old_value text, new_value text not null,
  status text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  decided_by uuid, decided_at timestamptz, note text,
  created_at timestamptz not null default now()
);
alter table people.change_requests enable row level security;
create policy read_cr on people.change_requests for select using (employee_id = (select app.me()) or (select app.is_hr()));
create trigger track after insert or update or delete on people.change_requests for each row execute function audit.track();
create or replace view public.change_requests with (security_invoker = on) as
  select c.id, c.employee_id, e.full_name as employee_name, c.field, c.old_value, c.new_value, c.status, c.decided_at,
         app.person_name(c.decided_by) as decided_by_name, c.note, c.created_at
  from people.change_requests c join people.employees e on e.id = c.employee_id;

create or replace function public.request_change(p_field text, p_value text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r people.change_requests; old text;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if coalesce(trim(p_value), '') = '' and p_field <> 'nickname' then raise exception 'Enter the new value.'; end if;
  if p_field = 'phone' and trim(p_value) !~ '^[0-9+ ()-]{6,20}$' then raise exception 'Enter a phone number.'; end if;
  select case p_field when 'full_name' then full_name when 'full_name_th' then full_name_th when 'nickname' then nickname when 'phone' then phone end
    into old from people.employees where id = me;
  update people.change_requests set status = 'cancelled' where employee_id = me and field = p_field and status = 'pending';
  insert into people.change_requests (employee_id, field, old_value, new_value) values (me, p_field, old, left(trim(p_value), 120)) returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.hr_decide_change(p_id uuid, p_approve boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr(); r people.change_requests;
begin
  select * into r from people.change_requests where id = p_id for update;
  if not found or r.status <> 'pending' then raise exception 'This request is no longer waiting.'; end if;
  if p_approve then
    execute format('update people.employees set %I = $1 where id = $2', r.field) using nullif(r.new_value, ''), r.employee_id;
  end if;
  update people.change_requests set status = case when p_approve then 'approved' else 'rejected' end, decided_by = me, decided_at = now(), note = left(p_note, 500)
   where id = p_id returning * into r;
  return to_jsonb(r);
end $$;

-- ---------- HR saves people ----------
create or replace function public.hr_save_employee(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr(); r people.employees; old people.employees; isnew boolean;
begin
  if coalesce(trim(p->>'full_name'), '') = '' then raise exception 'Enter the name.'; end if;
  if lower(trim(coalesce(p->>'email', ''))) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter a valid email.'; end if;
  if nullif(p->>'id', '') is not null then select * into old from people.employees where id = (p->>'id')::uuid for update; end if;
  isnew := old.id is null;
  if old.status = 'left' and coalesce(p->>'status', 'left') <> 'left' and not app.is_admin() then
    raise exception 'Only an admin can bring back someone who left.';
  end if;
  insert into people.employees (id, employee_no, full_name, full_name_th, nickname, email, phone, unit_id, position, supervisor_id, status,
                                joined_on, left_on, employment_type, probation_end, contract_end, site_id)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), nullif(trim(p->>'employee_no'), ''), trim(p->>'full_name'),
          nullif(trim(p->>'full_name_th'), ''), nullif(trim(p->>'nickname'), ''), lower(trim(p->>'email')), nullif(trim(p->>'phone'), ''),
          nullif(p->>'unit_id', '')::uuid, nullif(trim(p->>'position'), ''), nullif(p->>'supervisor_id', '')::uuid,
          coalesce(old.status, 'invited'), nullif(p->>'joined_on', '')::date, old.left_on, nullif(p->>'employment_type', ''),
          nullif(p->>'probation_end', '')::date, nullif(p->>'contract_end', '')::date, nullif(p->>'site_id', '')::uuid)
  on conflict (id) do update set employee_no = excluded.employee_no, full_name = excluded.full_name, full_name_th = excluded.full_name_th,
    nickname = excluded.nickname, email = excluded.email, phone = excluded.phone, unit_id = excluded.unit_id, position = excluded.position,
    supervisor_id = excluded.supervisor_id, joined_on = excluded.joined_on, employment_type = excluded.employment_type,
    probation_end = excluded.probation_end, contract_end = excluded.contract_end, site_id = excluded.site_id
  returning * into r;
  if r.supervisor_id = r.id then raise exception 'Someone cannot be their own supervisor.'; end if;
  if isnew then
    perform app.start_lifecycle(r.id, 'join', r.joined_on);
    insert into people.access (employee_id, platform, role, granted_by) values (r.id, 'portal', 'member', me) on conflict do nothing;
  end if;
  return to_jsonb(r);
end $$;

-- Field app access, which HR gives to field staff (worker or supervisor); other platforms stay with Admin.
create or replace function public.hr_set_field_access(p_employee uuid, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr();
begin
  if coalesce(p_role, '') = '' then delete from people.access where employee_id = p_employee and platform = 'field'; return; end if;
  if p_role not in ('worker', 'supervisor') then raise exception 'Choose worker or supervisor.'; end if;
  insert into people.access (employee_id, platform, role, granted_by) values (p_employee, 'field', p_role, me)
  on conflict (employee_id, platform) do update set role = excluded.role, granted_by = me, granted_at = now();
end $$;

-- Leaving: set the last day, start the leaving checklist. On the last day HR marks them as left.
create or replace function public.hr_offboard(p_employee uuid, p_last_day date) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr(); held int;
begin
  if p_last_day is null then raise exception 'Choose the last working day.'; end if;
  update people.employees set left_on = p_last_day where id = p_employee and status <> 'left';
  if not found then raise exception 'Employee not found or already left.'; end if;
  perform app.start_lifecycle(p_employee, 'leave', p_last_day);
  select count(*) into held from ops.assets a where a.assigned_to = p_employee and a.status <> 'retired';
  if held > 0 then
    update people.lifecycle_tasks set note = held || ' asset(s) still held' where employee_id = p_employee and kind = 'leave' and title = 'Return all assets held';
  end if;
  return jsonb_build_object('assets_held', held);
end $$;

create or replace function public.hr_mark_left(p_employee uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr(); e people.employees;
begin
  select * into e from people.employees where id = p_employee for update;
  if not found or e.status = 'left' then raise exception 'Employee not found or already left.'; end if;
  if p_employee = me then raise exception 'You cannot mark yourself as left.'; end if;
  update people.employees set status = 'left', left_on = coalesce(left_on, (now() at time zone 'Asia/Bangkok')::date) where id = p_employee;
  delete from people.access where employee_id = p_employee;
  perform app.end_session(d.session_id, 'left the company') from app.devices d where d.employee_id = p_employee and d.ended_at is null;
  delete from auth.sessions where user_id = e.user_id;
end $$;

create or replace function public.hr_task_done(p_id uuid, p_done boolean, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr();
begin
  update people.lifecycle_tasks set done_at = case when p_done then now() end, done_by = case when p_done then me end,
    note = coalesce(nullif(trim(p_note), ''), note) where id = p_id;
end $$;

create or replace function public.hr_save_template(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr();
begin
  if p ? 'delete' and (p->>'delete')::boolean then delete from people.lifecycle_templates where id = (p->>'id')::uuid; return; end if;
  insert into people.lifecycle_templates (id, kind, title, title_th, owner, days_offset, sort, active)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), p->>'kind', trim(p->>'title'), nullif(trim(p->>'title_th'), ''),
          coalesce(nullif(p->>'owner', ''), 'hr'), coalesce((p->>'days_offset')::int, 0), coalesce((p->>'sort')::int, 0), coalesce((p->>'active')::boolean, true))
  on conflict (id) do update set kind = excluded.kind, title = excluded.title, title_th = excluded.title_th, owner = excluded.owner,
    days_offset = excluded.days_offset, sort = excluded.sort, active = excluded.active;
end $$;

create or replace function public.hr_save_leave_type(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr();
begin
  if coalesce(trim(p->>'code'), '') !~ '^[a-z][a-z0-9_]{1,20}$' then raise exception 'Use a short code of lowercase letters.'; end if;
  insert into people.leave_types (code, name, name_th, sensitive, annual_days, active)
  values (p->>'code', trim(p->>'name'), nullif(trim(p->>'name_th'), ''), coalesce((p->>'sensitive')::boolean, false),
          nullif(p->>'annual_days', '')::numeric, coalesce((p->>'active')::boolean, true))
  on conflict (code) do update set name = excluded.name, name_th = excluded.name_th, sensitive = excluded.sensitive,
    annual_days = excluded.annual_days, active = excluded.active;
end $$;

create or replace function public.hr_set_allowance(p_employee uuid, p_year int, p_type text, p_days numeric) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr();
begin
  if p_days is null then delete from people.leave_allowances where employee_id = p_employee and year = p_year and leave_type = p_type; return; end if;
  insert into people.leave_allowances values (p_employee, p_year, p_type, p_days)
  on conflict (employee_id, year, leave_type) do update set days = excluded.days;
end $$;

create or replace function public.hr_save_holiday(p_day date, p_name text, p_name_th text, p_delete boolean default false) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr();
begin
  if p_delete then delete from people.holidays where day = p_day; return; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Name the holiday.'; end if;
  insert into people.holidays values (p_day, trim(p_name), nullif(trim(p_name_th), ''))
  on conflict (day) do update set name = excluded.name, name_th = excluded.name_th;
end $$;

-- ---------- field app activation ----------
alter table app.devices add column activated boolean not null default true;
create table app.phone_activations (
  employee_id uuid not null references people.employees(id) on delete cascade,
  device_key text not null,
  label text,
  activated_at timestamptz not null default now(),
  primary key (employee_id, device_key)
);
create table app.activation_codes (
  employee_id uuid primary key references people.employees(id) on delete cascade,
  code_hash text not null,
  expires_at timestamptz not null,
  tries int not null default 0,
  made_by uuid
);
alter table app.phone_activations enable row level security;
alter table app.activation_codes enable row level security;
-- phones already used for the field app stay working
insert into app.phone_activations (employee_id, device_key, label)
  select distinct on (employee_id, device_key) employee_id, device_key, label from app.devices
  where kind = 'field' and device_key is not null and employee_id is not null
on conflict do nothing;
update app.settings set value = value || '{"field_activation": true}'::jsonb where key = 'devices.policy';

-- the signed-in employee, before the phone check (used only by sign-in steps)
create or replace function app.me_session() returns uuid
language sql stable security definer set search_path = '' as $$
  select e.id from people.employees e
  where e.user_id = (select auth.uid()) and e.status = 'active'
    and exists (select 1 from auth.sessions s where s.id = (select app.session_id()));
$$;

-- the signed-in employee, while the session is live and, in the field app, the phone is activated
create or replace function app.me() returns uuid
language sql stable security definer set search_path = '' as $$
  select app.me_session()
  where not exists (select 1 from app.devices d where d.session_id = (select app.session_id()) and not d.activated);
$$;

create or replace function public.device_checkin(p_kind text, p_label text, p_device text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); sid uuid := app.session_id(); me uuid := app.me_session(); pol jsonb; mine timestamptz;
  newer uuid; ended int := 0; r record; act boolean := true;
begin
  if me is null or sid is null then return jsonb_build_object('ok', false); end if;
  if p_kind not in ('web', 'field') then raise exception 'Unknown app.'; end if;
  pol := coalesce((select value from app.settings where key = 'devices.policy'), '{}'::jsonb);
  if p_kind = 'field' and coalesce((pol->>'field_activation')::boolean, true) then
    act := exists (select 1 from app.phone_activations a where a.employee_id = me and a.device_key = left(p_device, 64));
  end if;
  insert into app.devices (session_id, user_id, employee_id, kind, label, device_key, activated)
  values (sid, uid, me, p_kind, left(p_label, 120), left(p_device, 64), act)
  on conflict (session_id) do update set kind = excluded.kind, label = excluded.label, device_key = excluded.device_key,
    activated = excluded.activated, last_seen = now();
  if not act then return jsonb_build_object('ok', true, 'needs_code', true); end if;
  select s.created_at into mine from auth.sessions s where s.id = sid;
  for r in
    select d.session_id, s.created_at from app.devices d join auth.sessions s on s.id = d.session_id
    where d.user_id = uid and d.ended_at is null and d.session_id <> sid and d.activated
      and (coalesce((pol->>'one_total')::boolean, false)
           or (d.kind = 'web' and p_kind = 'web' and coalesce((pol->>'one_web')::boolean, true))
           or (d.kind = 'field' and p_kind = 'field' and coalesce((pol->>'one_field')::boolean, true)))
  loop
    if r.created_at > mine then newer := r.session_id;
    else perform app.end_session(r.session_id, 'newer sign-in'); ended := ended + 1;
    end if;
  end loop;
  if newer is not null then
    perform app.end_session(sid, 'newer sign-in');
    return jsonb_build_object('ok', false);
  end if;
  return jsonb_build_object('ok', true, 'ended', ended);
end $$;

-- A fresh code for activating a phone: the employee's own (Employee portal), or HR's for someone.
create or replace function public.activation_code_new(p_employee uuid default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); emp uuid; code text;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  emp := coalesce(p_employee, me);
  if emp <> me then perform app.need_hr(); end if;
  if exists (select 1 from app.devices d where d.session_id = app.session_id() and d.kind = 'field') then
    raise exception 'Get the code on a computer or in the Employee portal, not in the field app.';
  end if;
  code := lpad((floor(random() * 1000000))::int::text, 6, '0');
  insert into app.activation_codes (employee_id, code_hash, expires_at, tries, made_by)
  values (emp, encode(extensions.digest(emp::text || ':' || code, 'sha256'), 'hex'), now() + interval '15 minutes', 0, me)
  on conflict (employee_id) do update set code_hash = excluded.code_hash, expires_at = excluded.expires_at, tries = 0, made_by = me;
  return jsonb_build_object('code', code, 'expires_at', now() + interval '15 minutes');
end $$;

-- The field app sends the code; a right code activates this phone for this person.
create or replace function public.device_activate(p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me_session(); sid uuid := app.session_id(); c app.activation_codes; d app.devices;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  select * into d from app.devices where session_id = sid;
  if d.session_id is null or d.kind <> 'field' then raise exception 'Open the field app on your phone first.'; end if;
  select * into c from app.activation_codes where employee_id = me for update;
  if c.employee_id is null or c.expires_at < now() or c.tries >= 5 then
    raise exception 'This code has expired. Get a new one in the Employee portal.';
  end if;
  if c.code_hash <> encode(extensions.digest(me::text || ':' || trim(p_code), 'sha256'), 'hex') then
    update app.activation_codes set tries = tries + 1 where employee_id = me;
    raise exception 'That code is not right. Check it and try again.';
  end if;
  delete from app.activation_codes where employee_id = me;
  insert into app.phone_activations (employee_id, device_key, label) values (me, d.device_key, d.label) on conflict do nothing;
  update app.devices set activated = true where session_id = sid;
  return public.device_checkin('field', d.label, d.device_key);
end $$;

create or replace function public.my_phones() returns table (device_key text, label text, activated_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select device_key, label, activated_at from app.phone_activations where employee_id = app.me() order by activated_at desc;
$$;

create or replace function public.phone_remove(p_device text, p_employee uuid default null) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); emp uuid;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  emp := coalesce(p_employee, me);
  if emp <> me then perform app.need_hr(); end if;
  delete from app.phone_activations where employee_id = emp and device_key = p_device;
  perform app.end_session(d.session_id, 'phone removed') from app.devices d where d.employee_id = emp and d.device_key = p_device and d.ended_at is null;
end $$;

create or replace function public.device_policy_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); v jsonb;
begin
  v := jsonb_build_object('one_web', coalesce((p->>'one_web')::boolean, true), 'one_field', coalesce((p->>'one_field')::boolean, true),
                          'one_total', coalesce((p->>'one_total')::boolean, false), 'field_activation', coalesce((p->>'field_activation')::boolean, true));
  insert into app.settings (key, value, updated_by) values ('devices.policy', v, me)
  on conflict (key) do update set value = excluded.value, updated_by = me, updated_at = now();
  return v;
end $$;

-- ---------- grants ----------
revoke execute on function app.is_hr(), app.need_hr(), app.start_lifecycle(uuid, text, date), app.me_session() from public, anon;
revoke execute on function public.leave_balance(uuid, int), public.request_change(text, text), public.hr_decide_change(uuid, boolean, text),
  public.hr_save_employee(jsonb), public.hr_set_field_access(uuid, text), public.hr_offboard(uuid, date), public.hr_mark_left(uuid),
  public.hr_task_done(uuid, boolean, text), public.hr_save_template(jsonb), public.hr_save_leave_type(jsonb),
  public.hr_set_allowance(uuid, int, text, numeric), public.hr_save_holiday(date, text, text, boolean),
  public.activation_code_new(uuid), public.device_activate(text), public.my_phones(), public.phone_remove(text, uuid) from public, anon;
grant execute on function public.leave_balance(uuid, int), public.request_change(text, text), public.hr_decide_change(uuid, boolean, text),
  public.hr_save_employee(jsonb), public.hr_set_field_access(uuid, text), public.hr_offboard(uuid, date), public.hr_mark_left(uuid),
  public.hr_task_done(uuid, boolean, text), public.hr_save_template(jsonb), public.hr_save_leave_type(jsonb),
  public.hr_set_allowance(uuid, int, text, numeric), public.hr_save_holiday(date, text, text, boolean),
  public.activation_code_new(uuid), public.device_activate(text), public.my_phones(), public.phone_remove(text, uuid) to authenticated;
grant select on public.holidays, public.leave_allowances, public.lifecycle_templates, public.lifecycle_tasks, public.change_requests to authenticated;
-- row rules call these as the signed-in user
grant execute on function app.is_hr() to authenticated;
