-- More events for eGRC (phase 2 leftovers):
--  * maintenance.site_status: per site, open jobs past their due date and
--    checklist items marked Not OK in jobs closed in the last 30 days. Sent for
--    one site when a job there changes, and for every site each morning.
--  * people.employee.joined / people.employee.left: when someone is added in
--    Admin, or marked as left.
create or replace function outbox.site_status(p_site uuid default null) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'site_egrc_id', s.egrc_id, 'site', s.code,
      'overdue', (select count(*) from ops.work_orders w where w.site_id = s.id and w.status in ('open', 'in_progress', 'on_hold')
                    and w.due_on < (now() at time zone 'Asia/Bangkok')::date),
      'failed_30d', (select coalesce(sum((select count(*) from jsonb_array_elements(w.checklist) i
                        where i ->> 'kind' = 'check' and (w.results -> (i ->> 'key')) = 'false'::jsonb)), 0)
                     from ops.work_orders w where w.site_id = s.id and w.status = 'closed' and w.verified_at > now() - interval '30 days'))), '[]'::jsonb)
  from ops.sites s where p_site is null or s.id = p_site;
$$;

create or replace function outbox.push_site_status(p_site uuid default null) returns void
language plpgsql security definer set search_path = '' as $$
declare st jsonb := outbox.site_status(p_site);
begin
  if jsonb_array_length(st) = 0 then return; end if;
  insert into outbox.events (type, source, subject, data)
  values ('maintenance.site_status', 'field', jsonb_build_object('scope', case when p_site is null then 'all' else 'site' end),
          jsonb_build_object('computed_at', app.iso(clock_timestamp()), 'sites', st));
end $$;

create or replace function outbox.on_work_order_status() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.site_id is not null and (tg_op = 'INSERT' or new.status is distinct from old.status or new.due_on is distinct from old.due_on) then
    perform outbox.push_site_status(new.site_id);
  end if;
  if tg_op = 'UPDATE' and old.site_id is distinct from new.site_id and old.site_id is not null then
    perform outbox.push_site_status(old.site_id);
  end if;
  return null;
end $$;
create trigger site_status after insert or update on ops.work_orders for each row execute function outbox.on_work_order_status();

select cron.schedule('site-maintenance-status', '15 23 * * *', $$select outbox.push_site_status(null)$$);  -- 06:15 Bangkok, after PM jobs are made

create or replace function outbox.on_employee() returns trigger
language plpgsql security definer set search_path = '' as $$
declare u people.units; t text;
begin
  t := case when tg_op = 'INSERT' and new.status <> 'left' then 'people.employee.joined'
            when tg_op = 'UPDATE' and new.status = 'left' and old.status <> 'left' then 'people.employee.left' end;
  if t is null then return null; end if;
  select * into u from people.units where id = new.unit_id;
  insert into outbox.events (type, source, subject, data) values (t, 'portal',
    jsonb_build_object('employee_id', new.id, 'email', new.email),
    jsonb_build_object('full_name', new.full_name, 'employee_no', new.employee_no, 'position', new.position,
      'unit', u.name, 'joined_on', new.joined_on, 'left_on', coalesce(new.left_on, (now() at time zone 'Asia/Bangkok')::date)));
  return null;
end $$;
create trigger to_egrc after insert or update on people.employees for each row execute function outbox.on_employee();

revoke execute on function outbox.site_status(uuid), outbox.push_site_status(uuid), outbox.on_work_order_status(),
  outbox.on_employee() from public, anon, authenticated;
