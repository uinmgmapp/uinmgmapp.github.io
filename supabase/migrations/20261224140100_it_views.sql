-- The access views showed nothing to people outside the APP asset group (or to system owners for people
-- they can't otherwise see), because joining ops.assets and people.employees applies their row rules.
-- Names come from lookups that return only those fields; the row rules on the access tables still decide who sees what.
create or replace function app.system_label(p_system uuid, out code text, out name text, out owner_id uuid)
language sql stable security definer set search_path = '' as $$ select a.code, a.name, a.responsible_id from ops.assets a where a.id = p_system; $$;
create or replace function app.emp_brief(p_emp uuid, out full_name text, out supervisor_id uuid, out status text)
language sql stable security definer set search_path = '' as $$ select e.full_name, e.supervisor_id, e.status from people.employees e where e.id = p_emp; $$;
revoke execute on function app.system_label(uuid), app.emp_brief(uuid) from public, anon;
grant execute on function app.system_label(uuid), app.emp_brief(uuid) to authenticated;

drop view public.access_requests;
drop view public.system_access;
create view public.access_requests with (security_invoker = on) as
  select r.id, r.ref, r.kind, r.system_id, (app.system_label(r.system_id)).code as system_code, (app.system_label(r.system_id)).name as system_name,
         r.for_id, (app.emp_brief(r.for_id)).full_name as for_name,
         r.requested_by, app.person_name(r.requested_by) as requested_by_name, r.level, r.reason, r.needed_by, r.status,
         r.supervisor_by, app.person_name(r.supervisor_by) as supervisor_name, r.supervisor_at,
         r.owner_by, app.person_name(r.owner_by) as owner_name, r.owner_at,
         r.done_by, app.person_name(r.done_by) as done_by_name, r.done_at, r.note, r.created_at,
         (app.emp_brief(r.for_id)).supervisor_id as for_supervisor_id, (app.system_label(r.system_id)).owner_id as system_owner_id
  from ops.access_requests r;
create view public.system_access with (security_invoker = on) as
  select s.id, s.system_id, (app.system_label(s.system_id)).code as system_code, (app.system_label(s.system_id)).name as system_name,
         s.employee_id, (app.emp_brief(s.employee_id)).full_name as employee_name, (app.emp_brief(s.employee_id)).status as employee_status,
         s.level, s.granted_at, app.person_name(s.granted_by) as granted_by_name, s.request_id, s.removed_at
  from ops.system_access s;
revoke all on public.access_requests, public.system_access from anon;
grant select on public.access_requests, public.system_access to authenticated;
