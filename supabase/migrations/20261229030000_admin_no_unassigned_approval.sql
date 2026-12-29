-- User's request (2026-12-29): Admin no longer approves purchase-request steps that have no approver set.
-- Admin keeps every other right; "approve.unassigned" now comes only from a role that grants it (e.g. Procurement admin).
create or replace function app.rights_for(p_emp uuid, p text)
returns text[] language sql stable security definer set search_path = '' as $$
  select case
    when exists (select 1 from people.access a where a.employee_id = p_emp and a.platform = 'admin')
      then coalesce((select array_agg(r.key order by r.key) from app.rights r
                     where r.platform = p and not (r.platform = 'procurement' and r.key = 'approve.unassigned')), '{}')
    else app.role_rights_for(p_emp, p) end;
$$;
