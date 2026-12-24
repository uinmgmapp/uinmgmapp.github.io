-- =====================================================================
-- uinmgm core, phase 2: field operations and preventive maintenance.
-- Assets, checklists, PM plans, work orders, daily log, incidents, photos.
--
-- Same rules as phase 1: tables in ops (not exposed), reads through
-- security_invoker views, writes only through checked functions.
-- Field work runs on a password or passkey session (aal1). Verifying a
-- finished job and closing an incident need MFA (aal2).
-- Finished jobs and incidents write an event to outbox.events for eGRC.
-- =====================================================================

create extension if not exists pg_cron;

-- ---------- helpers ----------
create or replace function app.field_role() returns text
language sql stable security definer set search_path = '' as $$
  select a.role from people.access a where a.employee_id = app.me() and a.platform = 'field';
$$;

-- supervisor in the field app, or admin
create or replace function app.is_field_lead() returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_admin() or coalesce(app.field_role(), '') = 'supervisor';
$$;

create or replace function app.on_site(p_site uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_site is not null and exists (
    select 1 from ops.site_members m where m.site_id = p_site and m.employee_id = app.me());
$$;

create or replace function app.need_field() returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  if me is null or not (app.has_access('field') or app.is_admin()) then
    raise exception 'You do not have access to the field app.' using errcode = '42501';
  end if;
  return me;
end $$;

-- running numbers for readable refs
create sequence ops.wo_seq;
create sequence ops.inc_seq;

-- ---------- assets ----------
create table ops.assets (
  id           uuid primary key default gen_random_uuid(),
  code         text not null unique check (code ~ '^[A-Za-z0-9._-]{2,40}$'),
  name         text not null,
  name_th      text,
  category     text not null default 'General',
  site_id      uuid references ops.sites(id) on delete set null,
  location     text,
  make         text,
  model        text,
  serial_no    text,
  installed_on date,
  criticality  text not null default 'medium' check (criticality in ('low', 'medium', 'high')),
  status       text not null default 'active' check (status in ('active', 'out_of_service', 'retired')),
  notes        text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create index on ops.assets (site_id);
create trigger touch before update on ops.assets for each row execute function app.touch();

-- ---------- checklists ----------
-- items: [{"key":"k1","label":"...","label_th":"...","kind":"check|number|text|choice",
--          "required":true,"unit":"bar","min":1,"max":5,"options":["OK","Not OK"]}]
create table ops.checklists (
  id         uuid primary key default gen_random_uuid(),
  name       text not null,
  name_th    text,
  items      jsonb not null default '[]'::jsonb check (jsonb_typeof(items) = 'array'),
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

-- ---------- PM plans ----------
create table ops.pm_plans (
  id           uuid primary key default gen_random_uuid(),
  code         text not null unique,
  name         text not null,
  name_th      text,
  asset_id     uuid references ops.assets(id) on delete cascade,
  site_id      uuid references ops.sites(id) on delete cascade,
  checklist_id uuid references ops.checklists(id) on delete set null,
  every_n      integer not null default 1 check (every_n between 1 and 366),
  every_unit   text not null default 'month' check (every_unit in ('day', 'week', 'month', 'year')),
  next_due     date not null,
  lead_days    integer not null default 3 check (lead_days between 0 and 60),
  assignee_id  uuid references people.employees(id) on delete set null,
  priority     text not null default 'normal' check (priority in ('low', 'normal', 'high', 'urgent')),
  active       boolean not null default true,
  created_at   timestamptz not null default now(),
  check (asset_id is not null or site_id is not null)
);
create index on ops.pm_plans (next_due) where active;
create index on ops.pm_plans (asset_id);
create index on ops.pm_plans (site_id);
create index on ops.pm_plans (checklist_id);
create index on ops.pm_plans (assignee_id);

-- ---------- work orders ----------
create table ops.work_orders (
  id            uuid primary key,                        -- made on the phone for faults
  ref           text not null unique default 'WO-' || lpad(nextval('ops.wo_seq')::text, 6, '0'),
  kind          text not null check (kind in ('pm', 'corrective', 'inspection')),
  status        text not null default 'open'
                check (status in ('open', 'in_progress', 'on_hold', 'done', 'closed', 'cancelled')),
  priority      text not null default 'normal' check (priority in ('low', 'normal', 'high', 'urgent')),
  title         text not null,
  description   text,
  site_id       uuid references ops.sites(id) on delete set null,
  asset_id      uuid references ops.assets(id) on delete set null,
  plan_id       uuid references ops.pm_plans(id) on delete set null,
  checklist     jsonb not null default '[]'::jsonb,       -- copy of the items when the job was made
  due_on        date,
  assignee_id   uuid references people.employees(id) on delete set null,
  created_by    uuid references people.employees(id) on delete set null,
  created_at    timestamptz not null default now(),
  started_at    timestamptz,
  results       jsonb not null default '{}'::jsonb,
  findings      text,
  completed_at  timestamptz,
  completed_by  uuid references people.employees(id) on delete set null,
  verified_by   uuid references people.employees(id) on delete set null,
  verified_at   timestamptz,
  verify_note   text,
  updated_at    timestamptz not null default now()
);
create index on ops.work_orders (assignee_id, status);
create index on ops.work_orders (site_id, status);
create index on ops.work_orders (asset_id);
create index on ops.work_orders (plan_id);
create index on ops.work_orders (created_by);
create index on ops.work_orders (completed_by);
create index on ops.work_orders (verified_by);
create index on ops.work_orders (status, due_on) where status in ('open', 'in_progress', 'on_hold', 'done');
create unique index work_orders_one_open_per_plan on ops.work_orders (plan_id)
  where plan_id is not null and status in ('open', 'in_progress', 'on_hold');
create trigger touch before update on ops.work_orders for each row execute function app.touch();

-- ---------- daily log ----------
create table ops.log_entries (
  id          uuid primary key,                          -- made on the phone
  employee_id uuid not null references people.employees(id) on delete cascade,
  site_id     uuid references ops.sites(id) on delete set null,
  kind        text not null default 'note' check (kind in ('note', 'handover', 'patrol', 'reading')),
  body        text not null check (length(body) between 1 and 4000),
  readings    jsonb,
  device_time timestamptz not null,
  created_at  timestamptz not null default now()
);
create index on ops.log_entries (employee_id, device_time desc);
create index on ops.log_entries (site_id, device_time desc);

-- ---------- incidents ----------
create table ops.incidents (
  id               uuid primary key,                     -- made on the phone
  ref              text not null unique default 'INC-' || lpad(nextval('ops.inc_seq')::text, 6, '0'),
  reported_by      uuid not null references people.employees(id) on delete cascade,
  site_id          uuid references ops.sites(id) on delete set null,
  asset_id         uuid references ops.assets(id) on delete set null,
  occurred_at      timestamptz not null,
  category         text not null check (category in ('safety', 'security', 'equipment', 'environment', 'service', 'other')),
  severity         text not null check (severity in ('low', 'medium', 'high', 'critical')),
  title            text not null check (length(title) between 3 and 200),
  description      text,
  injuries         boolean not null default false,
  immediate_action text,
  status           text not null default 'reported' check (status in ('reported', 'acknowledged', 'closed')),
  acknowledged_by  uuid references people.employees(id) on delete set null,
  acknowledged_at  timestamptz,
  closed_by        uuid references people.employees(id) on delete set null,
  closed_at        timestamptz,
  close_note       text,
  created_at       timestamptz not null default now()
);
create index on ops.incidents (reported_by, occurred_at desc);
create index on ops.incidents (site_id, occurred_at desc);
create index on ops.incidents (asset_id);
create index on ops.incidents (acknowledged_by);
create index on ops.incidents (closed_by);
create index on ops.incidents (status) where status <> 'closed';

-- ---------- photos (files live in the private bucket field-photos) ----------
create table ops.photos (
  id          uuid primary key,                          -- made on the phone
  employee_id uuid not null references people.employees(id) on delete cascade,
  path        text not null unique,                      -- <employee id>/<photo id>.jpg
  entity      text not null check (entity in ('work_order', 'incident', 'log')),
  entity_id   uuid not null,
  taken_at    timestamptz,
  created_at  timestamptz not null default now()
);
create index on ops.photos (entity, entity_id);
create index on ops.photos (employee_id);

-- ---------- audit ----------
create trigger track after insert or update or delete on ops.assets      for each row execute function audit.track();
create trigger track after insert or update or delete on ops.checklists  for each row execute function audit.track();
create trigger track after insert or update or delete on ops.pm_plans    for each row execute function audit.track();
create trigger track after update or delete on ops.work_orders           for each row execute function audit.track();
create trigger track after update or delete on ops.incidents             for each row execute function audit.track();
create trigger track after delete on ops.photos                          for each row execute function audit.track();

-- ---------- events for eGRC ----------
create or replace function outbox.on_work_order() returns trigger
language plpgsql security definer set search_path = '' as $$
declare s ops.sites; a ops.assets;
begin
  if new.status = 'closed' and old.status is distinct from 'closed' then
    select * into s from ops.sites where id = new.site_id;
    select * into a from ops.assets where id = new.asset_id;
    insert into outbox.events (type, source, subject, data) values (
      'maintenance.work_order.closed', 'field',
      jsonb_build_object('work_order', new.ref, 'site', s.code, 'asset', a.code),
      jsonb_build_object('kind', new.kind, 'title', new.title, 'priority', new.priority, 'due_on', new.due_on,
        'completed_at', new.completed_at, 'verified_at', new.verified_at,
        'on_time', (new.due_on is null or new.completed_at::date <= new.due_on),
        'failed_items', (select count(*) from jsonb_array_elements(new.checklist) i
                          where i ->> 'kind' = 'check' and (new.results -> (i ->> 'key')) = 'false'::jsonb),
        'findings', left(new.findings, 500)));
  end if;
  return new;
end $$;
create trigger outbox after update on ops.work_orders for each row execute function outbox.on_work_order();

create or replace function outbox.on_incident() returns trigger
language plpgsql security definer set search_path = '' as $$
declare s ops.sites; a ops.assets; t text;
begin
  t := case when tg_op = 'INSERT' then 'operations.incident.reported'
            when new.status = 'closed' and old.status <> 'closed' then 'operations.incident.closed' end;
  if t is null then return new; end if;
  select * into s from ops.sites where id = new.site_id;
  select * into a from ops.assets where id = new.asset_id;
  insert into outbox.events (type, source, subject, data) values (t, 'field',
    jsonb_build_object('incident', new.ref, 'site', s.code, 'asset', a.code),
    jsonb_build_object('category', new.category, 'severity', new.severity, 'title', new.title,
      'occurred_at', new.occurred_at, 'injuries', new.injuries, 'status', new.status,
      'closed_at', new.closed_at));
  return new;
end $$;
create trigger outbox after insert or update on ops.incidents for each row execute function outbox.on_incident();

-- ---------- grants and row rules ----------
revoke all on ops.assets, ops.checklists, ops.pm_plans, ops.work_orders, ops.log_entries, ops.incidents, ops.photos
  from anon, authenticated;
grant select on ops.assets, ops.checklists, ops.pm_plans, ops.work_orders, ops.log_entries, ops.incidents, ops.photos
  to authenticated;
revoke usage, select on sequence ops.wo_seq, ops.inc_seq from anon, authenticated;

alter table ops.assets      enable row level security;
alter table ops.checklists  enable row level security;
alter table ops.pm_plans    enable row level security;
alter table ops.work_orders enable row level security;
alter table ops.log_entries enable row level security;
alter table ops.incidents   enable row level security;
alter table ops.photos      enable row level security;

create policy read_assets on ops.assets for select to authenticated using ((select app.me()) is not null);
create policy read_checklists on ops.checklists for select to authenticated using ((select app.me()) is not null);
create policy read_plans on ops.pm_plans for select to authenticated using ((select app.me()) is not null);

create or replace function app.can_see_work(w ops.work_orders) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_admin() or w.assignee_id = app.me() or w.created_by = app.me()
      or app.on_site(w.site_id)
      or (w.assignee_id is not null and app.manages(w.assignee_id));
$$;
create policy read_work on ops.work_orders for select to authenticated using (app.can_see_work(work_orders));

create policy read_log on ops.log_entries for select to authenticated using (
  employee_id = (select app.me()) or (select app.is_admin())
  or app.manages(employee_id) or app.on_site(site_id));

create or replace function app.can_see_incident(i ops.incidents) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_admin() or i.reported_by = app.me() or app.manages(i.reported_by)
      or (app.field_role() = 'supervisor' and app.on_site(i.site_id));
$$;
create policy read_incidents on ops.incidents for select to authenticated using (app.can_see_incident(incidents));

create or replace function app.can_see_entity(p_entity text, p_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select case p_entity
    when 'work_order' then exists (select 1 from ops.work_orders w where w.id = p_id and app.can_see_work(w))
    when 'incident'   then exists (select 1 from ops.incidents i where i.id = p_id and app.can_see_incident(i))
    when 'log'        then exists (select 1 from ops.log_entries l where l.id = p_id and (
                            l.employee_id = app.me() or app.is_admin() or app.manages(l.employee_id) or app.on_site(l.site_id)))
    else false end;
$$;
create policy read_photos on ops.photos for select to authenticated using (
  employee_id = (select app.me()) or app.can_see_entity(entity, entity_id));

-- ---------- views ----------
create view public.assets with (security_invoker = on) as
  select a.id, a.code, a.name, a.name_th, a.category, a.site_id, s.name as site_name, a.location, a.make, a.model,
         a.serial_no, a.installed_on, a.criticality, a.status, a.notes, a.updated_at
  from ops.assets a left join ops.sites s on s.id = a.site_id;
create view public.checklists with (security_invoker = on) as
  select id, name, name_th, items, active from ops.checklists;
create view public.pm_plans with (security_invoker = on) as
  select p.id, p.code, p.name, p.name_th, p.asset_id, a.code as asset_code, a.name as asset_name,
         coalesce(p.site_id, a.site_id) as site_id, s.name as site_name, p.checklist_id, c.name as checklist_name,
         p.every_n, p.every_unit, p.next_due, p.lead_days, p.assignee_id, e.full_name as assignee_name,
         p.priority, p.active
  from ops.pm_plans p left join ops.assets a on a.id = p.asset_id
  left join ops.sites s on s.id = coalesce(p.site_id, a.site_id)
  left join ops.checklists c on c.id = p.checklist_id
  left join people.employees e on e.id = p.assignee_id;
create view public.work_orders with (security_invoker = on) as
  select w.id, w.ref, w.kind, w.status, w.priority, w.title, w.description, w.site_id, s.name as site_name,
         w.asset_id, a.code as asset_code, a.name as asset_name, w.plan_id, w.checklist, w.due_on,
         w.assignee_id, ae.full_name as assignee_name, w.created_by, ce.full_name as created_by_name, w.created_at,
         w.started_at, w.results, w.findings, w.completed_at, w.completed_by, w.verified_by, w.verified_at,
         w.verify_note, w.updated_at
  from ops.work_orders w left join ops.sites s on s.id = w.site_id left join ops.assets a on a.id = w.asset_id
  left join people.employees ae on ae.id = w.assignee_id left join people.employees ce on ce.id = w.created_by;
create view public.log_entries with (security_invoker = on) as
  select l.id, l.employee_id, e.full_name as employee_name, l.site_id, s.name as site_name, l.kind, l.body,
         l.readings, l.device_time, l.created_at
  from ops.log_entries l join people.employees e on e.id = l.employee_id left join ops.sites s on s.id = l.site_id;
create view public.incidents with (security_invoker = on) as
  select i.id, i.ref, i.reported_by, e.full_name as reported_by_name, i.site_id, s.name as site_name,
         i.asset_id, a.code as asset_code, i.occurred_at, i.category, i.severity, i.title, i.description,
         i.injuries, i.immediate_action, i.status, i.acknowledged_at, i.closed_at, i.close_note, i.created_at
  from ops.incidents i join people.employees e on e.id = i.reported_by
  left join ops.sites s on s.id = i.site_id left join ops.assets a on a.id = i.asset_id;
create view public.photos with (security_invoker = on) as
  select id, employee_id, path, entity, entity_id, taken_at, created_at from ops.photos;

revoke all on public.assets, public.checklists, public.pm_plans, public.work_orders, public.log_entries,
              public.incidents, public.photos from anon;
grant select on public.assets, public.checklists, public.pm_plans, public.work_orders, public.log_entries,
                public.incidents, public.photos to authenticated;

-- ---------- PM scheduling ----------
create or replace function app.next_date(d date, n integer, u text) returns date
language sql immutable set search_path = '' as $$
  select (d + case u when 'day' then make_interval(days => n) when 'week' then make_interval(weeks => n)
                     when 'month' then make_interval(months => n) else make_interval(years => n) end)::date;
$$;

-- Makes the work orders that are due within each plan's lead time.
-- Runs every morning; admins can also run it from the admin page.
create or replace function ops.generate_pm(p_today date default (now() at time zone 'Asia/Bangkok')::date)
returns integer language plpgsql security definer set search_path = '' as $$
declare p ops.pm_plans; a ops.assets; c ops.checklists; made integer := 0;
begin
  for p in select * from ops.pm_plans where active and next_due - lead_days <= p_today for update skip locked loop
    if not exists (select 1 from ops.work_orders w where w.plan_id = p.id and w.status in ('open', 'in_progress', 'on_hold')) then
      a := null; c := null;
      select * into a from ops.assets where id = p.asset_id;
      if a.id is null or a.status <> 'retired' then
        select * into c from ops.checklists where id = p.checklist_id;
        insert into ops.work_orders (id, kind, priority, title, site_id, asset_id, plan_id, checklist, due_on, assignee_id)
        values (gen_random_uuid(), 'pm', p.priority, p.name || coalesce(' · ' || a.code, ''),
                coalesce(p.site_id, a.site_id), p.asset_id, p.id, coalesce(c.items, '[]'::jsonb), p.next_due, p.assignee_id);
        made := made + 1;
      end if;
      update ops.pm_plans set next_due = app.next_date(next_due, every_n, every_unit) where id = p.id;
    end if;
  end loop;
  return made;
end $$;
revoke execute on function ops.generate_pm(date) from public, anon, authenticated;

select cron.schedule('generate-pm-work-orders', '0 23 * * *', $$select ops.generate_pm()$$);  -- 06:00 Bangkok

-- ---------- field functions ----------

-- Report a fault: makes a corrective work order. Safe to send again.
create or replace function public.report_fault(
  p_id uuid, p_title text, p_description text default null, p_site uuid default null, p_asset uuid default null,
  p_priority text default 'normal')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_field(); w ops.work_orders; a ops.assets;
begin
  select * into w from ops.work_orders where id = p_id;
  if found then
    if w.created_by <> me then raise exception 'This entry belongs to someone else.' using errcode = '42501'; end if;
    return to_jsonb(w);
  end if;
  if length(trim(coalesce(p_title, ''))) < 3 then raise exception 'Say in a few words what is wrong.'; end if;
  if p_priority not in ('low', 'normal', 'high', 'urgent') then raise exception 'Unknown priority.'; end if;
  if p_asset is not null then
    select * into a from ops.assets where id = p_asset;
    if not found then raise exception 'Unknown asset.'; end if;
  end if;
  insert into ops.work_orders (id, kind, priority, title, description, site_id, asset_id, created_by)
  values (p_id, 'corrective', p_priority, left(trim(p_title), 200), left(p_description, 4000),
          coalesce(p_site, a.site_id), p_asset, me)
  returning * into w;
  return to_jsonb(w);
end $$;

-- Start a job. Takes it if nobody is assigned and you work at that site.
create or replace function public.start_work(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_field(); w ops.work_orders;
begin
  select * into w from ops.work_orders where id = p_id for update;
  if not found or not app.can_see_work(w) then raise exception 'Job not found.'; end if;
  if w.status not in ('open', 'on_hold', 'in_progress') then raise exception 'This job is %.', w.status; end if;
  if w.assignee_id is not null and w.assignee_id <> me then raise exception 'This job is assigned to someone else.' using errcode = '42501'; end if;
  update ops.work_orders set assignee_id = me, status = 'in_progress', started_at = coalesce(started_at, now())
   where id = p_id returning * into w;
  return to_jsonb(w);
end $$;

-- Save checklist answers and findings. p_status: in_progress, on_hold or done.
create or replace function public.save_work(p_id uuid, p_results jsonb, p_findings text, p_status text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_field(); w ops.work_orders; i jsonb; v jsonb; missing text[] := '{}';
begin
  select * into w from ops.work_orders where id = p_id for update;
  if not found then raise exception 'Job not found.'; end if;
  if w.assignee_id is distinct from me then raise exception 'Only the person doing this job can update it.' using errcode = '42501'; end if;
  if w.status in ('closed', 'cancelled') then raise exception 'This job is already %.', w.status; end if;
  if w.status = 'done' and p_status = 'done' then return to_jsonb(w); end if;   -- sent twice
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

-- Supervisor or admin assigns a job.
create or replace function public.assign_work(p_id uuid, p_employee uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_field(); w ops.work_orders;
begin
  if not app.is_field_lead() then raise exception 'Only a supervisor or admin can assign jobs.' using errcode = '42501'; end if;
  select * into w from ops.work_orders where id = p_id for update;
  if not found or not app.can_see_work(w) then raise exception 'Job not found.'; end if;
  if w.status not in ('open', 'on_hold', 'in_progress') then raise exception 'This job is %.', w.status; end if;
  if p_employee is not null and not exists (
       select 1 from people.employees e join people.access x on x.employee_id = e.id and x.platform = 'field'
        where e.id = p_employee and e.status = 'active') then
    raise exception 'That person has no field app access.';
  end if;
  update ops.work_orders set assignee_id = p_employee,
         status = case when p_employee is null then 'open' else status end
   where id = p_id returning * into w;
  return to_jsonb(w);
end $$;

-- Supervisor or admin checks a finished job (MFA). Not ok sends it back.
create or replace function public.verify_work(p_id uuid, p_ok boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_field(); w ops.work_orders;
begin
  perform app.need_mfa();
  select * into w from ops.work_orders where id = p_id for update;
  if not found then raise exception 'Job not found.'; end if;
  if w.status <> 'done' then raise exception 'Only finished jobs can be checked.'; end if;
  if w.completed_by = me then raise exception 'You cannot check your own job.' using errcode = '42501'; end if;
  if not (app.is_admin() or app.manages(w.completed_by) or (app.field_role() = 'supervisor' and app.on_site(w.site_id))) then
    raise exception 'Only their supervisor or an admin can check this.' using errcode = '42501';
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

-- Daily log entry. Safe to send again.
create or replace function public.add_log(
  p_id uuid, p_body text, p_kind text default 'note', p_site uuid default null,
  p_readings jsonb default null, p_device_time timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_field(); l ops.log_entries;
begin
  select * into l from ops.log_entries where id = p_id;
  if found then
    if l.employee_id <> me then raise exception 'This entry belongs to someone else.' using errcode = '42501'; end if;
    return to_jsonb(l);
  end if;
  if p_device_time > now() + interval '10 minutes' then raise exception 'The phone clock is ahead of the server. Check the phone time.'; end if;
  if p_device_time < now() - interval '14 days' then raise exception 'This entry is more than 14 days old.'; end if;
  insert into ops.log_entries (id, employee_id, site_id, kind, body, readings, device_time)
  values (p_id, me, p_site, coalesce(p_kind, 'note'), left(trim(p_body), 4000), p_readings, p_device_time)
  returning * into l;
  return to_jsonb(l);
end $$;

-- Report an incident. Safe to send again.
create or replace function public.report_incident(
  p_id uuid, p_title text, p_category text, p_severity text, p_occurred_at timestamptz,
  p_description text default null, p_site uuid default null, p_asset uuid default null,
  p_injuries boolean default false, p_immediate_action text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_field(); i ops.incidents; a ops.assets;
begin
  select * into i from ops.incidents where id = p_id;
  if found then
    if i.reported_by <> me then raise exception 'This entry belongs to someone else.' using errcode = '42501'; end if;
    return to_jsonb(i);
  end if;
  if p_occurred_at > now() + interval '10 minutes' then raise exception 'The time is in the future. Check the phone time.'; end if;
  if p_asset is not null then select * into a from ops.assets where id = p_asset; end if;
  insert into ops.incidents (id, reported_by, site_id, asset_id, occurred_at, category, severity, title, description,
                             injuries, immediate_action)
  values (p_id, me, coalesce(p_site, a.site_id), p_asset, p_occurred_at, p_category, p_severity, left(trim(p_title), 200),
          left(p_description, 4000), coalesce(p_injuries, false), left(p_immediate_action, 2000))
  returning * into i;
  return to_jsonb(i);
end $$;

create or replace function public.ack_incident(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_field(); i ops.incidents;
begin
  select * into i from ops.incidents where id = p_id for update;
  if not found or not app.can_see_incident(i) or i.reported_by = me then raise exception 'You cannot acknowledge this incident.' using errcode = '42501'; end if;
  if not app.is_field_lead() and not app.manages(i.reported_by) then raise exception 'Only a supervisor or admin can do this.' using errcode = '42501'; end if;
  if i.status <> 'reported' then return to_jsonb(i); end if;
  update ops.incidents set status = 'acknowledged', acknowledged_by = me, acknowledged_at = now()
   where id = p_id returning * into i;
  return to_jsonb(i);
end $$;

create or replace function public.close_incident(p_id uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_field(); i ops.incidents;
begin
  perform app.need_mfa();
  select * into i from ops.incidents where id = p_id for update;
  if not found or not app.can_see_incident(i) or i.reported_by = me then raise exception 'You cannot close this incident.' using errcode = '42501'; end if;
  if not app.is_field_lead() and not app.manages(i.reported_by) then raise exception 'Only a supervisor or admin can do this.' using errcode = '42501'; end if;
  if nullif(trim(p_note), '') is null then raise exception 'Say how it was resolved.'; end if;
  if i.status = 'closed' then raise exception 'This incident is already closed.'; end if;
  update ops.incidents set status = 'closed', closed_by = me, closed_at = now(), close_note = left(p_note, 2000),
         acknowledged_by = coalesce(acknowledged_by, me), acknowledged_at = coalesce(acknowledged_at, now())
   where id = p_id returning * into i;
  return to_jsonb(i);
end $$;

-- Record a photo after the file is uploaded to field-photos/<employee id>/<photo id>.jpg
create or replace function public.add_photo(p_id uuid, p_entity text, p_entity_id uuid, p_taken_at timestamptz default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_field(); ph ops.photos; v_path text := me::text || '/' || p_id::text || '.jpg';
begin
  select * into ph from ops.photos where id = p_id;
  if found then return to_jsonb(ph); end if;
  if not app.can_see_entity(p_entity, p_entity_id) then raise exception 'Record not found.'; end if;
  if (select count(*) from ops.photos where entity = p_entity and entity_id = p_entity_id) >= 10 then
    raise exception 'A record can have at most 10 photos.';
  end if;
  if not exists (select 1 from storage.objects o where o.bucket_id = 'field-photos' and o.name = v_path) then
    raise exception 'The photo has not finished uploading.';
  end if;
  insert into ops.photos (id, employee_id, path, entity, entity_id, taken_at)
  values (p_id, me, v_path, p_entity, p_entity_id, p_taken_at) returning * into ph;
  return to_jsonb(ph);
end $$;

-- ---------- admin functions ----------
create or replace function public.admin_save_asset(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r ops.assets;
begin
  perform app.need_admin();
  insert into ops.assets (id, code, name, name_th, category, site_id, location, make, model, serial_no, installed_on,
                          criticality, status, notes)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), upper(trim(p->>'code')), trim(p->>'name'),
          nullif(p->>'name_th', ''), coalesce(nullif(p->>'category', ''), 'General'), nullif(p->>'site_id', '')::uuid,
          nullif(p->>'location', ''), nullif(p->>'make', ''), nullif(p->>'model', ''), nullif(p->>'serial_no', ''),
          nullif(p->>'installed_on', '')::date, coalesce(nullif(p->>'criticality', ''), 'medium'),
          coalesce(nullif(p->>'status', ''), 'active'), nullif(p->>'notes', ''))
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th,
    category = excluded.category, site_id = excluded.site_id, location = excluded.location, make = excluded.make,
    model = excluded.model, serial_no = excluded.serial_no, installed_on = excluded.installed_on,
    criticality = excluded.criticality, status = excluded.status, notes = excluded.notes
  returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.admin_save_checklist(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r ops.checklists; it jsonb; keys text[] := '{}';
begin
  perform app.need_admin();
  if jsonb_typeof(p->'items') <> 'array' then raise exception 'Checklist items must be a list.'; end if;
  for it in select * from jsonb_array_elements(p->'items') loop
    if coalesce(it->>'key', '') = '' or coalesce(it->>'label', '') = '' then raise exception 'Every item needs a label.'; end if;
    if coalesce(it->>'kind', '') not in ('check', 'number', 'text', 'choice') then raise exception 'Unknown item type: %', it->>'kind'; end if;
    if (it->>'key') = any(keys) then raise exception 'Two items share the key %.', it->>'key'; end if;
    keys := keys || (it->>'key');
  end loop;
  insert into ops.checklists (id, name, name_th, items, active)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), trim(p->>'name'), nullif(p->>'name_th', ''),
          p->'items', coalesce((p->>'active')::boolean, true))
  on conflict (id) do update set name = excluded.name, name_th = excluded.name_th, items = excluded.items, active = excluded.active
  returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.admin_save_plan(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r ops.pm_plans;
begin
  perform app.need_admin();
  insert into ops.pm_plans (id, code, name, name_th, asset_id, site_id, checklist_id, every_n, every_unit, next_due,
                            lead_days, assignee_id, priority, active)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), upper(trim(p->>'code')), trim(p->>'name'),
          nullif(p->>'name_th', ''), nullif(p->>'asset_id', '')::uuid, nullif(p->>'site_id', '')::uuid,
          nullif(p->>'checklist_id', '')::uuid, coalesce(nullif(p->>'every_n', '')::integer, 1),
          coalesce(nullif(p->>'every_unit', ''), 'month'), (p->>'next_due')::date,
          coalesce(nullif(p->>'lead_days', '')::integer, 3), nullif(p->>'assignee_id', '')::uuid,
          coalesce(nullif(p->>'priority', ''), 'normal'), coalesce((p->>'active')::boolean, true))
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th,
    asset_id = excluded.asset_id, site_id = excluded.site_id, checklist_id = excluded.checklist_id,
    every_n = excluded.every_n, every_unit = excluded.every_unit, next_due = excluded.next_due,
    lead_days = excluded.lead_days, assignee_id = excluded.assignee_id, priority = excluded.priority, active = excluded.active
  returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.admin_run_pm() returns integer
language plpgsql security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return ops.generate_pm();
end $$;

-- Admin makes an inspection or other job by hand.
create or replace function public.admin_new_work(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); w ops.work_orders; c ops.checklists;
begin
  select * into c from ops.checklists where id = nullif(p->>'checklist_id', '')::uuid;
  if length(trim(coalesce(p->>'title', ''))) < 3 then raise exception 'Give the job a title.'; end if;
  insert into ops.work_orders (id, kind, priority, title, description, site_id, asset_id, checklist, due_on, assignee_id, created_by)
  values (gen_random_uuid(), coalesce(nullif(p->>'kind', ''), 'inspection'), coalesce(nullif(p->>'priority', ''), 'normal'),
          trim(p->>'title'), nullif(p->>'description', ''), nullif(p->>'site_id', '')::uuid, nullif(p->>'asset_id', '')::uuid,
          coalesce(c.items, '[]'::jsonb), nullif(p->>'due_on', '')::date, nullif(p->>'assignee_id', '')::uuid, me)
  returning * into w;
  return to_jsonb(w);
end $$;

create or replace function public.admin_cancel_work(p_id uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare w ops.work_orders;
begin
  perform app.need_admin();
  if nullif(trim(p_reason), '') is null then raise exception 'Give a reason.'; end if;
  update ops.work_orders set status = 'cancelled', verify_note = left(p_reason, 500)
   where id = p_id and status not in ('closed', 'cancelled') returning * into w;
  if not found then raise exception 'Only open jobs can be cancelled.'; end if;
  return to_jsonb(w);
end $$;

-- ---------- function access ----------
revoke execute on function app.field_role(), app.is_field_lead(), app.on_site(uuid), app.need_field(),
  app.can_see_work(ops.work_orders), app.can_see_incident(ops.incidents), app.can_see_entity(text, uuid),
  app.next_date(date, integer, text) from public, anon;
grant execute on function app.field_role(), app.is_field_lead(), app.on_site(uuid),
  app.can_see_work(ops.work_orders), app.can_see_incident(ops.incidents), app.can_see_entity(text, uuid) to authenticated;
revoke execute on function outbox.on_work_order(), outbox.on_incident() from public, anon, authenticated;

revoke execute on function public.report_fault(uuid, text, text, uuid, uuid, text), public.start_work(uuid),
  public.save_work(uuid, jsonb, text, text), public.assign_work(uuid, uuid), public.verify_work(uuid, boolean, text),
  public.add_log(uuid, text, text, uuid, jsonb, timestamptz),
  public.report_incident(uuid, text, text, text, timestamptz, text, uuid, uuid, boolean, text),
  public.ack_incident(uuid), public.close_incident(uuid, text), public.add_photo(uuid, text, uuid, timestamptz),
  public.admin_save_asset(jsonb), public.admin_save_checklist(jsonb), public.admin_save_plan(jsonb),
  public.admin_run_pm(), public.admin_new_work(jsonb), public.admin_cancel_work(uuid, text) from public, anon;
grant execute on function public.report_fault(uuid, text, text, uuid, uuid, text), public.start_work(uuid),
  public.save_work(uuid, jsonb, text, text), public.assign_work(uuid, uuid), public.verify_work(uuid, boolean, text),
  public.add_log(uuid, text, text, uuid, jsonb, timestamptz),
  public.report_incident(uuid, text, text, text, timestamptz, text, uuid, uuid, boolean, text),
  public.ack_incident(uuid), public.close_incident(uuid, text), public.add_photo(uuid, text, uuid, timestamptz),
  public.admin_save_asset(jsonb), public.admin_save_checklist(jsonb), public.admin_save_plan(jsonb),
  public.admin_run_pm(), public.admin_new_work(jsonb), public.admin_cancel_work(uuid, text) to authenticated;

-- ---------- photo storage: private bucket, 2 MB JPEG files ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('field-photos', 'field-photos', false, 2097152, array['image/jpeg'])
on conflict (id) do nothing;

-- upload only into your own folder
create policy field_photos_upload on storage.objects for insert to authenticated with check (
  bucket_id = 'field-photos'
  and (storage.foldername(name))[1] = (select app.me())::text
  and (select app.has_access('field') or app.is_admin()));

-- read your own files, and files attached to records you can see
create policy field_photos_read on storage.objects for select to authenticated using (
  bucket_id = 'field-photos' and (
    (storage.foldername(name))[1] = (select app.me())::text
    or exists (select 1 from ops.photos ph where ph.path = objects.name and app.can_see_entity(ph.entity, ph.entity_id))));
