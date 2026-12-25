-- A maintenance plan that is already due (inside its lead days) gets its job at once when saved,
-- instead of waiting for the nightly run at 06:00 Bangkok time.
drop function if exists ops.generate_pm(date);
create function ops.generate_pm(p_today date default (now() at time zone 'Asia/Bangkok')::date, p_plan uuid default null)
returns integer language plpgsql security definer set search_path = '' as $$
declare p ops.pm_plans; a ops.assets; c ops.checklists; made integer := 0;
begin
  for p in select * from ops.pm_plans where active and next_due - lead_days <= p_today and (p_plan is null or id = p_plan)
           for update skip locked loop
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
revoke execute on function ops.generate_pm(date, uuid) from public, anon, authenticated;

create or replace function public.admin_save_plan(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r ops.pm_plans; made integer;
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
  made := ops.generate_pm(p_plan => r.id);
  select * into r from ops.pm_plans where id = r.id;
  return to_jsonb(r) || jsonb_build_object('jobs_made', made);
end $$;
