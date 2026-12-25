-- Shifts keep their own start and end time for each weekday (for example a half day on Saturday).
-- day_times: {"1": {"start": "08:30", "end": "17:30"}, ..., "6": {"start": "08:30", "end": "12:00"}}; a missing day is a day off.
-- start_time, end_time and days stay as a summary (first working day's times, list of working days).
alter table people.shifts add column day_times jsonb not null default '{}';
update people.shifts s set day_times = (select jsonb_object_agg(d::text, jsonb_build_object('start', to_char(s.start_time, 'HH24:MI'), 'end', to_char(s.end_time, 'HH24:MI')))
  from unnest(s.days) d) where s.day_times = '{}';

create or replace view public.shifts with (security_invoker = on) as
  select id, code, name, name_th, start_time, end_time, grace_min, early_min, days, is_default, active, day_times from people.shifts;

-- the times of a shift on one date (null start when it is a day off)
create or replace function app.shift_times(p_shift people.shifts, p_day date, out starts time, out ends time)
language sql immutable set search_path = '' as $$
  select (p_shift.day_times -> extract(isodow from p_day)::int::text ->> 'start')::time,
         (p_shift.day_times -> extract(isodow from p_day)::int::text ->> 'end')::time;
$$;

create or replace function app.punch_rules() returns trigger
language plpgsql security definer set search_path = '' as $$
declare sh people.shifts; local timestamp := new.device_time at time zone 'Asia/Bangkok'; open_in ops.punches;
  st timestamp; en timestamp; prev ops.punches; pt record; tt record;
begin
  sh := app.shift_of(new.employee_id);
  if new.kind = 'in' then
    new.work_date := local::date;
    -- a clock-in after midnight belongs to yesterday when yesterday's shift runs past midnight
    if sh.id is not null then
      pt := app.shift_times(sh, local::date - 1);
      if pt.starts is not null and pt.ends < pt.starts and local::time < pt.ends then new.work_date := new.work_date - 1; end if;
    end if;
  else
    select * into open_in from ops.punches p
     where p.employee_id = new.employee_id and p.kind = 'in' and not p.voided
       and p.device_time <= new.device_time and p.device_time > new.device_time - interval '20 hours'
     order by p.device_time desc limit 1;
    if open_in.id is not null then new.work_date := open_in.work_date;
    elsif new.method = 'none' and new.note like 'Added by %' then new.work_date := local::date;
    else raise exception 'Clock in first. There is no clock-in for this shift.' using errcode = 'P0001';
    end if;
  end if;
  select * into prev from ops.punches where employee_id = new.employee_id and work_date = new.work_date and kind = new.kind and not voided limit 1;
  if prev.id is not null then
    raise exception 'You already clocked % for this shift at %.', case new.kind when 'in' then 'in' else 'out' end,
      to_char(prev.device_time at time zone 'Asia/Bangkok', 'HH24:MI') using errcode = 'P0001';
  end if;
  if sh.id is not null then
    tt := app.shift_times(sh, new.work_date);
    if tt.starts is not null then
      new.shift_id := sh.id;
      st := new.work_date + tt.starts;
      en := new.work_date + tt.ends + case when tt.ends <= tt.starts then interval '1 day' else interval '0' end;
      if new.kind = 'in' then
        new.late_min := greatest(0, floor(extract(epoch from (local - st)) / 60))::int;
        if new.late_min <= sh.grace_min then new.late_min := 0; end if;
      else
        new.early_min := greatest(0, ceil(extract(epoch from (en - local)) / 60))::int;
        if new.early_min <= sh.early_min then new.early_min := 0; end if;
      end if;
    end if;
  end if;
  return new;
end $$;

create or replace function public.hr_save_shift(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr(); r people.shifts; dt jsonb := '{}'; k text; v jsonb; days int[]; first text;
begin
  if p ? 'delete' and (p->>'delete')::boolean then
    update people.employees set shift_id = null where shift_id = (p->>'id')::uuid;
    delete from people.shifts where id = (p->>'id')::uuid; return null;
  end if;
  if coalesce(trim(p->>'code'), '') = '' or coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the shift a code and a name.'; end if;
  -- times per day; older callers send one start/end and a list of days
  if jsonb_typeof(p->'day_times') = 'object' then
    for k, v in select * from jsonb_each(p->'day_times') loop
      if k !~ '^[1-7]$' then raise exception 'Unknown day.'; end if;
      if coalesce(v->>'start', '') !~ '^\d{2}:\d{2}$' or coalesce(v->>'end', '') !~ '^\d{2}:\d{2}$' then raise exception 'Give each working day a start and an end time.'; end if;
      if v->>'start' = v->>'end' then raise exception 'A day''s start and end cannot be the same time.'; end if;
      dt := dt || jsonb_build_object(k, jsonb_build_object('start', v->>'start', 'end', v->>'end'));
    end loop;
  else
    select jsonb_object_agg(x, jsonb_build_object('start', left(p->>'start_time', 5), 'end', left(p->>'end_time', 5)))
      into dt from jsonb_array_elements_text(coalesce(p->'days', '[1,2,3,4,5]')) x;
  end if;
  if dt is null or dt = '{}' then raise exception 'Choose at least one working day.'; end if;
  select array_agg(x::int order by x::int) into days from jsonb_object_keys(dt) x;
  first := days[1]::text;
  if coalesce((p->>'is_default')::boolean, false) then update people.shifts set is_default = false where is_default and id <> coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()); end if;
  insert into people.shifts (id, code, name, name_th, start_time, end_time, grace_min, early_min, days, day_times, is_default, active)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), upper(trim(p->>'code')), trim(p->>'name'), nullif(trim(p->>'name_th'), ''),
          (dt->first->>'start')::time, (dt->first->>'end')::time, coalesce((p->>'grace_min')::int, 15), coalesce((p->>'early_min')::int, 0),
          days, dt, coalesce((p->>'is_default')::boolean, false), coalesce((p->>'active')::boolean, true))
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th, start_time = excluded.start_time,
    end_time = excluded.end_time, grace_min = excluded.grace_min, early_min = excluded.early_min, days = excluded.days, day_times = excluded.day_times,
    is_default = excluded.is_default, active = excluded.active
  returning * into r;
  return to_jsonb(r);
end $$;
