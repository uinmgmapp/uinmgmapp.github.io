-- Training part 3: sessions. The Training Team schedules a session of a course, invites people (usually those who still
-- need it), shows a QR code that changes every minute, and attendees check in by scanning it with the field app.
-- Closing the session records each attendee's result on their training, or adds a finished record for walk-ins.
create sequence trn.session_no;
create table trn.sessions (
  id           uuid primary key default gen_random_uuid(),
  ref          text not null unique default 'TS-' || lpad(nextval('trn.session_no')::text, 4, '0'),
  course_id    uuid not null references trn.courses(id) on delete cascade,
  starts_at    timestamptz not null,
  ends_at      timestamptz not null,
  place        text,
  site_id      uuid references ops.sites(id) on delete set null,
  trainer_id   uuid references people.employees(id) on delete set null,
  trainer_name text,
  capacity     int check (capacity is null or capacity > 0),
  status       text not null default 'planned' check (status in ('planned', 'done', 'cancelled')),
  note         text,
  qr_secret    text not null default encode(extensions.gen_random_bytes(24), 'hex'),
  closed_by    uuid references people.employees(id),
  closed_at    timestamptz,
  created_by   uuid not null references people.employees(id),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  check (ends_at > starts_at)
);
create index on trn.sessions (starts_at);
create table trn.session_people (
  id            uuid not null default gen_random_uuid() unique,  -- the activity log needs an id
  session_id    uuid not null references trn.sessions(id) on delete cascade,
  employee_id   uuid not null references people.employees(id) on delete cascade,
  invited       boolean not null default true,
  checked_in_at timestamptz,
  check_in_how  text check (check_in_how in ('qr', 'trainer')),
  result        text check (result in ('passed', 'attended', 'failed', 'absent')),
  score         int check (score is null or score between 0 and 100),
  added_by      uuid references people.employees(id),
  added_at      timestamptz not null default now(),
  primary key (session_id, employee_id)
);
create index on trn.session_people (employee_id);
create trigger touch before update on trn.sessions for each row execute function app.touch();
create trigger track after insert or update or delete on trn.sessions for each row execute function audit.track();
create trigger track after insert or update or delete on trn.session_people for each row execute function audit.track();

alter table trn.sessions enable row level security;
alter table trn.session_people enable row level security;
-- everyone signed in can see the schedule; the QR secret is never readable
create policy read_sessions on trn.sessions for select to authenticated using ((select app.me()) is not null);
create policy read_session_people on trn.session_people for select to authenticated using (app.trn_sees(employee_id));
grant select (id, ref, course_id, starts_at, ends_at, place, site_id, trainer_id, trainer_name, capacity, status, note, closed_by, closed_at, created_by, created_at, updated_at)
  on trn.sessions to authenticated;
grant select on trn.session_people to authenticated;

create view public.trn_sessions with (security_invoker = true) as
  select s.id, s.ref, s.course_id, s.starts_at, s.ends_at, s.place, s.site_id, s.trainer_id, s.trainer_name, s.capacity, s.status, s.note, s.closed_at, s.created_at,
    c.code course_code, c.title course_title, c.title_th course_title_th, c.pass_mark, st.name site_name,
    coalesce(app.person_name(s.trainer_id), s.trainer_name) trainer,
    (select count(*) from trn.session_people p where p.session_id = s.id)::int people_n,
    (select count(*) from trn.session_people p where p.session_id = s.id and p.checked_in_at is not null)::int checked_n
  from trn.sessions s join trn.courses c on c.id = s.course_id left join ops.sites st on st.id = s.site_id;
create view public.trn_session_people with (security_invoker = true) as
  select p.*, e.employee_no, e.full_name, e.position, u.name unit_name, e.supervisor_id,
    exists (select 1 from trn.assignments a join trn.sessions s on s.id = p.session_id where a.course_id = s.course_id and a.employee_id = p.employee_id and a.status = 'assigned') needs_it
  from trn.session_people p join people.employees e on e.id = p.employee_id left join people.units u on u.id = e.unit_id;
grant select on public.trn_sessions, public.trn_session_people to authenticated;

create or replace function app.trn_session_sig(s trn.sessions, p_slot bigint) returns text
language sql immutable set search_path = '' as $$
  select left(encode(extensions.hmac(s.id::text || ':' || p_slot::text, s.qr_secret, 'sha256'), 'hex'), 16);
$$;

create or replace function public.trn_session_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(array['admin', 'trainer']); s trn.sessions; sid uuid := nullif(p->>'id', '')::uuid;
begin
  if not exists (select 1 from trn.courses where id = (p->>'course_id')::uuid and active) then raise exception 'Choose an active course.'; end if;
  if nullif(p->>'starts_at', '') is null or nullif(p->>'ends_at', '') is null then raise exception 'Give the start and end time.'; end if;
  if (p->>'ends_at')::timestamptz <= (p->>'starts_at')::timestamptz then raise exception 'The session must end after it starts.'; end if;
  if sid is null then
    insert into trn.sessions (course_id, starts_at, ends_at, place, site_id, trainer_id, trainer_name, capacity, note, created_by)
    values ((p->>'course_id')::uuid, (p->>'starts_at')::timestamptz, (p->>'ends_at')::timestamptz, nullif(trim(p->>'place'), ''), nullif(p->>'site_id', '')::uuid,
      nullif(p->>'trainer_id', '')::uuid, nullif(trim(p->>'trainer_name'), ''), nullif(p->>'capacity', '')::int, nullif(trim(p->>'note'), ''), me) returning * into s;
  else
    update trn.sessions set course_id = (p->>'course_id')::uuid, starts_at = (p->>'starts_at')::timestamptz, ends_at = (p->>'ends_at')::timestamptz,
      place = nullif(trim(p->>'place'), ''), site_id = nullif(p->>'site_id', '')::uuid, trainer_id = nullif(p->>'trainer_id', '')::uuid,
      trainer_name = nullif(trim(p->>'trainer_name'), ''), capacity = nullif(p->>'capacity', '')::int, note = nullif(trim(p->>'note'), '')
     where id = sid and status = 'planned' returning * into s;
    if s.id is null then raise exception 'Only planned sessions can be changed.'; end if;
  end if;
  return to_jsonb(s) - 'qr_secret';
end $$;

-- Invite people; with no list, invite everyone who still needs the course (up to the free places)
create or replace function public.trn_session_invite(p_session uuid, p_people uuid[] default null) returns int
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(array['admin', 'trainer']); s trn.sessions; n int; room int;
begin
  select * into s from trn.sessions where id = p_session;
  if s.id is null or s.status <> 'planned' then raise exception 'Only planned sessions take invites.'; end if;
  room := case when s.capacity is null then 100000 else s.capacity - (select count(*) from trn.session_people where session_id = s.id) end;
  if room <= 0 then raise exception 'The session is full.'; end if;
  insert into trn.session_people (session_id, employee_id, added_by)
  select s.id, x.id, me from (
    select e.id from people.employees e
    where e.status = 'active' and not exists (select 1 from trn.session_people sp where sp.session_id = s.id and sp.employee_id = e.id)
      and (case when p_people is null then exists (select 1 from trn.assignments a where a.course_id = s.course_id and a.employee_id = e.id and a.status = 'assigned')
           else e.id = any (p_people) end)
    order by (select min(a.due_on) from trn.assignments a where a.course_id = s.course_id and a.employee_id = e.id and a.status = 'assigned') nulls last, e.full_name
    limit room) x;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.trn_session_uninvite(p_session uuid, p_emp uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(array['admin', 'trainer']);
begin
  delete from trn.session_people sp using trn.sessions s where sp.session_id = p_session and sp.employee_id = p_emp and s.id = sp.session_id and s.status = 'planned' and sp.checked_in_at is null;
  if not found then raise exception 'Only people who have not checked in can be taken off a planned session.'; end if;
end $$;

-- The code the trainer's screen shows: changes every minute
create or replace function public.trn_session_qr(p_session uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(array['admin', 'trainer']); s trn.sessions; slot bigint := floor(extract(epoch from now()) / 60);
begin
  select * into s from trn.sessions where id = p_session;
  if s.id is null or s.status <> 'planned' then raise exception 'This session is not open for check-in.'; end if;
  return 'TRN:' || s.id::text || ':' || slot || ':' || app.trn_session_sig(s, slot);
end $$;

-- Check in by scanning the trainer's QR. Works from the field app's offline queue: the phone's scan time must be within the
-- code's minute (or the 3 minutes before), inside the session's time (from 30 minutes before the start to the end), and not after the server's clock.
create or replace function public.trn_check_in(p_id uuid, p_code text, p_device_time timestamptz) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); parts text[] := string_to_array(trim(p_code), ':'); s trn.sessions; slot bigint; at timestamptz := least(coalesce(p_device_time, now()), now()); sp trn.session_people;
begin
  if me is null then raise exception 'Sign in first.'; end if;
  if array_length(parts, 1) is distinct from 4 or parts[1] <> 'TRN' then raise exception 'This is not a training check-in code.'; end if;
  begin select * into s from trn.sessions where id = parts[2]::uuid; slot := parts[3]::bigint; exception when others then raise exception 'This is not a training check-in code.'; end;
  if s.id is null or s.status <> 'planned' then raise exception 'This session is not open for check-in.'; end if;
  if app.trn_session_sig(s, slot) <> parts[4] then raise exception 'This check-in code is not valid.'; end if;
  if floor(extract(epoch from at) / 60) - slot not between -1 and 3 then raise exception 'This code has expired. Scan the code on the screen again.'; end if;
  if at < s.starts_at - interval '30 minutes' or at > s.ends_at then raise exception 'Check-in is open from 30 minutes before the session until it ends.'; end if;
  select * into sp from trn.session_people where session_id = s.id and employee_id = me;
  if sp.session_id is null then
    if s.capacity is not null and (select count(*) from trn.session_people where session_id = s.id) >= s.capacity then raise exception 'The session is full. Ask the trainer.'; end if;
    insert into trn.session_people (session_id, employee_id, invited, checked_in_at, check_in_how, added_by) values (s.id, me, false, at, 'qr', me) returning * into sp;
  elsif sp.checked_in_at is null then
    update trn.session_people set checked_in_at = at, check_in_how = 'qr' where session_id = s.id and employee_id = me returning * into sp;
  end if;
  return jsonb_build_object('session', s.ref, 'checked_in_at', sp.checked_in_at, 'invited', sp.invited);
end $$;

-- The trainer ticks someone as present (or takes the tick off), or adds a walk-in
create or replace function public.trn_session_mark(p_session uuid, p_emp uuid, p_present boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(array['admin', 'trainer']); s trn.sessions;
begin
  select * into s from trn.sessions where id = p_session;
  if s.id is null or s.status <> 'planned' then raise exception 'Only planned sessions can be changed.'; end if;
  if not exists (select 1 from people.employees where id = p_emp and status = 'active') then raise exception 'Choose an active person.'; end if;
  insert into trn.session_people (session_id, employee_id, invited, checked_in_at, check_in_how, added_by)
  values (s.id, p_emp, false, case when p_present then now() end, case when p_present then 'trainer' end, me)
  on conflict (session_id, employee_id) do update set checked_in_at = case when p_present then coalesce(trn.session_people.checked_in_at, now()) end,
    check_in_how = case when p_present then coalesce(trn.session_people.check_in_how, 'trainer') end;
end $$;

-- Close the session with each person's result. Passed or attended finishes their open training for the course
-- (or adds a finished record if they had none); failed keeps it open; absent changes nothing.
create or replace function public.trn_session_close(p_session uuid, p_results jsonb) returns int
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(array['admin', 'trainer']); s trn.sessions; c trn.courses; r jsonb; res text; sc int; emp uuid; aid uuid; rl trn.rules; n int := 0;
  day date;
begin
  select * into s from trn.sessions where id = p_session for update;
  if s.id is null or s.status <> 'planned' then raise exception 'This session is already closed.'; end if;
  if s.starts_at > now() then raise exception 'The session has not started yet.'; end if;
  select * into c from trn.courses where id = s.course_id;
  day := (s.starts_at at time zone 'Asia/Bangkok')::date;
  for r in select * from jsonb_array_elements(coalesce(p_results, '[]'::jsonb)) loop
    emp := (r->>'employee_id')::uuid; res := r->>'result'; sc := nullif(r->>'score', '')::int;
    if res is null or res not in ('passed', 'attended', 'failed', 'absent') then raise exception 'Choose a result for everyone.'; end if;
    if not exists (select 1 from trn.session_people where session_id = s.id and employee_id = emp) then raise exception 'Someone in the results is not on this session.'; end if;
    if res = 'passed' and c.pass_mark is not null and sc is not null and sc < c.pass_mark then raise exception 'A score of % is below the pass mark of %.', sc, c.pass_mark; end if;
    update trn.session_people set result = res, score = sc where session_id = s.id and employee_id = emp;
    if res = 'absent' then continue; end if;
    aid := null;
    select id into aid from trn.assignments where course_id = s.course_id and employee_id = emp and status = 'assigned';
    if res = 'failed' then
      if aid is not null then update trn.assignments set result = 'failed', score = sc, note = 'Session ' || s.ref, recorded_by = me, recorded_at = now() where id = aid; end if;
    else
      if aid is null then
        insert into trn.assignments (course_id, employee_id, due_on, status, completed_on, result, score, note, recorded_by, recorded_at, created_by)
        values (s.course_id, emp, day, 'done', day, res, sc, 'Session ' || s.ref, me, now(), me);
      else
        update trn.assignments set status = 'done', completed_on = day, result = res, score = sc, note = 'Session ' || s.ref, recorded_by = me, recorded_at = now() where id = aid;
        rl := null;
        select r2.* into rl from trn.rules r2 join trn.assignments a on a.rule_id = r2.id where a.id = aid;
        if rl.id is not null and rl.active and rl.repeat_months is not null then
          insert into trn.assignments (course_id, employee_id, rule_id, due_on, created_by) values (s.course_id, emp, rl.id, (day + make_interval(months => rl.repeat_months))::date, me) on conflict do nothing;
        end if;
      end if;
    end if;
    n := n + 1;
  end loop;
  if exists (select 1 from trn.session_people where session_id = s.id and result is null) then raise exception 'Give a result for everyone on the list (absent for people who did not come).'; end if;
  update trn.sessions set status = 'done', closed_by = me, closed_at = now() where id = s.id;
  return n;
end $$;

create or replace function public.trn_session_cancel(p_session uuid, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(array['admin', 'trainer']);
begin
  if coalesce(trim(p_note), '') = '' then raise exception 'Say why.'; end if;
  update trn.sessions set status = 'cancelled', note = trim(p_note), closed_by = me, closed_at = now() where id = p_session and status = 'planned';
  if not found then raise exception 'Only planned sessions can be cancelled.'; end if;
end $$;

revoke execute on function app.trn_session_sig(trn.sessions, bigint) from public, anon, authenticated;
revoke execute on function public.trn_session_save(jsonb), public.trn_session_invite(uuid, uuid[]), public.trn_session_uninvite(uuid, uuid), public.trn_session_qr(uuid),
  public.trn_check_in(uuid, text, timestamptz), public.trn_session_mark(uuid, uuid, boolean), public.trn_session_close(uuid, jsonb), public.trn_session_cancel(uuid, text) from public, anon;
grant execute on function public.trn_session_save(jsonb), public.trn_session_invite(uuid, uuid[]), public.trn_session_uninvite(uuid, uuid), public.trn_session_qr(uuid),
  public.trn_check_in(uuid, text, timestamptz), public.trn_session_mark(uuid, uuid, boolean), public.trn_session_close(uuid, jsonb), public.trn_session_cancel(uuid, text) to authenticated;

do $do$
declare d text;
begin
  d := pg_get_functiondef('app.clear_groups()'::regprocedure);
  d := replace(d, $x$'Training records and assignment rules', 'บันทึกการฝึกอบรมและกฎการมอบหมาย', array['trn.assignments', 'trn.rules']$x$,
    $x$'Training records, sessions and assignment rules', 'บันทึกการฝึกอบรม รอบอบรม และกฎการมอบหมาย', array['trn.session_people', 'trn.sessions', 'trn.assignments', 'trn.rules']$x$);
  if position('trn.sessions' in d) = 0 then raise exception 'clear_groups not changed'; end if;
  execute d;
  d := pg_get_functiondef('app.clear_order()'::regprocedure);
  d := replace(d, $x$'trn.licences', 'trn.assignments',$x$, $x$'trn.licences', 'trn.session_people', 'trn.sessions', 'trn.assignments',$x$);
  if position('trn.sessions' in d) = 0 then raise exception 'clear_order not changed'; end if;
  execute d;
  d := pg_get_functiondef('public.admin_clear_data(text[],text)'::regprocedure);
  d := replace(d, $x$perform setval('trn.course_no', 1, false); end if;$x$, $x$perform setval('trn.course_no', 1, false); end if;
  if not exists (select 1 from trn.sessions) then perform setval('trn.session_no', 1, false); end if;$x$);
  if position('trn.session_no' in d) = 0 then raise exception 'admin_clear_data not changed'; end if;
  execute d;
end $do$;
