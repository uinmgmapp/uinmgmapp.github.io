-- HR > People: delete an employee who has no history (for example invited by mistake, never used).
-- Anyone with history is refused with what blocks it; HR marks them as left instead, which keeps the history.
-- Setup rows (access, roles, devices, sign-in codes, site/group/unit memberships, allowances, onboarding tasks,
-- BCP setup, training not yet started) go with the person. Everything else counts as history.

create or replace function app.hr_delete_blockers(p_emp uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare f record; n bigint; out jsonb := '[]'::jsonb; lbl text;
begin
  for f in
    select c.conrelid::regclass::text as tbl, a.attname::text as col
      from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = any (c.conkey)
     where c.contype = 'f' and c.confrelid = 'people.employees'::regclass
  loop
    -- setup that leaves with the person
    continue when f.tbl in ('people.access', 'people.user_roles', 'app.devices', 'app.push_subs', 'app.phone_activations', 'app.activation_codes',
                            'app.phone_approvals', 'people.leave_allowances', 'people.lifecycle_tasks', 'ops.site_members', 'ops.asset_group_members',
                            'dc.unit_roles', 'bcp.coordinators', 'bcp.contacts')
      or (f.tbl = 'bcp.leaders' and f.col = 'employee_id');
    if f.tbl = 'trn.assignments' and f.col = 'employee_id' then
      execute 'select count(*) from trn.assignments where employee_id = $1 and (completed_on is not null or result is not null or score is not null)' into n using p_emp;
    else
      execute format('select count(*) from %s where %I = $1', f.tbl, f.col) into n using p_emp;
    end if;
    continue when n = 0;
    lbl := case
      when f.tbl = 'people.employees' then 'supervisor of other people'
      when f.tbl like 'people.leave%' then 'leave'
      when f.tbl in ('ops.punches', 'ops.log_entries', 'ops.patrol_scans') then 'clock-ins and field records'
      when f.tbl like 'trn.%' then 'training'
      when f.tbl like 'pts.%' then 'points'
      when f.tbl like 'pc.%' then 'purchase requests and approvals'
      when f.tbl like 'bcp.%' then 'BCP call tree and events'
      when f.tbl like 'dc.%' then 'Document Center'
      when f.tbl like 'bd.%' then 'Business Development'
      when f.tbl like 'pm.%' then 'Project Management'
      when f.tbl in ('ops.assets', 'ops.asset_handovers', 'ops.asset_counts', 'ops.asset_count_lines') then 'assets'
      when f.tbl like 'ops.%' then 'Facility and IT records'
      when f.tbl like 'people.%' then 'HR records'
      else 'other records' end;
    out := case when out @> jsonb_build_array(jsonb_build_object('label', lbl)) then
             (select jsonb_agg(case when x->>'label' = lbl then jsonb_set(x, '{n}', to_jsonb((x->>'n')::bigint + n)) else x end) from jsonb_array_elements(out) x)
           else out || jsonb_build_array(jsonb_build_object('label', lbl, 'n', n)) end;
  end loop;
  -- the person's own sign-ins
  if exists (select 1 from people.employees e join auth.sessions s on s.user_id = e.user_id where e.id = p_emp)
     or exists (select 1 from people.employees e join auth.users u on u.id = e.user_id where e.id = p_emp and u.last_sign_in_at is not null) then
    out := out || jsonb_build_array(jsonb_build_object('label', 'has signed in', 'n', 1));
  end if;
  return out;
end $$;
revoke all on function app.hr_delete_blockers(uuid) from public, anon, authenticated;

-- what would stop a delete, for the page to show before asking for a reason
create or replace function public.hr_employee_delete_check(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.can('hr', 'people.manage') then raise exception 'You need the HR "manage people" right.' using errcode = '42501'; end if;
  if p_id = app.me() then return jsonb_build_object('ok', false, 'blockers', jsonb_build_array(jsonb_build_object('label', 'this is you', 'n', 1))); end if;
  return (select jsonb_build_object('ok', jsonb_array_length(b) = 0, 'blockers', b) from (select app.hr_delete_blockers(p_id) b) x);
end $$;
revoke all on function public.hr_employee_delete_check(uuid) from public, anon;
grant execute on function public.hr_employee_delete_check(uuid) to authenticated;

create or replace function public.hr_employee_delete(p_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_right_mfa('hr', 'people.manage'); e people.employees; b jsonb;
begin
  if coalesce(trim(p_reason), '') = '' then raise exception 'Say why this person is being deleted.'; end if;
  select * into e from people.employees where id = p_id for update;
  if e.id is null then raise exception 'Person not found.'; end if;
  if e.id = me then raise exception 'You cannot delete yourself.' using errcode = '42501'; end if;
  b := app.hr_delete_blockers(e.id);
  if jsonb_array_length(b) > 0 then
    raise exception 'This person has history (%). Mark them as left instead.',
      (select string_agg(x->>'label', ', ') from jsonb_array_elements(b) x) using errcode = '42501';
  end if;
  perform audit.write('people.employee', e.id::text, 'delete', jsonb_build_object('employee_no', e.employee_no, 'full_name', e.full_name, 'status', e.status, 'reason', trim(p_reason)), null);
  delete from trn.assignments where employee_id = e.id;
  delete from bcp.leaders where employee_id = e.id;
  delete from people.employees where id = e.id;           -- setup rows go with it (cascade)
  if e.user_id is not null and not exists (select 1 from people.employees x where x.user_id = e.user_id) then
    delete from auth.users where id = e.user_id;           -- the unused invite stops working
  end if;
  return jsonb_build_object('deleted', e.id, 'full_name', e.full_name);
end $$;
revoke all on function public.hr_employee_delete(uuid, text) from public, anon;
grant execute on function public.hr_employee_delete(uuid, text) to authenticated;
