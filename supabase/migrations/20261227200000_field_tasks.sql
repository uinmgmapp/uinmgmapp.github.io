-- Field app Work page, phases 1 and 2: tasks with Do / Assign / View rights,
-- IT asset PM on the same engine as Facility's equipment inspections, and asset counts on the phone.

-- ---------- which team a job, plan or checklist belongs to ----------
alter table ops.pm_plans add column if not exists team text not null default 'facility' check (team in ('facility', 'it'));
alter table ops.checklists add column if not exists team text not null default 'facility' check (team in ('facility', 'it'));
alter table ops.work_orders add column if not exists team text check (team in ('facility', 'it'));
update ops.work_orders set team = 'facility' where team is null;

-- A job takes its plan's team; a fault on an IT asset goes to IT; everything else to Facility.
create or replace function ops.work_team() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.team is null then
    select p.team into new.team from ops.pm_plans p where p.id = new.plan_id;
  end if;
  if new.team is null then
    select case when g.code in ('IT', 'APP') then 'it' end into new.team
      from ops.assets a join ops.asset_groups g on g.id = a.group_id where a.id = new.asset_id;
  end if;
  new.team := coalesce(new.team, 'facility');
  return new;
end $$;
drop trigger if exists work_team on ops.work_orders;
create trigger work_team before insert on ops.work_orders for each row execute function ops.work_team();
alter table ops.work_orders alter column team set not null;
create index if not exists work_orders_team on ops.work_orders (team, status);

create or replace view public.work_orders with (security_invoker = true) as
 SELECT w.id, w.ref, w.kind, w.status, w.priority, w.title, w.description, w.site_id, s.name AS site_name, w.asset_id, a.code AS asset_code,
    a.name AS asset_name, w.plan_id, w.checklist, w.due_on, w.assignee_id, ae.full_name AS assignee_name, w.created_by, ce.full_name AS created_by_name,
    w.created_at, w.started_at, w.results, w.findings, w.completed_at, w.completed_by, w.verified_by, w.verified_at, w.verify_note, w.updated_at, w.team
   FROM ops.work_orders w
     LEFT JOIN ops.sites s ON s.id = w.site_id
     LEFT JOIN ops.assets a ON a.id = w.asset_id
     LEFT JOIN people.employees ae ON ae.id = w.assignee_id
     LEFT JOIN people.employees ce ON ce.id = w.created_by;

create or replace view public.pm_plans with (security_invoker = true) as
 SELECT p.id, p.code, p.name, p.name_th, p.asset_id, a.code AS asset_code, a.name AS asset_name, COALESCE(p.site_id, a.site_id) AS site_id,
    s.name AS site_name, p.checklist_id, c.name AS checklist_name, p.every_n, p.every_unit, p.next_due, p.lead_days, p.assignee_id,
    e.full_name AS assignee_name, p.priority, p.active, p.team
   FROM ops.pm_plans p
     LEFT JOIN ops.assets a ON a.id = p.asset_id
     LEFT JOIN ops.sites s ON s.id = COALESCE(p.site_id, a.site_id)
     LEFT JOIN ops.checklists c ON c.id = p.checklist_id
     LEFT JOIN people.employees e ON e.id = p.assignee_id;

create or replace view public.checklists with (security_invoker = true) as
 SELECT id, name, name_th, items, active, team FROM ops.checklists;

-- ---------- rights ----------
-- Renames keep what each role can do today: work.do -> inspect.do, patrol -> patrol.do,
-- lead.assign and lead.verify -> inspect.assign (and patrol.assign for whoever could assign).
update app.rights set key = 'inspect.do', grp = 'Equipment inspect', label = 'Do equipment inspections', label_th = 'ทำงานตรวจอุปกรณ์', sort = 20
 where platform = 'field' and key = 'work.do';
update app.rights set key = 'inspect.assign', grp = 'Equipment inspect', label = 'Assign and check equipment inspections', label_th = 'มอบหมายและตรวจรับงานตรวจอุปกรณ์', sort = 21
 where platform = 'field' and key = 'lead.assign';
delete from app.rights where platform = 'field' and key = 'lead.verify';
update app.rights set key = 'patrol.do', grp = 'Patrol', label = 'Walk patrols and scan checkpoints', label_th = 'เดินตรวจและสแกนจุดตรวจ', sort = 30
 where platform = 'field' and key = 'patrol';
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('field', 'inspect.view', 'See all equipment inspections (no changes)', 'ดูงานตรวจอุปกรณ์ทั้งหมด (แก้ไขไม่ได้)', 'Equipment inspect', 22),
  ('field', 'patrol.assign', 'See every round and scan at their sites', 'ดูรอบตรวจและการสแกนทั้งหมดในไซต์ของตน', 'Patrol', 31),
  ('field', 'patrol.view', 'See all patrols (no changes)', 'ดูการเดินตรวจทั้งหมด (แก้ไขไม่ได้)', 'Patrol', 32),
  ('field', 'itpm.do', 'Do IT asset PM jobs', 'ทำงานบำรุงรักษาทรัพย์สินไอที', 'IT asset PM', 40),
  ('field', 'itpm.assign', 'Assign and check IT asset PM jobs', 'มอบหมายและตรวจรับงานบำรุงรักษาไอที', 'IT asset PM', 41),
  ('field', 'itpm.view', 'See all IT asset PM jobs (no changes)', 'ดูงานบำรุงรักษาไอทีทั้งหมด (แก้ไขไม่ได้)', 'IT asset PM', 42),
  ('field', 'count.do', 'Scan assets in counts for their asset groups', 'สแกนทรัพย์สินในการตรวจนับของกลุ่มตน', 'Asset count', 50),
  ('field', 'count.assign', 'Start and close asset counts', 'เริ่มและปิดการตรวจนับทรัพย์สิน', 'Asset count', 51),
  ('field', 'count.view', 'See all asset counts (no changes)', 'ดูการตรวจนับทั้งหมด (แก้ไขไม่ได้)', 'Asset count', 52),
  ('it', 'pm.edit', 'Set up IT asset PM plans and checklists', 'ตั้งค่าแผนบำรุงรักษาและรายการตรวจของไอที', 'IT asset PM', 90)
on conflict do nothing;
update app.rights set sort = 10 where platform = 'field' and key = 'punch';
update app.rights set sort = 11 where platform = 'field' and key = 'report';
update app.rights set sort = 60 where platform = 'field' and key = 'lead.incidents';

-- rename the keys inside every role (built-in and own), for rights and for defaults
create or replace function app.mig_field_keys(a jsonb) returns jsonb language sql immutable set search_path = '' as $$
  select coalesce(jsonb_agg(distinct k), '[]'::jsonb) from (
    select case e when 'work.do' then 'inspect.do' when 'patrol' then 'patrol.do' when 'lead.assign' then 'inspect.assign'
                  when 'lead.verify' then 'inspect.assign' else e end k
      from jsonb_array_elements_text(coalesce(a, '[]'::jsonb)) e
    union all select 'patrol.assign' where coalesce(a, '[]'::jsonb) ? 'lead.assign') x;
$$;
update people.roles set rights = jsonb_set(rights, '{field}', app.mig_field_keys(rights -> 'field')) where rights ? 'field';
update people.roles set defaults = jsonb_set(defaults, '{field}', app.mig_field_keys(defaults -> 'field')) where defaults ? 'field';
drop function app.mig_field_keys(jsonb);
select app.mig_role('it.member', array['access.complete', 'access.request_any', 'access.record', 'review.run', 'review.decide', 'change.edit', 'change.do',
  'change.close', 'change.cancel', 'change.approve', 'leavers.view', 'people.view', 'purchase.check', 'intake.register', 'pm.edit']);

-- ---------- helpers ----------
create or replace function app.field_task(p_team text) returns text language sql immutable set search_path = '' as $$
  select case when p_team = 'it' then 'itpm' else 'inspect' end;
$$;

/** Anyone who carries out a field task, or reports faults, can add log entries and photos. */
create or replace function app.need_field_task() returns uuid language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  if me is null or not (app.can('field', 'inspect.do') or app.can('field', 'itpm.do') or app.can('field', 'patrol.do')
                        or app.can('field', 'count.do') or app.can('field', 'report')) then
    raise exception 'You do not have access to do this in the field app.' using errcode = '42501';
  end if;
  return me;
end $$;
revoke execute on function app.need_field_task() from public, anon;

select app.mig_swap('public.add_log(uuid,text,text,uuid,jsonb,timestamptz)', $o$app.need_right('field', 'work.do')$o$, $n$app.need_field_task()$n$);
select app.mig_swap('public.add_photo(uuid,text,uuid,timestamptz)', $o$app.need_right('field', 'work.do')$o$, $n$app.need_field_task()$n$);
select app.mig_swap('public.patrol_scan(uuid,text,timestamptz,double precision,double precision,text)', $o$app.can('field', 'patrol')$o$, $n$app.can('field', 'patrol.do')$n$);

-- ---------- jobs ----------
create or replace function app.can_see_work(w ops.work_orders) returns boolean language sql stable security definer set search_path = '' as $$
  select app.is_admin()
      or (w.team = 'facility' and app.is_fac())
      or (w.team = 'it' and app.can('it', 'pm.edit'))
      or w.assignee_id = app.me() or w.created_by = app.me()
      or app.can('field', app.field_task(w.team) || '.view')
      or app.can('field', app.field_task(w.team) || '.assign')
      or (app.on_site(w.site_id) and app.can('field', app.field_task(w.team) || '.do'))
      or (w.assignee_id is not null and app.manages(w.assignee_id));
$$;

create or replace function public.start_work(p_id uuid) returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); w ops.work_orders;
begin
  select * into w from ops.work_orders where id = p_id for update;
  if not found or me is null or not app.can_see_work(w) then raise exception 'Job not found.'; end if;
  if not app.can('field', app.field_task(w.team) || '.do') then raise exception 'You do not do this kind of job.' using errcode = '42501'; end if;
  if w.status not in ('open', 'on_hold', 'in_progress') then raise exception 'This job is %.', w.status; end if;
  if w.assignee_id is not null and w.assignee_id <> me then raise exception 'This job is assigned to someone else.' using errcode = '42501'; end if;
  update ops.work_orders set assignee_id = me, status = 'in_progress', started_at = coalesce(started_at, now())
   where id = p_id returning * into w;
  return to_jsonb(w);
end $$;

create or replace function public.save_work(p_id uuid, p_results jsonb, p_findings text, p_status text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); w ops.work_orders; i jsonb; v jsonb; missing text[] := '{}';
begin
  select * into w from ops.work_orders where id = p_id for update;
  if not found or me is null then raise exception 'Job not found.'; end if;
  if not app.can('field', app.field_task(w.team) || '.do') then raise exception 'You do not do this kind of job.' using errcode = '42501'; end if;
  if w.assignee_id is distinct from me then raise exception 'Only the person doing this job can update it.' using errcode = '42501'; end if;
  if w.status in ('closed', 'cancelled') then raise exception 'This job is already %.', w.status; end if;
  if w.status = 'done' and p_status = 'done' then return to_jsonb(w); end if;
  if p_status not in ('in_progress', 'on_hold', 'done') then raise exception 'Unknown status.'; end if;
  if jsonb_typeof(coalesce(p_results, '{}'::jsonb)) <> 'object' then raise exception 'Bad checklist answers.'; end if;
  if p_status = 'done' then
    for i in select * from jsonb_array_elements(w.checklist) loop
      v := p_results -> (i ->> 'key');
      if coalesce((i ->> 'required')::boolean, true) and (v is null or v = 'null'::jsonb or v = '""'::jsonb) then
        missing := missing || (i ->> 'label');
      end if;
    end loop;
    if cardinality(missing) > 0 then
      raise exception 'Fill in: %', array_to_string(missing[1:3], ', ') || case when cardinality(missing) > 3 then ' and more' else '' end;
    end if;
  end if;
  update ops.work_orders set results = coalesce(p_results, '{}'::jsonb), findings = left(p_findings, 4000), status = p_status,
         started_at = coalesce(started_at, now()),
         completed_at = case when p_status = 'done' then now() end,
         completed_by = case when p_status = 'done' then me end
   where id = p_id returning * into w;
  return to_jsonb(w);
end $$;

create or replace function public.assign_work(p_id uuid, p_employee uuid) returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); w ops.work_orders; task text;
begin
  select * into w from ops.work_orders where id = p_id for update;
  if not found or me is null or not app.can_see_work(w) then raise exception 'Job not found.'; end if;
  task := app.field_task(w.team);
  if not app.can('field', task || '.assign') then raise exception 'Only someone who assigns these jobs can do this.' using errcode = '42501'; end if;
  if w.status not in ('open', 'on_hold', 'in_progress') then raise exception 'This job is %.', w.status; end if;
  if p_employee is not null and not exists (select 1 from people.employees e where e.id = p_employee and e.status = 'active'
       and (task || '.do') = any (app.rights_for(e.id, 'field'))) then
    raise exception 'That person does not do this kind of job.';
  end if;
  update ops.work_orders set assignee_id = p_employee, status = case when p_employee is null then 'open' else status end
   where id = p_id returning * into w;
  return to_jsonb(w);
end $$;

create or replace function public.verify_work(p_id uuid, p_ok boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); w ops.work_orders;
begin
  perform app.need_mfa();
  select * into w from ops.work_orders where id = p_id for update;
  if not found or me is null then raise exception 'Job not found.'; end if;
  if w.status <> 'done' then raise exception 'Only finished jobs can be checked.'; end if;
  if w.completed_by = me then raise exception 'You cannot check your own job.' using errcode = '42501'; end if;
  if not (app.is_admin() or app.manages(w.completed_by) or app.can('field', app.field_task(w.team) || '.assign')) then
    raise exception 'Only their supervisor or someone who checks these jobs can do this.' using errcode = '42501';
  end if;
  if not p_ok and nullif(trim(p_note), '') is null then raise exception 'Say what needs redoing.'; end if;
  update ops.work_orders set
    status = case when p_ok then 'closed' else 'in_progress' end,
    verified_by = case when p_ok then me end, verified_at = case when p_ok then now() end,
    completed_at = case when p_ok then completed_at end, completed_by = case when p_ok then completed_by end,
    verify_note = left(p_note, 500)
   where id = p_id returning * into w;
  return to_jsonb(w);
end $$;

/** People who can be given a task's jobs (they hold its Do right). */
create or replace function public.field_task_people(p_task text) returns table (id uuid, full_name text)
language sql stable security definer set search_path = '' as $$
  select e.id, e.full_name from people.employees e
   where e.status = 'active' and p_task in ('inspect', 'itpm', 'patrol', 'count')
     and (app.can('field', p_task || '.assign') or app.can('field', p_task || '.view')
          or (p_task = 'inspect' and app.can('facility', 'pm.edit')) or (p_task = 'itpm' and app.can('it', 'pm.edit')))
     and (p_task || '.do') = any (app.rights_for(e.id, 'field'))
   order by e.full_name;
$$;

-- ---------- plans and checklists, per team ----------
create or replace function app.need_pm_team(p_team text) returns uuid language plpgsql stable security definer set search_path = '' as $$
begin
  if p_team = 'it' then return app.need_right_mfa('it', 'pm.edit'); end if;
  if p_team = 'facility' then return app.need_right_mfa('facility', 'pm.edit'); end if;
  raise exception 'Unknown team.';
end $$;
revoke execute on function app.need_pm_team(text) from public, anon;

create or replace function public.admin_save_plan(p jsonb) returns jsonb language plpgsql security definer set search_path = '' as $$
declare r ops.pm_plans; made integer; tm text := coalesce(nullif(p->>'team', ''), 'facility'); old ops.pm_plans;
begin
  perform app.need_pm_team(tm);
  select * into old from ops.pm_plans where id = nullif(p->>'id', '')::uuid;
  if old.id is not null and old.team <> tm then raise exception 'This plan belongs to another team.' using errcode = '42501'; end if;
  if coalesce(trim(p->>'code'), '') = '' or coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the plan a code and a name.'; end if;
  if nullif(p->>'asset_id', '') is null and nullif(p->>'site_id', '') is null then raise exception 'Choose the equipment or the site.'; end if;
  if nullif(p->>'checklist_id', '') is not null and not exists (select 1 from ops.checklists c where c.id = (p->>'checklist_id')::uuid and c.team = tm) then
    raise exception 'Choose one of your team''s checklists.'; end if;
  insert into ops.pm_plans (id, code, name, name_th, asset_id, site_id, checklist_id, every_n, every_unit, next_due, lead_days, assignee_id, priority, active, team)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), upper(trim(p->>'code')), trim(p->>'name'),
          nullif(p->>'name_th', ''), nullif(p->>'asset_id', '')::uuid, nullif(p->>'site_id', '')::uuid,
          nullif(p->>'checklist_id', '')::uuid, coalesce(nullif(p->>'every_n', '')::integer, 1),
          coalesce(nullif(p->>'every_unit', ''), 'month'), (p->>'next_due')::date,
          coalesce(nullif(p->>'lead_days', '')::integer, 3), nullif(p->>'assignee_id', '')::uuid,
          coalesce(nullif(p->>'priority', ''), 'normal'), coalesce((p->>'active')::boolean, true), tm)
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th,
    asset_id = excluded.asset_id, site_id = excluded.site_id, checklist_id = excluded.checklist_id,
    every_n = excluded.every_n, every_unit = excluded.every_unit, next_due = excluded.next_due,
    lead_days = excluded.lead_days, assignee_id = excluded.assignee_id, priority = excluded.priority, active = excluded.active
  returning * into r;
  made := ops.generate_pm(p_plan => r.id);
  select * into r from ops.pm_plans where id = r.id;
  return to_jsonb(r) || jsonb_build_object('jobs_made', made);
end $$;

create or replace function public.admin_save_checklist(p jsonb) returns jsonb language plpgsql security definer set search_path = '' as $$
declare r ops.checklists; it jsonb; keys text[] := '{}'; tm text := coalesce(nullif(p->>'team', ''), 'facility'); old ops.checklists;
begin
  perform app.need_pm_team(tm);
  select * into old from ops.checklists where id = nullif(p->>'id', '')::uuid;
  if old.id is not null and old.team <> tm then raise exception 'This checklist belongs to another team.' using errcode = '42501'; end if;
  if jsonb_typeof(p->'items') <> 'array' then raise exception 'Checklist items must be a list.'; end if;
  for it in select * from jsonb_array_elements(p->'items') loop
    if coalesce(it->>'key', '') = '' or coalesce(it->>'label', '') = '' then raise exception 'Every item needs a label.'; end if;
    if coalesce(it->>'kind', '') not in ('check', 'number', 'text', 'choice') then raise exception 'Unknown item type: %', it->>'kind'; end if;
    if (it->>'key') = any(keys) then raise exception 'Two items share the key %.', it->>'key'; end if;
    keys := keys || (it->>'key');
  end loop;
  insert into ops.checklists (id, name, name_th, items, active, team)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), trim(p->>'name'), nullif(p->>'name_th', ''),
          p->'items', coalesce((p->>'active')::boolean, true), tm)
  on conflict (id) do update set name = excluded.name, name_th = excluded.name_th, items = excluded.items, active = excluded.active
  returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.admin_run_pm() returns integer language plpgsql security definer set search_path = '' as $$
begin
  if not (app.can('facility', 'pm.edit') or app.can('it', 'pm.edit')) then
    raise exception 'You do not have access to do this.' using errcode = '42501'; end if;
  perform app.need_mfa();
  return ops.generate_pm();
end $$;

-- ---------- patrols: assigners and viewers see every scan ----------
drop policy if exists read_scans on ops.patrol_scans;
create policy read_scans on ops.patrol_scans for select using (
  (select app.is_fac()) or employee_id = (select app.me()) or (select app.can('field', 'patrol.assign')) or (select app.can('field', 'patrol.view')));

-- ---------- asset counts: unexpected and unknown items, and phone access ----------
alter table ops.asset_count_lines add column if not exists unexpected boolean not null default false;
alter table ops.asset_counts add column if not exists unknown_codes text[] not null default '{}';

drop policy if exists read_counts on ops.asset_counts;
create policy read_counts on ops.asset_counts for select using (app.in_group(group_id) or (select app.can('field', 'count.view')));
drop policy if exists read_count_lines on ops.asset_count_lines;
create policy read_count_lines on ops.asset_count_lines for select using (
  exists (select 1 from ops.asset_counts c where c.id = asset_count_lines.count_id and (app.in_group(c.group_id) or app.can('field', 'count.view'))));

create or replace view public.asset_counts with (security_invoker = true) as
 SELECT c.id, c.ref, c.group_id, g.name AS group_name, c.site_id, s.name AS site_name, c.title, c.status, cardinality(c.scope) AS expected,
    (SELECT count(*) FROM ops.asset_count_lines l WHERE l.count_id = c.id AND l.found AND NOT l.unexpected) AS found,
    (SELECT count(*) FROM ops.asset_count_lines l WHERE l.count_id = c.id AND NOT l.unexpected) AS checked,
    c.started_by, app.person_name(c.started_by) AS started_by_name, c.started_at, c.closed_at, c.close_note,
    (SELECT count(*) FROM ops.asset_count_lines l WHERE l.count_id = c.id AND l.unexpected) AS unexpected,
    cardinality(c.unknown_codes) AS unknown
   FROM ops.asset_counts c
     JOIN ops.asset_groups g ON g.id = c.group_id
     LEFT JOIN ops.sites s ON s.id = c.site_id;

create or replace view public.asset_count_lines with (security_invoker = true) as
 SELECT l.count_id, l.asset_id, a.code AS asset_code, a.name AS asset_name, l.found, l.condition, l.note, app.person_name(l.by_id) AS by_name, l.at, l.unexpected
   FROM ops.asset_count_lines l JOIN ops.assets a ON a.id = l.asset_id;

create or replace function app.can_run_count(p_group uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select app.manages_group(p_group) or (app.can('field', 'count.assign') and app.in_group(p_group));
$$;

create or replace function public.count_start(p_group uuid, p_site uuid, p_title text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare c ops.asset_counts; ids uuid[];
begin
  if not app.can_run_count(p_group) then raise exception 'Only someone who runs counts for this group can start one.' using errcode = '42501'; end if;
  select array_agg(id) into ids from ops.assets where group_id = p_group and status <> 'retired' and (p_site is null or site_id = p_site);
  if ids is null then raise exception 'There are no assets to count here.'; end if;
  insert into ops.asset_counts (ref, group_id, site_id, title, scope, started_by)
  values ('CNT-' || lpad(nextval('ops.count_seq')::text, 4, '0'), p_group, p_site, coalesce(nullif(trim(p_title), ''), 'Asset count'), ids, app.me())
  returning * into c;
  return to_jsonb(c) - 'scope';
end $$;

create or replace function public.count_close(p_count uuid, p_note text default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare c ops.asset_counts;
begin
  perform app.need_mfa();
  select * into c from ops.asset_counts where id = p_count for update;
  if not found or not app.can_run_count(c.group_id) then raise exception 'Only someone who runs counts for this group can close one.' using errcode = '42501'; end if;
  if c.status <> 'open' then raise exception 'This count is already %.', c.status; end if;
  update ops.asset_counts set status = 'closed', closed_by = app.me(), closed_at = now(), close_note = left(p_note, 1000)
   where id = p_count returning * into c;
  return jsonb_build_object('ref', c.ref, 'expected', cardinality(c.scope),
    'found', (select count(*) from ops.asset_count_lines l where l.count_id = c.id and l.found and not l.unexpected));
end $$;

-- Scanning an asset that is not on the list records it as unexpected; an unknown code is kept as text.
create or replace function public.count_mark(p_count uuid, p_asset_code text, p_found boolean default true, p_condition text default null, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c ops.asset_counts; a ops.assets; v_code text := upper(trim(p_asset_code)); extra boolean;
begin
  select * into c from ops.asset_counts where id = p_count for update;
  if not found or not app.in_group(c.group_id) then raise exception 'Count not found.'; end if;
  if c.status <> 'open' then raise exception 'This count is closed.'; end if;
  if coalesce(v_code, '') = '' then raise exception 'Scan or type an asset code.'; end if;
  select * into a from ops.assets x where upper(x.code) = v_code;
  if not found then
    if not v_code = any (c.unknown_codes) and cardinality(c.unknown_codes) < 500 then
      update ops.asset_counts set unknown_codes = unknown_codes || left(v_code, 60) where id = c.id;
    end if;
    return jsonb_build_object('asset', v_code, 'unknown', true);
  end if;
  extra := not (a.id = any (c.scope));
  insert into ops.asset_count_lines (count_id, asset_id, found, condition, note, by_id, unexpected)
  values (p_count, a.id, coalesce(p_found, true) or extra, nullif(p_condition, ''), left(p_note, 500), app.me(), extra)
  on conflict (count_id, asset_id) do update set found = excluded.found, condition = excluded.condition, note = excluded.note,
    by_id = excluded.by_id, at = now(), unexpected = excluded.unexpected;
  return jsonb_build_object('asset', a.code, 'name', a.name, 'found', coalesce(p_found, true), 'unexpected', extra);
end $$;

/** One count for the phone: every expected asset with whether it was found, plus unexpected and unknown items. */
create or replace function public.count_detail(p_count uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c ops.asset_counts;
begin
  select * into c from ops.asset_counts where id = p_count;
  if not found or not (app.in_group(c.group_id) or app.can('field', 'count.view')) then raise exception 'Count not found.'; end if;
  return jsonb_build_object(
    'id', c.id, 'ref', c.ref, 'title', c.title, 'status', c.status, 'unknown', to_jsonb(c.unknown_codes),
    'can_scan', app.in_group(c.group_id) and app.can('field', 'count.do'), 'can_close', app.can_run_count(c.group_id),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name, 'location', a.location,
        'found', l.found, 'at', l.at) order by a.location nulls last, a.code), '[]'::jsonb)
      from ops.assets a left join ops.asset_count_lines l on l.count_id = c.id and l.asset_id = a.id where a.id = any (c.scope)),
    'extra', (select coalesce(jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name, 'location', a.location, 'at', l.at) order by l.at), '[]'::jsonb)
      from ops.asset_count_lines l join ops.assets a on a.id = l.asset_id where l.count_id = c.id and l.unexpected));
end $$;

/** Asset groups the person can start a count for. */
create or replace function public.count_groups() returns table (id uuid, code text, name text) language sql stable security definer set search_path = '' as $$
  select g.id, g.code, g.name from ops.asset_groups g where g.active and app.can_run_count(g.id) order by g.name;
$$;

revoke execute on function public.count_detail(uuid), public.count_groups(), public.field_task_people(text) from anon;
