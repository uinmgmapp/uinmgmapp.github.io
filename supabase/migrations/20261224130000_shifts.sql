-- Shifts (set by HR) and clock-in rules (user, Dec 24 20:14 Bangkok):
--   one clock-in and one clock-out per shift day; repeats are rejected; clock-out needs a clock-in first.
--   Each entry records its shift day, and minutes late / left early against the shift.
create table people.shifts (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[A-Z0-9_-]{1,12}$'),
  name text not null, name_th text,
  start_time time not null, end_time time not null,          -- end before start = overnight shift
  grace_min int not null default 15 check (grace_min between 0 and 240),     -- late only after this many minutes
  early_min int not null default 0 check (early_min between 0 and 240),      -- early leave only beyond this
  days int[] not null default '{1,2,3,4,5}',                                -- ISO weekdays, 1 = Monday
  is_default boolean not null default false,
  active boolean not null default true
);
create unique index shifts_one_default on people.shifts (is_default) where is_default;
alter table people.shifts enable row level security;
create policy read_shifts on people.shifts for select using ((select app.me()) is not null);
grant select on people.shifts to authenticated;
create trigger track after insert or update or delete on people.shifts for each row execute function audit.track();
create or replace view public.shifts with (security_invoker = on) as
  select id, code, name, name_th, start_time, end_time, grace_min, early_min, days, is_default, active from people.shifts;
grant select on public.shifts to authenticated;

alter table people.employees add column shift_id uuid references people.shifts(id) on delete set null;
create or replace view public.employees with (security_invoker = on) as
  select id, employee_no, full_name, full_name_th, email, phone, unit_id, "position", supervisor_id, status, joined_on, left_on,
         (user_id is not null) as has_account, employment_type, probation_end, contract_end, site_id, nickname, photo_path, shift_id
  from people.employees e;

alter table ops.punches add column work_date date, add column shift_id uuid, add column late_min int, add column early_min int;
update ops.punches set work_date = (device_time at time zone 'Asia/Bangkok')::date where work_date is null;
-- one live clock-in and one live clock-out per person per shift day
create unique index punches_once_per_day on ops.punches (employee_id, work_date, kind) where not voided;

create or replace view public.punches with (security_invoker = on) as
  select p.id, p.employee_id, e.full_name as employee_name, p.kind, p.site_id, s.name as site_name, p.method,
         p.accuracy_m, p.distance_m, p.inside_fence, p.device_time, p.received_at, p.offline, p.note,
         p.voided, p.void_reason, p.work_date, p.shift_id, p.late_min, p.early_min
  from ops.punches p join people.employees e on e.id = p.employee_id left join ops.sites s on s.id = p.site_id;

-- the person's shift: their own, else the default
create or replace function app.shift_of(p_employee uuid) returns people.shifts
language sql stable security definer set search_path = '' as $$
  select s.* from people.shifts s
  where s.active and (s.id = (select shift_id from people.employees where id = p_employee) or s.is_default)
  order by (s.id = (select shift_id from people.employees where id = p_employee)) desc limit 1;
$$;

-- Fills shift day, shift, late and early minutes, and refuses a repeat or a clock-out with no clock-in.
create or replace function app.punch_rules() returns trigger
language plpgsql security definer set search_path = '' as $$
declare sh people.shifts; local timestamp := new.device_time at time zone 'Asia/Bangkok'; open_in ops.punches;
  st timestamp; en timestamp; prev ops.punches;
begin
  sh := app.shift_of(new.employee_id);
  if new.kind = 'in' then
    new.work_date := local::date;
    -- an overnight shift clocked in just after midnight belongs to the day before
    if sh.id is not null and sh.end_time < sh.start_time and local::time < sh.end_time then new.work_date := new.work_date - 1; end if;
  else
    select * into open_in from ops.punches p
     where p.employee_id = new.employee_id and p.kind = 'in' and not p.voided
       and p.device_time <= new.device_time and p.device_time > new.device_time - interval '20 hours'
     order by p.device_time desc limit 1;
    if open_in.id is not null then new.work_date := open_in.work_date;
    elsif new.method = 'none' and new.note like 'Added by %' then new.work_date := local::date;   -- HR adding a missed clock-out
    else raise exception 'Clock in first. There is no clock-in for this shift.' using errcode = 'P0001';
    end if;
  end if;
  select * into prev from ops.punches where employee_id = new.employee_id and work_date = new.work_date and kind = new.kind and not voided limit 1;
  if prev.id is not null then
    raise exception 'You already clocked % for this shift at %.', case new.kind when 'in' then 'in' else 'out' end,
      to_char(prev.device_time at time zone 'Asia/Bangkok', 'HH24:MI') using errcode = 'P0001';
  end if;
  if sh.id is not null and extract(isodow from new.work_date) = any (sh.days) then
    new.shift_id := sh.id;
    st := new.work_date + sh.start_time;
    en := new.work_date + sh.end_time + case when sh.end_time <= sh.start_time then interval '1 day' else interval '0' end;
    if new.kind = 'in' then
      new.late_min := greatest(0, floor(extract(epoch from (local - st)) / 60))::int;
      if new.late_min <= sh.grace_min then new.late_min := 0; end if;
    else
      new.early_min := greatest(0, ceil(extract(epoch from (en - local)) / 60))::int;
      if new.early_min <= sh.early_min then new.early_min := 0; end if;
    end if;
  end if;
  return new;
end $$;
create trigger punch_rules before insert on ops.punches for each row execute function app.punch_rules();

-- My shift, for the field app's clock card
create or replace function public.my_shift() returns jsonb
language sql stable security definer set search_path = '' as $$
  select to_jsonb(s) - 'active' - 'is_default' from app.shift_of(app.me()) s where s.id is not null and app.me() is not null;
$$;

create or replace function public.hr_save_shift(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr(); r people.shifts;
begin
  if p ? 'delete' and (p->>'delete')::boolean then
    update people.employees set shift_id = null where shift_id = (p->>'id')::uuid;
    delete from people.shifts where id = (p->>'id')::uuid; return null;
  end if;
  if coalesce((p->>'is_default')::boolean, false) then update people.shifts set is_default = false where is_default and id <> coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()); end if;
  insert into people.shifts (id, code, name, name_th, start_time, end_time, grace_min, early_min, days, is_default, active)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), upper(trim(p->>'code')), trim(p->>'name'), nullif(trim(p->>'name_th'), ''),
          (p->>'start_time')::time, (p->>'end_time')::time, coalesce((p->>'grace_min')::int, 15), coalesce((p->>'early_min')::int, 0),
          coalesce((select array_agg(x::int order by x::int) from jsonb_array_elements_text(p->'days') x), '{1,2,3,4,5}'),
          coalesce((p->>'is_default')::boolean, false), coalesce((p->>'active')::boolean, true))
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th, start_time = excluded.start_time,
    end_time = excluded.end_time, grace_min = excluded.grace_min, early_min = excluded.early_min, days = excluded.days,
    is_default = excluded.is_default, active = excluded.active
  returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.hr_set_shift(p_employee uuid, p_shift uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr();
begin
  update people.employees set shift_id = p_shift where id = p_employee;
end $$;

revoke execute on function app.shift_of(uuid), app.punch_rules() from public, anon, authenticated;
revoke execute on function public.my_shift(), public.hr_save_shift(jsonb), public.hr_set_shift(uuid, uuid) from public, anon;
grant execute on function public.my_shift(), public.hr_save_shift(jsonb), public.hr_set_shift(uuid, uuid) to authenticated;
