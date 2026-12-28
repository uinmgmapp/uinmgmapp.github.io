-- A person can hold several roles. Their rights on a platform are everything their roles give there added together:
-- the platform's built-in role (people.access) plus each of their own roles. Admin still has every right.

alter table people.user_roles drop constraint user_roles_pkey;
alter table people.user_roles add primary key (employee_id, role_id);

/** Rights a person gets from their roles alone (no Admin shortcut). Used for seats and to show where access comes from. */
create or replace function app.role_rights_for(p_emp uuid, p text) returns text[] language sql stable security definer set search_path = '' as $$
  select coalesce(array(select distinct k from (
      select jsonb_array_elements_text(ro.rights -> p) k
        from people.access a join people.roles ro on ro.id = p || '.' || a.role
       where a.employee_id = p_emp and a.platform = p
      union all
      select jsonb_array_elements_text(ro.rights -> p)
        from people.user_roles u join people.roles ro on ro.id = u.role_id
        join people.employees e on e.id = u.employee_id and e.status = 'active'
       where u.employee_id = p_emp and app.rights_ready(p)) x order by k), '{}');
$$;
revoke execute on function app.role_rights_for(uuid, text) from public, anon, authenticated;

create or replace function app.rights_for(p_emp uuid, p text) returns text[] language sql stable security definer set search_path = '' as $$
  select case
    when exists (select 1 from people.access a where a.employee_id = p_emp and a.platform = 'admin')
      then coalesce((select array_agg(r.key order by r.key) from app.rights r where r.platform = p), '{}')
    else app.role_rights_for(p_emp, p) end;
$$;

-- whoami: every own role the person holds (role keeps the first one for older pages)
select app.mig_swap('public.whoami()',
  $o$'role', (select jsonb_build_object('id', ro.id, 'name', ro.name) from people.user_roles u join people.roles ro on ro.id = u.role_id where u.employee_id = emp.id),$o$,
  $n$'role', (select jsonb_build_object('id', ro.id, 'name', ro.name) from people.user_roles u join people.roles ro on ro.id = u.role_id where u.employee_id = emp.id order by ro.name limit 1),
    'roles', coalesce((select jsonb_agg(jsonb_build_object('id', ro.id, 'name', ro.name) order by ro.name) from people.user_roles u join people.roles ro on ro.id = u.role_id where u.employee_id = emp.id), '[]'::jsonb),$n$);

/** Sets all of a person's own roles at once. An empty list takes them all away. */
create or replace function public.admin_user_roles_set(p_employee uuid, p_roles text[]) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); old text[]; want text[] := coalesce((select array_agg(distinct x order by x) from unnest(coalesce(p_roles, '{}')) x where coalesce(x, '') <> ''), '{}');
begin
  if not exists (select 1 from people.employees e where e.id = p_employee) then raise exception 'Person not found.'; end if;
  if exists (select 1 from unnest(want) x where not exists (select 1 from people.roles r where r.id = x and not r.builtin)) then
    raise exception 'Pick from your own roles.'; end if;
  select coalesce(array_agg(u.role_id order by u.role_id), '{}') into old from people.user_roles u where u.employee_id = p_employee;
  if old = want then return; end if;
  delete from people.user_roles u where u.employee_id = p_employee and not (u.role_id = any (want));
  insert into people.user_roles (employee_id, role_id, granted_by)
    select p_employee, x, me from unnest(want) x on conflict (employee_id, role_id) do nothing;
  perform audit.write('user_role', p_employee::text, 'set', jsonb_build_object('roles', to_jsonb(old)), jsonb_build_object('roles', to_jsonb(want)));
end $$;
revoke execute on function public.admin_user_roles_set(uuid, text[]) from anon;

-- the single-role call stays for older pages: it now replaces all own roles with that one
create or replace function public.admin_user_role_set(p_employee uuid, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.admin_user_roles_set(p_employee, case when coalesce(p_role, '') = '' then '{}'::text[] else array[p_role] end);
end $$;

-- Roles & rights: who holds which own roles, as a list per person
select app.mig_swap('public.admin_roles()',
  $o$'assigned', coalesce((select jsonb_object_agg(u.employee_id, u.role_id) from people.user_roles u), '{}'::jsonb)$o$,
  $n$'assigned', coalesce((select jsonb_object_agg(x.employee_id, x.ids) from (select u.employee_id, jsonb_agg(u.role_id order by u.role_id) ids from people.user_roles u group by u.employee_id) x), '{}'::jsonb)$n$);

-- Seats: count everyone whose roles give them the app, not only per-platform roles.
-- eGRC counts people whose roles give the Workplace eGRC right. Admin's every-right shortcut does not use a seat by itself.
create or replace function app.licence_seats_used(p_app text) returns integer language sql stable security definer set search_path = '' as $$
  select count(*)::int from people.employees e
   where e.status = 'active' and (
     case when p_app = 'egrc' then
       exists (select 1 from people.access a where a.employee_id = e.id and a.platform = 'portal' and a.role = 'grc')
       or 'egrc' = any (app.role_rights_for(e.id, 'portal'))
     else
       exists (select 1 from people.access a where a.employee_id = e.id and a.platform = p_app)
       or cardinality(app.role_rights_for(e.id, p_app)) > 0
     end);
$$;

create or replace function public.admin_licences()
 returns table(app text, plan text, licence_key text, seats integer, starts_on date, ends_on date, active boolean, note text, state text, seats_used integer, updated_by_name text, updated_at timestamp with time zone)
 language sql stable security definer set search_path = '' as $$
  select l.app, l.plan, l.licence_key, l.seats, l.starts_on, l.ends_on, l.active, l.note,
    case when not l.active then 'off' when l.starts_on > (now() at time zone 'Asia/Bangkok')::date then 'future'
         when l.ends_on is not null and l.ends_on < (now() at time zone 'Asia/Bangkok')::date then 'expired'
         when l.ends_on is not null and l.ends_on < (now() at time zone 'Asia/Bangkok')::date + 30 then 'ending' else 'active' end,
    app.licence_seats_used(l.app),
    app.person_name(l.updated_by), l.updated_at
  from app.licences l where app.is_admin() order by l.app;
$$;
