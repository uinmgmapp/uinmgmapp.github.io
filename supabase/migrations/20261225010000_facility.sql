-- Facility Management platform, part 1: equipment and maintenance (user, Dec 25 08:15 Bangkok "ok").
-- GA works here with access 'facility' (or admin). Maintenance plans, checklists and jobs move here from Admin:
-- the same tables and functions, now open to Facility as well as admins. Building equipment stays in the Assets
-- platform's "Building and facility assets" group (GA); Facility sees it all. The field app keeps doing the jobs.

create or replace function app.is_fac() returns boolean
language sql stable security definer set search_path = '' as $$ select app.is_admin() or app.has_access('facility'); $$;

create or replace function app.need_fac() returns uuid
language plpgsql stable security definer set search_path = '' as $$
begin
  perform app.need_mfa();
  if not app.is_fac() then raise exception 'Only the Facility team or an admin can do this.' using errcode = '42501'; end if;
  return app.me();
end $$;

-- Facility sees every job, and the building and facility assets
create or replace function app.can_see_work(w ops.work_orders) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_fac() or w.assignee_id = app.me() or w.created_by = app.me()
      or app.on_site(w.site_id)
      or (w.assignee_id is not null and app.manages(w.assignee_id));
$$;

create or replace function app.fac_group(p_group uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_fac() and exists (select 1 from ops.asset_groups g where g.id = p_group and g.code = 'GA');
$$;
drop policy if exists read_assets on ops.assets;
create policy read_assets on ops.assets for select to authenticated using (
  app.in_group(group_id) or assigned_to = (select app.me()) or app.fac_group(group_id)
  or exists (select 1 from ops.work_orders w where w.asset_id = assets.id));

-- the maintenance functions Admin had, now for Facility too
create or replace function public.admin_save_plan(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r ops.pm_plans;
begin
  perform app.need_fac();
  if coalesce(trim(p->>'code'), '') = '' or coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the plan a code and a name.'; end if;
  if nullif(p->>'asset_id', '') is null and nullif(p->>'site_id', '') is null then raise exception 'Choose the equipment or the site.'; end if;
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

create or replace function public.admin_save_checklist(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r ops.checklists; it jsonb; keys text[] := '{}';
begin
  perform app.need_fac();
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

create or replace function public.admin_run_pm() returns integer
language plpgsql security definer set search_path = '' as $$
begin
  perform app.need_fac();
  return ops.generate_pm();
end $$;

create or replace function public.admin_new_work(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); w ops.work_orders; c ops.checklists;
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
  perform app.need_fac();
  if nullif(trim(p_reason), '') is null then raise exception 'Give a reason.'; end if;
  update ops.work_orders set status = 'cancelled', verify_note = left(p_reason, 500)
   where id = p_id and status not in ('closed', 'cancelled') returning * into w;
  if not found then raise exception 'Only open jobs can be cancelled.'; end if;
  return to_jsonb(w);
end $$;

-- Facility assigns a job to someone with the field app
create or replace function public.fac_assign_work(p_id uuid, p_employee uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare w ops.work_orders;
begin
  perform app.need_fac();
  select * into w from ops.work_orders where id = p_id for update;
  if not found then raise exception 'Job not found.'; end if;
  if w.status not in ('open', 'on_hold', 'in_progress') then raise exception 'This job is %.', w.status; end if;
  if p_employee is not null and not exists (
       select 1 from people.employees e join people.access x on x.employee_id = e.id and x.platform = 'field'
        where e.id = p_employee and e.status = 'active') then
    raise exception 'That person has no field app access.';
  end if;
  update ops.work_orders set assignee_id = p_employee, status = case when p_employee is null then 'open' else status end
   where id = p_id returning * into w;
  return to_jsonb(w);
end $$;

-- Facility checks a finished job: closes it, or sends it back with what to redo. Never one's own.
create or replace function public.fac_verify_work(p_id uuid, p_ok boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); w ops.work_orders;
begin
  select * into w from ops.work_orders where id = p_id for update;
  if not found then raise exception 'Job not found.'; end if;
  if w.status <> 'done' then raise exception 'Only finished jobs can be checked.'; end if;
  if w.completed_by = me then raise exception 'You cannot check your own job.' using errcode = '42501'; end if;
  if not p_ok and nullif(trim(p_note), '') is null then raise exception 'Say what needs redoing.'; end if;
  update ops.work_orders set
    status = case when p_ok then 'closed' else 'in_progress' end,
    verified_by = case when p_ok then me end, verified_at = case when p_ok then now() end,
    verify_note = left(p_note, 500)
   where id = p_id returning * into w;
  return to_jsonb(w);
end $$;

-- One line per site: equipment, open and overdue jobs, the next maintenance due and the last one done
create or replace function public.fac_sites() returns table (id uuid, code text, name text, name_th text, site_type text, status text,
  equipment int, open_jobs int, overdue int, to_check int, next_due date, last_done timestamptz, plans int)
language sql stable security definer set search_path = '' as $$
  select s.id, s.code, s.name, s.name_th, s.site_type, s.status,
    (select count(*) from ops.assets a join ops.asset_groups g on g.id = a.group_id where g.code = 'GA' and a.site_id = s.id and a.status <> 'retired')::int,
    (select count(*) from ops.work_orders w where w.site_id = s.id and w.status in ('open', 'in_progress', 'on_hold'))::int,
    (select count(*) from ops.work_orders w where w.site_id = s.id and w.status in ('open', 'in_progress', 'on_hold')
       and w.due_on < (now() at time zone 'Asia/Bangkok')::date)::int,
    (select count(*) from ops.work_orders w where w.site_id = s.id and w.status = 'done')::int,
    (select min(p.next_due) from ops.pm_plans p left join ops.assets a on a.id = p.asset_id
      where p.active and coalesce(p.site_id, a.site_id) = s.id),
    (select max(coalesce(w.verified_at, w.completed_at)) from ops.work_orders w where w.site_id = s.id and w.status = 'closed'),
    (select count(*) from ops.pm_plans p left join ops.assets a on a.id = p.asset_id where p.active and coalesce(p.site_id, a.site_id) = s.id)::int
  from ops.sites s
  where app.is_fac() and s.active
  order by s.code;
$$;

-- people who can be given jobs
create or replace function public.fac_people() returns table (id uuid, full_name text, field_role text)
language sql stable security definer set search_path = '' as $$
  select e.id, e.full_name, x.role from people.employees e join people.access x on x.employee_id = e.id and x.platform = 'field'
  where e.status = 'active' and app.is_fac() order by e.full_name;
$$;

revoke execute on function app.is_fac(), app.need_fac(), app.fac_group(uuid) from public, anon;
grant execute on function app.is_fac(), app.need_fac(), app.fac_group(uuid) to authenticated;
revoke execute on function public.fac_assign_work(uuid, uuid), public.fac_verify_work(uuid, boolean, text), public.fac_sites(), public.fac_people() from public, anon;
grant execute on function public.fac_assign_work(uuid, uuid), public.fac_verify_work(uuid, boolean, text), public.fac_sites(), public.fac_people() to authenticated;

-- 'facility' is a platform people can be given access to
alter table people.access drop constraint access_platform_check;
alter table people.access add constraint access_platform_check check (platform = any (array['portal', 'field', 'assets', 'it', 'procurement', 'bizdev', 'admin', 'hr', 'employee', 'facility']));

-- Facility also sees the GA group itself (the assets view joins it)
drop policy if exists read_groups on ops.asset_groups;
create policy read_groups on ops.asset_groups for select to authenticated using (
  app.in_group(id) or app.fac_group(id)
  or exists (select 1 from ops.assets a where a.group_id = asset_groups.id and a.assigned_to = (select app.me())));
