-- Training: Self-learning Center. A library of open courses, a resource library (guides, policies, recordings) where a
-- resource can ask people to confirm "I have read this", learning paths (ordered sets of courses that rules can give),
-- and a record of who opened what. Learning hours are counted from finished courses.
alter table trn.courses add column featured boolean not null default false;

create table trn.resources (
  id            uuid primary key default gen_random_uuid(),
  title         text not null,
  title_th      text,
  kind          text not null default 'document' check (kind in ('document', 'video', 'recording', 'link')),
  category      text not null default 'other' check (category in ('security_awareness', 'safety', 'compliance', 'onboarding', 'skills', 'leadership', 'other')),
  language      text not null default 'both' check (language in ('en', 'th', 'both')),
  description   text,
  file_path     text check (file_path ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.pdf$'),
  link          text check (link is null or link ~* '^https://'),
  featured      boolean not null default false,
  active        boolean not null default true,
  ack_scope     text not null default 'none' check (ack_scope in ('none', 'everyone', 'unit', 'position')),
  ack_unit_id   uuid references people.units(id) on delete set null,
  ack_position  text,
  ack_days      int not null default 14 check (ack_days between 1 and 365),
  version       int not null default 1,
  version_at    timestamptz not null default now(),
  created_by    uuid not null references people.employees(id),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create table trn.acks (
  id          uuid primary key default gen_random_uuid(),
  resource_id uuid not null references trn.resources(id) on delete cascade,
  version     int not null,
  employee_id uuid not null references people.employees(id) on delete cascade,
  acked_at    timestamptz not null default now(),
  unique (resource_id, version, employee_id)
);
create table trn.views (
  id          uuid primary key default gen_random_uuid(),
  kind        text not null check (kind in ('course', 'resource')),
  item_id     uuid not null,
  employee_id uuid not null references people.employees(id) on delete cascade,
  first_at    timestamptz not null default now(),
  last_at     timestamptz not null default now(),
  opens       int not null default 1,
  unique (kind, item_id, employee_id)
);
create table trn.paths (
  id          uuid primary key default gen_random_uuid(),
  title       text not null,
  title_th    text,
  description text,
  featured    boolean not null default false,
  active      boolean not null default true,
  created_by  uuid not null references people.employees(id),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create unique index on trn.paths (lower(title));
create table trn.path_courses (
  id        uuid primary key default gen_random_uuid(),
  path_id   uuid not null references trn.paths(id) on delete cascade,
  course_id uuid not null references trn.courses(id) on delete cascade,
  sort      int not null default 0,
  unique (path_id, course_id)
);
-- a rule gives either one course or a whole path
alter table trn.rules alter column course_id drop not null;
alter table trn.rules add column path_id uuid references trn.paths(id) on delete cascade;
alter table trn.rules add constraint rules_course_or_path check ((course_id is null) <> (path_id is null));

create trigger touch before update on trn.resources for each row execute function app.touch();
create trigger touch before update on trn.paths for each row execute function app.touch();
create trigger track after insert or update or delete on trn.resources for each row execute function audit.track();
create trigger track after insert or update or delete on trn.acks for each row execute function audit.track();
create trigger track after insert or update or delete on trn.paths for each row execute function audit.track();
create trigger track after insert or update or delete on trn.path_courses for each row execute function audit.track();

alter table trn.resources enable row level security;
alter table trn.acks enable row level security;
alter table trn.views enable row level security;
alter table trn.paths enable row level security;
alter table trn.path_courses enable row level security;
create policy read_resources on trn.resources for select to authenticated using ((select app.me()) is not null and (active or (select app.trn_role()) is not null));
create policy read_acks on trn.acks for select to authenticated using (app.trn_sees(employee_id));
create policy read_views on trn.views for select to authenticated using (app.trn_sees(employee_id));
create policy read_paths on trn.paths for select to authenticated using ((select app.me()) is not null);
create policy read_path_courses on trn.path_courses for select to authenticated using ((select app.me()) is not null);
grant select on trn.resources, trn.acks, trn.views, trn.paths, trn.path_courses to authenticated;

-- Does a resource ask this person to confirm they read it?
create or replace function app.trn_res_covers(r trn.resources, e people.employees) returns boolean
language sql stable security definer set search_path = '' as $$
  select r.active and e.status = 'active' and case r.ack_scope
    when 'everyone' then true
    when 'unit' then r.ack_unit_id is not null and e.unit_id in (select app.unit_tree(r.ack_unit_id))
    when 'position' then lower(trim(coalesce(e.position, ''))) = lower(trim(coalesce(r.ack_position, '')))
    else false end;
$$;
create or replace function app.trn_res_needs_me(p_res uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from trn.resources r join people.employees e on e.id = app.me()
    where r.id = p_res and app.trn_res_covers(r, e)
      and not exists (select 1 from trn.acks a where a.resource_id = r.id and a.version = r.version and a.employee_id = e.id));
$$;
-- How many people a resource covers, and how many have confirmed the current version (for the Training Team)
create or replace function app.trn_res_counts(p_res uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('covered', count(*), 'acked', count(*) filter (where exists (select 1 from trn.acks a where a.resource_id = r.id and a.version = r.version and a.employee_id = e.id)),
    'opened', (select count(*) from trn.views v where v.kind = 'resource' and v.item_id = r.id))
  from trn.resources r join people.employees e on app.trn_res_covers(r, e) where r.id = p_res group by r.id, r.version;
$$;

create view public.trn_resources with (security_invoker = true) as
  select r.*, u.name ack_unit_name, app.trn_res_needs_me(r.id) needs_my_ack,
    (r.version_at at time zone 'Asia/Bangkok')::date + r.ack_days ack_due_on,
    case when app.trn_role() is not null then app.trn_res_counts(r.id) end counts
  from trn.resources r left join people.units u on u.id = r.ack_unit_id;
create view public.trn_paths with (security_invoker = true) as
  select p.*, coalesce((select jsonb_agg(pc.course_id order by pc.sort) from trn.path_courses pc where pc.path_id = p.id), '[]'::jsonb) course_ids
  from trn.paths p;
drop view public.trn_rules;
create view public.trn_rules with (security_invoker = true) as
  select r.*, c.code course_code, c.title course_title, p.title path_title, u.code unit_code, u.name unit_name,
    (select count(*) from trn.assignments a where a.rule_id = r.id)::int assigned_n
  from trn.rules r left join trn.courses c on c.id = r.course_id left join trn.paths p on p.id = r.path_id left join people.units u on u.id = r.unit_id;
create view public.trn_acks with (security_invoker = true) as
  select a.*, e.employee_no, e.full_name, e.unit_id, e.supervisor_id from trn.acks a join people.employees e on e.id = a.employee_id;
grant select on public.trn_resources, public.trn_paths, public.trn_rules, public.trn_acks to authenticated;

-- Rules that give a path give every course in it
create or replace function app.trn_sync(p_rule uuid default null, p_emp uuid default null) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  insert into trn.assignments (course_id, employee_id, rule_id, due_on, created_by)
  select distinct on (x.cid, e.id) x.cid, e.id, r.id,
    greatest(r.starts_on, coalesce(e.joined_on, r.starts_on), (now() at time zone 'Asia/Bangkok')::date) + r.due_days, r.created_by
  from trn.rules r
  cross join lateral (select r.course_id cid where r.course_id is not null union select pc.course_id from trn.path_courses pc where pc.path_id = r.path_id) x
  join trn.courses c on c.id = x.cid and c.active
  cross join people.employees e
  where r.active and (p_rule is null or r.id = p_rule) and (p_emp is null or e.id = p_emp)
    and (r.path_id is null or exists (select 1 from trn.paths p where p.id = r.path_id and p.active))
    and r.starts_on <= (now() at time zone 'Asia/Bangkok')::date + 60
    and app.trn_rule_covers(r, e)
    and not exists (select 1 from trn.assignments a where a.course_id = x.cid and a.employee_id = e.id and a.status = 'assigned')
    and not exists (select 1 from trn.assignments a where a.course_id = x.cid and a.employee_id = e.id and a.status in ('done', 'waived')
      and (r.repeat_months is null or a.completed_on is null or (a.completed_on + make_interval(months => r.repeat_months))::date > (now() at time zone 'Asia/Bangkok')::date))
  order by x.cid, e.id, r.due_days
  on conflict do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.trn_rule_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(); r trn.rules; rid uuid := nullif(p->>'id', '')::uuid; n int; cid uuid := nullif(p->>'course_id', '')::uuid; pid uuid := nullif(p->>'path_id', '')::uuid;
begin
  if (cid is null) = (pid is null) then raise exception 'Choose a course or a learning path.'; end if;
  if cid is not null and not exists (select 1 from trn.courses where id = cid and active) then raise exception 'Choose an active course.'; end if;
  if pid is not null and not exists (select 1 from trn.paths where id = pid and active) then raise exception 'Choose an active learning path.'; end if;
  if p->>'scope' = 'unit' and nullif(p->>'unit_id', '') is null then raise exception 'Choose the unit.'; end if;
  if p->>'scope' = 'position' and coalesce(trim(p->>'position'), '') = '' then raise exception 'Give the position.'; end if;
  if rid is null then
    insert into trn.rules (course_id, path_id, scope, unit_id, position, due_days, repeat_months, starts_on, note, created_by)
    values (cid, pid, p->>'scope', case when p->>'scope' = 'unit' then (p->>'unit_id')::uuid end, case when p->>'scope' = 'position' then trim(p->>'position') end,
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

-- Add or change a resource. "Ask again" makes it a new version, so everyone it covers confirms again.
create or replace function public.trn_resource_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(); r trn.resources; rid uuid := nullif(p->>'id', '')::uuid; f text := nullif(p->>'file_path', ''); sc text := coalesce(nullif(p->>'ack_scope', ''), 'none');
begin
  if coalesce(trim(p->>'title'), '') = '' then raise exception 'Give the resource a name.'; end if;
  if nullif(trim(p->>'link'), '') is not null and trim(p->>'link') !~* '^https://' then raise exception 'The link must start with https://'; end if;
  if f is not null and (rid is null or f !~ ('^' || rid::text || '/')) then raise exception 'Save the resource first, then attach the file.'; end if;
  if sc = 'unit' and nullif(p->>'ack_unit_id', '') is null then raise exception 'Choose the unit.'; end if;
  if sc = 'position' and coalesce(trim(p->>'ack_position'), '') = '' then raise exception 'Give the position.'; end if;
  if rid is null then
    insert into trn.resources (title, title_th, kind, category, language, description, link, featured, ack_scope, ack_unit_id, ack_position, ack_days, created_by)
    values (trim(p->>'title'), nullif(trim(p->>'title_th'), ''), coalesce(nullif(p->>'kind', ''), 'document'), coalesce(nullif(p->>'category', ''), 'other'),
      coalesce(nullif(p->>'language', ''), 'both'), nullif(trim(p->>'description'), ''), nullif(trim(p->>'link'), ''), coalesce((p->>'featured')::boolean, false),
      sc, case when sc = 'unit' then (p->>'ack_unit_id')::uuid end, case when sc = 'position' then trim(p->>'ack_position') end, coalesce(nullif(p->>'ack_days', '')::int, 14), me)
    returning * into r;
  else
    update trn.resources set title = trim(p->>'title'), title_th = nullif(trim(p->>'title_th'), ''), kind = coalesce(nullif(p->>'kind', ''), kind),
      category = coalesce(nullif(p->>'category', ''), category), language = coalesce(nullif(p->>'language', ''), language), description = nullif(trim(p->>'description'), ''),
      link = nullif(trim(p->>'link'), ''), featured = coalesce((p->>'featured')::boolean, featured), active = coalesce((p->>'active')::boolean, active),
      ack_scope = sc, ack_unit_id = case when sc = 'unit' then (p->>'ack_unit_id')::uuid end, ack_position = case when sc = 'position' then trim(p->>'ack_position') end,
      ack_days = coalesce(nullif(p->>'ack_days', '')::int, ack_days), file_path = coalesce(f, file_path),
      version = version + case when coalesce((p->>'ask_again')::boolean, false) then 1 else 0 end,
      version_at = case when coalesce((p->>'ask_again')::boolean, false) then now() else version_at end
     where id = rid returning * into r;
    if r.id is null then raise exception 'Resource not found.'; end if;
  end if;
  return to_jsonb(r);
end $$;

-- "I have read and understood this" for the current version
create or replace function public.trn_ack(p_res uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r trn.resources; a trn.acks;
begin
  if me is null then raise exception 'Sign in first.'; end if;
  select * into r from trn.resources where id = p_res and active;
  if r.id is null then raise exception 'Not found.'; end if;
  if r.ack_scope = 'none' then raise exception 'This one does not need a confirmation.'; end if;
  if not exists (select 1 from trn.views v where v.kind = 'resource' and v.item_id = r.id and v.employee_id = me) then raise exception 'Open it first, then confirm.'; end if;
  insert into trn.acks (resource_id, version, employee_id) values (r.id, r.version, me) on conflict do nothing returning * into a;
  return jsonb_build_object('version', r.version);
end $$;

-- Note that someone opened a course or resource
create or replace function public.trn_touch(p_kind text, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  if me is null or p_kind not in ('course', 'resource') then return; end if;
  if p_kind = 'course' and not exists (select 1 from trn.courses where id = p_id) then return; end if;
  if p_kind = 'resource' and not exists (select 1 from trn.resources where id = p_id) then return; end if;
  insert into trn.views (kind, item_id, employee_id) values (p_kind, p_id, me)
  on conflict (kind, item_id, employee_id) do update set last_at = now(), opens = trn.views.opens + 1;
end $$;

create or replace function public.trn_path_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(); x trn.paths; pid uuid := nullif(p->>'id', '')::uuid; ids uuid[]; i int; rr record;
begin
  if coalesce(trim(p->>'title'), '') = '' then raise exception 'Give the path a name.'; end if;
  if exists (select 1 from trn.paths t where lower(t.title) = lower(trim(p->>'title')) and t.id is distinct from pid) then raise exception 'A path with this name already exists.'; end if;
  select array_agg(v::uuid) into ids from jsonb_array_elements_text(coalesce(p->'course_ids', '[]'::jsonb)) v;
  if coalesce(cardinality(ids), 0) < 1 then raise exception 'Add at least one course.'; end if;
  if (select count(*) from trn.courses where id = any (ids)) <> cardinality(ids) then raise exception 'A course in the list was not found.'; end if;
  if pid is null then
    insert into trn.paths (title, title_th, description, featured, created_by) values (trim(p->>'title'), nullif(trim(p->>'title_th'), ''), nullif(trim(p->>'description'), ''),
      coalesce((p->>'featured')::boolean, false), me) returning * into x;
  else
    update trn.paths set title = trim(p->>'title'), title_th = nullif(trim(p->>'title_th'), ''), description = nullif(trim(p->>'description'), ''),
      featured = coalesce((p->>'featured')::boolean, featured), active = coalesce((p->>'active')::boolean, active) where id = pid returning * into x;
    if x.id is null then raise exception 'Path not found.'; end if;
    delete from trn.path_courses where path_id = x.id and course_id <> all (ids);
  end if;
  for i in 1..cardinality(ids) loop
    insert into trn.path_courses (path_id, course_id, sort) values (x.id, ids[i], i) on conflict (path_id, course_id) do update set sort = excluded.sort;
  end loop;
  -- courses added to a path go to the people its rules cover
  for rr in select id from trn.rules where path_id = x.id and active loop perform app.trn_sync(rr.id); end loop;
  return to_jsonb(x);
end $$;

revoke execute on function app.trn_res_covers(trn.resources, people.employees) from public, anon, authenticated;
revoke execute on function app.trn_res_counts(uuid) from public, anon;
revoke execute on function app.trn_res_needs_me(uuid) from public, anon;
grant execute on function app.trn_res_needs_me(uuid) to authenticated;
grant execute on function app.trn_res_counts(uuid) to authenticated;
revoke execute on function public.trn_resource_save(jsonb), public.trn_ack(uuid), public.trn_touch(text, uuid), public.trn_path_save(jsonb) from public, anon;
grant execute on function public.trn_resource_save(jsonb), public.trn_ack(uuid), public.trn_touch(text, uuid), public.trn_path_save(jsonb) to authenticated;

do $do$
declare d text;
begin
  d := pg_get_functiondef('app.clear_groups()'::regprocedure);
  d := replace(d, $x$array['trn.attempts', 'trn.pin_fails',$x$, $x$array['trn.acks', 'trn.views', 'trn.attempts', 'trn.pin_fails',$x$);
  d := replace(d, $x$'Training records, sessions, quiz tries and assignment rules', 'บันทึกการฝึกอบรม รอบอบรม การทำแบบทดสอบ และกฎการมอบหมาย'$x$,
    $x$'Training records, sessions, quiz tries, read confirmations and assignment rules', 'บันทึกการฝึกอบรม รอบอบรม การทำแบบทดสอบ การยืนยันการอ่าน และกฎการมอบหมาย'$x$);
  d := replace(d, $x$'Training courses and quiz questions (readings stay in storage)', 'หลักสูตรฝึกอบรมและคำถามแบบทดสอบ (ไฟล์เอกสารยังอยู่ในที่เก็บ)', array['trn.questions', 'trn.courses']$x$,
    $x$'Training courses, quiz questions, learning paths and resources (files stay in storage)', 'หลักสูตรฝึกอบรม คำถามแบบทดสอบ เส้นทางการเรียนรู้ และแหล่งเรียนรู้ (ไฟล์ยังอยู่ในที่เก็บ)', array['trn.path_courses', 'trn.paths', 'trn.resources', 'trn.questions', 'trn.courses']$x$);
  if position('trn.acks' in d) = 0 or position('trn.paths' in d) = 0 then raise exception 'clear_groups not changed'; end if;
  execute d;
  d := pg_get_functiondef('app.clear_order()'::regprocedure);
  d := replace(d, $x$'trn.licences', 'trn.attempts',$x$, $x$'trn.licences', 'trn.acks', 'trn.views', 'trn.attempts',$x$);
  d := replace(d, $x$'trn.rules', 'trn.questions', 'trn.courses',$x$, $x$'trn.rules', 'trn.path_courses', 'trn.paths', 'trn.resources', 'trn.questions', 'trn.courses',$x$);
  if position('trn.acks' in d) = 0 or position('trn.paths' in d) = 0 then raise exception 'clear_order not changed'; end if;
  execute d;
end $do$;

-- who opened what, read through the same rules
create view public.trn_views with (security_invoker = true) as select * from trn.views;
grant select on public.trn_views to authenticated;
-- the Training Team can pin a course to the top of the Learning center
do $p$
declare d text := pg_get_functiondef('public.trn_course_save(jsonb)'::regprocedure);
begin
  if position('featured' in d) > 0 then return; end if;
  if position('quiz_size = nullif(p->>''quiz_size'', '''')::int, max_attempts' in d) = 0 then raise exception 'trn_course_save changed; patch by hand'; end if;
  d := replace(d, 'quiz_size = nullif(p->>''quiz_size'', '''')::int, max_attempts', 'featured = coalesce((p->>''featured'')::boolean, featured), quiz_size = nullif(p->>''quiz_size'', '''')::int, max_attempts');
  d := replace(d, 'self_paced, quiz_size, max_attempts, created_by)', 'self_paced, quiz_size, max_attempts, featured, created_by)');
  d := replace(d, 'nullif(p->>''max_attempts'', '''')::int, me)', 'nullif(p->>''max_attempts'', '''')::int, coalesce((p->>''featured'')::boolean, false), me)');
  execute d;
end $p$;
