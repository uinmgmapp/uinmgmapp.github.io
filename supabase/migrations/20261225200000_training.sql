-- Training platform, part 1: courses, assignment rules and training records.
-- Run by the HR Training Team (access 'training', role admin or trainer). Everyone sees their own training,
-- managers see their direct reports'. Rules assign courses to everyone, a unit (with its sub-units), a position
-- or new joiners; a repeating rule makes the next round when one is recorded as done.
create schema if not exists trn;
grant usage on schema trn to authenticated;
create sequence trn.course_no;

create table trn.courses (
  id             uuid primary key default gen_random_uuid(),
  code           text not null unique default 'TC-' || lpad(nextval('trn.course_no')::text, 3, '0'),
  title          text not null,
  title_th       text,
  kind           text not null default 'classroom' check (kind in ('classroom', 'online', 'on_the_job', 'external')),
  category       text not null default 'skills' check (category in ('security_awareness', 'safety', 'compliance', 'onboarding', 'skills', 'leadership', 'other')),
  description    text,
  link           text check (link is null or link ~* '^https://'),
  hours          numeric(6,2) check (hours is null or hours >= 0),
  provider       text,
  pass_mark      int check (pass_mark is null or pass_mark between 0 and 100),
  active         boolean not null default true,
  created_by     uuid not null references people.employees(id),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create unique index on trn.courses (lower(title));

create table trn.rules (
  id             uuid primary key default gen_random_uuid(),
  course_id      uuid not null references trn.courses(id) on delete cascade,
  scope          text not null check (scope in ('everyone', 'unit', 'position', 'joiners')),
  unit_id        uuid references people.units(id) on delete cascade,
  position       text,
  due_days       int not null default 30 check (due_days between 0 and 730),
  repeat_months  int check (repeat_months is null or repeat_months between 1 and 120),
  starts_on      date not null default (now() at time zone 'Asia/Bangkok')::date,
  active         boolean not null default true,
  note           text,
  created_by     uuid not null references people.employees(id),
  created_at     timestamptz not null default now(),
  check (scope <> 'unit' or unit_id is not null),
  check (scope <> 'position' or coalesce(trim(position), '') <> '')
);
create index on trn.rules (course_id);

create table trn.assignments (
  id             uuid primary key default gen_random_uuid(),
  course_id      uuid not null references trn.courses(id) on delete cascade,
  employee_id    uuid not null references people.employees(id) on delete cascade,
  rule_id        uuid references trn.rules(id) on delete set null,
  due_on         date not null,
  status         text not null default 'assigned' check (status in ('assigned', 'done', 'waived', 'cancelled')),
  completed_on   date,
  result         text check (result in ('passed', 'failed', 'attended')),
  score          int check (score is null or score between 0 and 100),
  note           text,
  recorded_by    uuid references people.employees(id),
  recorded_at    timestamptz,
  created_by     uuid references people.employees(id),
  created_at     timestamptz not null default now(),
  check (status <> 'done' or completed_on is not null)
);
create index on trn.assignments (employee_id, status);
create index on trn.assignments (course_id, status);
-- one open assignment per person and course
create unique index assignments_one_open on trn.assignments (course_id, employee_id) where status = 'assigned';

create trigger touch before update on trn.courses for each row execute function app.touch();
create trigger track after insert or update or delete on trn.courses for each row execute function audit.track();
create trigger track after insert or update or delete on trn.rules for each row execute function audit.track();
create trigger track after insert or update or delete on trn.assignments for each row execute function audit.track();

-- ---------- access ----------
create or replace function app.trn_role() returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_admin() then 'admin' else (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'training') end;
$$;
create or replace function app.need_trn(p_roles text[] default array['admin']) returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  perform app.need_mfa();
  if me is null or coalesce(app.trn_role(), '') <> all (p_roles) then raise exception 'Only the Training Team can do this.' using errcode = '42501'; end if;
  return me;
end $$;
-- may see a person's training: themselves, their supervisor, or the Training Team
create or replace function app.trn_sees(p_emp uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_emp = app.me() or app.trn_role() is not null
    or exists (select 1 from people.employees e where e.id = p_emp and e.supervisor_id = app.me());
$$;

alter table trn.courses enable row level security;
alter table trn.rules enable row level security;
alter table trn.assignments enable row level security;
create policy read_courses on trn.courses for select to authenticated using ((select app.me()) is not null);
create policy read_rules on trn.rules for select to authenticated using ((select app.trn_role()) is not null);
create policy read_assignments on trn.assignments for select to authenticated using (app.trn_sees(employee_id));
grant select on trn.courses, trn.rules, trn.assignments to authenticated;

-- ---------- views ----------
create view public.trn_courses with (security_invoker = true) as
  select c.*,
    (select count(*) from trn.assignments a where a.course_id = c.id and a.status = 'assigned')::int open_n,
    (select count(*) from trn.assignments a where a.course_id = c.id and a.status = 'assigned' and a.due_on < (now() at time zone 'Asia/Bangkok')::date)::int overdue_n,
    (select count(*) from trn.assignments a where a.course_id = c.id and a.status = 'done')::int done_n,
    (select count(*) from trn.rules r where r.course_id = c.id and r.active)::int rules_n
  from trn.courses c;
create view public.trn_rules with (security_invoker = true) as
  select r.*, c.code course_code, c.title course_title, u.code unit_code, u.name unit_name,
    (select count(*) from trn.assignments a where a.rule_id = r.id)::int assigned_n
  from trn.rules r join trn.courses c on c.id = r.course_id left join people.units u on u.id = r.unit_id;
create view public.trn_assignments with (security_invoker = true) as
  select a.*, c.code course_code, c.title course_title, c.title_th course_title_th, c.kind course_kind, c.category, c.link course_link, c.hours,
    e.employee_no, e.full_name, e.full_name_th, e.position, e.unit_id, u.name unit_name, e.supervisor_id, e.status employee_status,
    app.person_name(a.recorded_by) recorded_by_name
  from trn.assignments a join trn.courses c on c.id = a.course_id join people.employees e on e.id = a.employee_id left join people.units u on u.id = e.unit_id;
grant select on public.trn_courses, public.trn_rules, public.trn_assignments to authenticated;

-- ---------- making assignments ----------
-- Unit and every unit under it
create or replace function app.unit_tree(p_unit uuid) returns setof uuid
language sql stable security definer set search_path = '' as $$
  with recursive t(id) as (select p_unit union select u.id from people.units u join t on u.parent_id = t.id) select id from t;
$$;

-- Does rule r cover employee e?
create or replace function app.trn_rule_covers(r trn.rules, e people.employees) returns boolean
language sql stable security definer set search_path = '' as $$
  select e.status = 'active' and case r.scope
    when 'everyone' then true
    when 'unit' then e.unit_id in (select app.unit_tree(r.unit_id))
    when 'position' then lower(trim(coalesce(e.position, ''))) = lower(trim(r.position))
    when 'joiners' then e.joined_on is not null and e.joined_on >= r.starts_on
  end;
$$;

-- Make the assignments that active rules call for. A person is skipped when they already have the course open,
-- or done (for a repeating rule: done within its repeat period; the next round is made when one is recorded).
create or replace function app.trn_sync(p_rule uuid default null, p_emp uuid default null) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  insert into trn.assignments (course_id, employee_id, rule_id, due_on, created_by)
  select distinct on (r.course_id, e.id) r.course_id, e.id, r.id,
    greatest(r.starts_on, coalesce(e.joined_on, r.starts_on), (now() at time zone 'Asia/Bangkok')::date - 0) + r.due_days, r.created_by
  from trn.rules r join trn.courses c on c.id = r.course_id and c.active
  cross join people.employees e
  where r.active and (p_rule is null or r.id = p_rule) and (p_emp is null or e.id = p_emp)
    and r.starts_on <= (now() at time zone 'Asia/Bangkok')::date + 60
    and app.trn_rule_covers(r, e)
    and not exists (select 1 from trn.assignments a where a.course_id = r.course_id and a.employee_id = e.id and a.status = 'assigned')
    and not exists (select 1 from trn.assignments a where a.course_id = r.course_id and a.employee_id = e.id and a.status in ('done', 'waived')
      and (r.repeat_months is null or a.completed_on is null or (a.completed_on + make_interval(months => r.repeat_months))::date > (now() at time zone 'Asia/Bangkok')::date))
  order by r.course_id, e.id, r.due_days
  on conflict do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- New joiners and people who move get what their rules call for; leavers' open training is cancelled.
create or replace function app.trn_on_employee() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'left' and (tg_op = 'INSERT' or old.status <> 'left') then
    update trn.assignments set status = 'cancelled', note = coalesce(note || ' · ', '') || 'Left the company' where employee_id = new.id and status = 'assigned';
  elsif new.status = 'active' and (tg_op = 'INSERT' or old.status <> 'active' or old.unit_id is distinct from new.unit_id
      or old.position is distinct from new.position or old.joined_on is distinct from new.joined_on) then
    perform app.trn_sync(null, new.id);
  end if;
  return null;
end $$;
create trigger trn_employee after insert or update of status, unit_id, position, joined_on on people.employees
  for each row execute function app.trn_on_employee();

-- ---------- RPCs ----------
create or replace function public.trn_people() returns table (id uuid, employee_no text, full_name text, full_name_th text, "position" text, unit_id uuid, unit_name text,
  supervisor_id uuid, status text, joined_on date)
language sql stable security definer set search_path = '' as $$
  select e.id, e.employee_no, e.full_name, e.full_name_th, e.position, e.unit_id, u.name, e.supervisor_id, e.status, e.joined_on
  from people.employees e left join people.units u on u.id = e.unit_id
  where e.status <> 'invited' and (app.trn_role() is not null or e.id = app.me() or e.supervisor_id = app.me())
  order by e.full_name;
$$;

create or replace function public.trn_course_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(); c trn.courses; cid uuid := nullif(p->>'id', '')::uuid;
begin
  if coalesce(trim(p->>'title'), '') = '' then raise exception 'Give the course a name.'; end if;
  if exists (select 1 from trn.courses x where lower(x.title) = lower(trim(p->>'title')) and x.id is distinct from cid) then raise exception 'A course with this name already exists.'; end if;
  if nullif(trim(p->>'link'), '') is not null and trim(p->>'link') !~* '^https://' then raise exception 'The link must start with https://'; end if;
  if cid is null then
    insert into trn.courses (title, title_th, kind, category, description, link, hours, provider, pass_mark, created_by)
    values (trim(p->>'title'), nullif(trim(p->>'title_th'), ''), coalesce(nullif(p->>'kind', ''), 'classroom'), coalesce(nullif(p->>'category', ''), 'skills'),
      nullif(trim(p->>'description'), ''), nullif(trim(p->>'link'), ''), nullif(p->>'hours', '')::numeric, nullif(trim(p->>'provider'), ''), nullif(p->>'pass_mark', '')::int, me)
    returning * into c;
  else
    update trn.courses set title = trim(p->>'title'), title_th = nullif(trim(p->>'title_th'), ''), kind = coalesce(nullif(p->>'kind', ''), kind),
      category = coalesce(nullif(p->>'category', ''), category), description = nullif(trim(p->>'description'), ''), link = nullif(trim(p->>'link'), ''),
      hours = nullif(p->>'hours', '')::numeric, provider = nullif(trim(p->>'provider'), ''), pass_mark = nullif(p->>'pass_mark', '')::int,
      active = coalesce((p->>'active')::boolean, active)
     where id = cid returning * into c;
    if c.id is null then raise exception 'Course not found.'; end if;
  end if;
  return to_jsonb(c);
end $$;

-- Save a rule and make its assignments now. Changing who a rule covers never removes training already given.
create or replace function public.trn_rule_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(); r trn.rules; rid uuid := nullif(p->>'id', '')::uuid; n int;
begin
  if not exists (select 1 from trn.courses where id = (p->>'course_id')::uuid and active) then raise exception 'Choose an active course.'; end if;
  if p->>'scope' = 'unit' and nullif(p->>'unit_id', '') is null then raise exception 'Choose the unit.'; end if;
  if p->>'scope' = 'position' and coalesce(trim(p->>'position'), '') = '' then raise exception 'Give the position.'; end if;
  if rid is null then
    insert into trn.rules (course_id, scope, unit_id, position, due_days, repeat_months, starts_on, note, created_by)
    values ((p->>'course_id')::uuid, p->>'scope', case when p->>'scope' = 'unit' then (p->>'unit_id')::uuid end, case when p->>'scope' = 'position' then trim(p->>'position') end,
      coalesce(nullif(p->>'due_days', '')::int, 30), nullif(p->>'repeat_months', '')::int, coalesce(nullif(p->>'starts_on', '')::date, (now() at time zone 'Asia/Bangkok')::date),
      nullif(trim(p->>'note'), ''), me) returning * into r;
  else
    update trn.rules set scope = p->>'scope', unit_id = case when p->>'scope' = 'unit' then (p->>'unit_id')::uuid end,
      position = case when p->>'scope' = 'position' then trim(p->>'position') end, due_days = coalesce(nullif(p->>'due_days', '')::int, due_days),
      repeat_months = nullif(p->>'repeat_months', '')::int, starts_on = coalesce(nullif(p->>'starts_on', '')::date, starts_on), note = nullif(trim(p->>'note'), ''),
      active = coalesce((p->>'active')::boolean, active)
     where id = rid returning * into r;
    if r.id is null then raise exception 'Rule not found.'; end if;
  end if;
  n := case when r.active then app.trn_sync(r.id) else 0 end;
  return to_jsonb(r) || jsonb_build_object('made', n);
end $$;

-- Give a course to chosen people by hand
create or replace function public.trn_assign(p_course uuid, p_people uuid[], p_due date, p_note text default null) returns int
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(array['admin', 'trainer']); n int;
begin
  if not exists (select 1 from trn.courses where id = p_course and active) then raise exception 'Choose an active course.'; end if;
  if p_due is null then raise exception 'Give a due date.'; end if;
  if coalesce(array_length(p_people, 1), 0) = 0 then raise exception 'Choose at least one person.'; end if;
  insert into trn.assignments (course_id, employee_id, due_on, note, created_by)
  select p_course, e.id, p_due, nullif(trim(p_note), ''), me from people.employees e where e.id = any (p_people) and e.status = 'active'
  on conflict do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- Record results for one or more people. A pass (or attendance) finishes the assignment; a fail keeps it open with the result noted.
-- When the rule repeats, the next round is made due from the completion date.
create or replace function public.trn_record(p_ids uuid[], p_on date, p_result text, p_score int default null, p_note text default null) returns int
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(array['admin', 'trainer']); a trn.assignments; r trn.rules; n int := 0; c trn.courses;
begin
  if p_on is null or p_on > (now() at time zone 'Asia/Bangkok')::date then raise exception 'Give the date it was done (not in the future).'; end if;
  if coalesce(p_result, '') not in ('passed', 'failed', 'attended') then raise exception 'Choose the result.'; end if;
  if coalesce(array_length(p_ids, 1), 0) = 0 then raise exception 'Choose at least one person.'; end if;
  for a in select * from trn.assignments where id = any (p_ids) and status = 'assigned' for update loop
    select * into c from trn.courses where id = a.course_id;
    if p_result = 'passed' and c.pass_mark is not null and p_score is not null and p_score < c.pass_mark then
      raise exception 'A score of % is below the pass mark of %.', p_score, c.pass_mark; end if;
    if p_result = 'failed' then
      update trn.assignments set result = 'failed', score = p_score, note = coalesce(nullif(trim(p_note), ''), note), recorded_by = me, recorded_at = now() where id = a.id;
    else
      update trn.assignments set status = 'done', completed_on = p_on, result = p_result, score = p_score, note = coalesce(nullif(trim(p_note), ''), note),
        recorded_by = me, recorded_at = now() where id = a.id;
      select * into r from trn.rules where id = a.rule_id;
      if r.id is not null and r.active and r.repeat_months is not null then
        insert into trn.assignments (course_id, employee_id, rule_id, due_on, created_by)
        values (a.course_id, a.employee_id, r.id, (p_on + make_interval(months => r.repeat_months))::date, me) on conflict do nothing;
      end if;
    end if;
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'None of these are open any more.'; end if;
  return n;
end $$;

-- Excuse someone (waived), cancel a mistaken assignment, or reopen a finished one
create or replace function public.trn_set_status(p_id uuid, p_status text, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(); a trn.assignments;
begin
  if p_status not in ('waived', 'cancelled', 'assigned') then raise exception 'Unknown status.'; end if;
  if p_status <> 'assigned' and coalesce(trim(p_note), '') = '' then raise exception 'Say why.'; end if;
  select * into a from trn.assignments where id = p_id for update;
  if a.id is null then raise exception 'Not found.'; end if;
  if p_status = 'assigned' then
    if exists (select 1 from trn.assignments x where x.course_id = a.course_id and x.employee_id = a.employee_id and x.status = 'assigned' and x.id <> a.id) then
      raise exception 'This person already has this course open.'; end if;
    update trn.assignments set status = 'assigned', completed_on = null, result = null, score = null, recorded_by = me, recorded_at = now(),
      note = coalesce(nullif(trim(p_note), ''), note) where id = p_id returning * into a;
  else
    if a.status <> 'assigned' then raise exception 'Only open training can be waived or cancelled.'; end if;
    update trn.assignments set status = p_status, completed_on = case when p_status = 'waived' then (now() at time zone 'Asia/Bangkok')::date end,
      note = trim(p_note), recorded_by = me, recorded_at = now() where id = p_id returning * into a;
  end if;
  return to_jsonb(a);
end $$;

revoke execute on function app.trn_role(), app.need_trn(text[]), app.trn_sees(uuid), app.unit_tree(uuid), app.trn_rule_covers(trn.rules, people.employees),
  app.trn_sync(uuid, uuid), app.trn_on_employee() from public, anon;
grant execute on function app.trn_role(), app.need_trn(text[]), app.trn_sees(uuid), app.unit_tree(uuid) to authenticated;
revoke execute on function public.trn_people(), public.trn_course_save(jsonb), public.trn_rule_save(jsonb), public.trn_assign(uuid, uuid[], date, text),
  public.trn_record(uuid[], date, text, int, text), public.trn_set_status(uuid, text, text) from public, anon;
grant execute on function public.trn_people(), public.trn_course_save(jsonb), public.trn_rule_save(jsonb), public.trn_assign(uuid, uuid[], date, text),
  public.trn_record(uuid[], date, text, int, text), public.trn_set_status(uuid, text, text) to authenticated;

-- Nightly: rules whose start date has come, and anyone a rule now covers
select cron.schedule('training-assign', '45 22 * * *', $$select app.trn_sync()$$);

-- Clear data: training records with the rules; courses are master data
do $do$
declare d text;
begin
  d := pg_get_functiondef('app.clear_groups()'::regprocedure);
  d := replace(d, $x$false, 17),$x$, $x$false, 17),
  ('training', 'Training', 'Training records and assignment rules', 'บันทึกการฝึกอบรมและกฎการมอบหมาย', array['trn.assignments', 'trn.rules'], '{}', false, 22),
  ('trn_courses', 'Master data', 'Training courses', 'หลักสูตรฝึกอบรม', array['trn.courses'], array['training'], true, 23),$x$);
  if position('trn.assignments' in d) = 0 then raise exception 'clear_groups not changed'; end if;
  execute d;
  d := pg_get_functiondef('app.clear_order()'::regprocedure);
  d := replace(d, $x$'bd.catalog_parts', 'bd.catalog',$x$, $x$'bd.catalog_parts', 'bd.catalog', 'trn.assignments', 'trn.rules', 'trn.courses',$x$);
  if position('trn.assignments' in d) = 0 then raise exception 'clear_order not changed'; end if;
  execute d;
  d := pg_get_functiondef('public.admin_clear_data(text[],text)'::regprocedure);
  d := replace(d, $x$perform setval('bd.contract_no', 1, false); end if;$x$, $x$perform setval('bd.contract_no', 1, false); end if;
  if not exists (select 1 from trn.courses) then perform setval('trn.course_no', 1, false); end if;$x$);
  if position('trn.course_no' in d) = 0 then raise exception 'admin_clear_data not changed'; end if;
  execute d;
end $do$;
