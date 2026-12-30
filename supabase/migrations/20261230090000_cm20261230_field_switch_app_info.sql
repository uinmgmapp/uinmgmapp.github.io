-- #cm20261230-01: Field app switch, app info from App Backend, and whoami without the old owner claim.

-- 1. whoami: the first-run setup code is now the only way to become the first Admin, so the old
--    "first signed-in login becomes owner" branch is removed. Adds field_on for the menus.
create or replace function public.whoami() returns jsonb
language plpgsql security definer set search_path to '' as $function$
declare uid uuid := auth.uid(); mail text := lower(coalesce((select auth.jwt()) ->> 'email', '')); emp people.employees;
begin
  if uid is null then raise exception 'Not signed in.'; end if;
  select * into emp from people.employees where user_id = uid;
  if not found and mail <> '' and not vendor.is_backend_login(uid) then
    update people.employees set user_id = uid, status = case when status = 'invited' then 'active' else status end
      where email = mail and user_id is null and status <> 'left'
      returning * into emp;
  end if;
  return jsonb_build_object(
    'user_id', uid,
    'aal', coalesce((select auth.jwt()) ->> 'aal', 'aal1'),
    'owner_claimed', true,
    'field_on', coalesce((select (s.value #>> '{}')::boolean from app.settings s where s.key = 'field.enabled'), false),
    'employee', case when emp.id is null then null else jsonb_build_object(
        'id', emp.id, 'full_name', emp.full_name, 'full_name_th', emp.full_name_th, 'email', emp.email,
        'employee_no', emp.employee_no, 'position', emp.position, 'unit_id', emp.unit_id, 'status', emp.status) end,
    'access', coalesce((select jsonb_object_agg(a.platform, a.role) from people.access a
                        where a.employee_id = emp.id and emp.status = 'active'), '{}'::jsonb)
      || coalesce((select jsonb_object_agg(r.p, 'custom') from (select distinct x.platform p from app.rights x) r
           where emp.status = 'active' and app.rights_ready(r.p) and not exists (select 1 from people.access a where a.employee_id = emp.id and a.platform = r.p)
             and cardinality(app.rights_for(emp.id, r.p)) > 0), '{}'::jsonb),
    'rights', coalesce((select jsonb_object_agg(r.p, to_jsonb(app.rights_for(emp.id, r.p))) from (select distinct x.platform p from app.rights x) r
           where emp.status = 'active' and app.rights_ready(r.p)), '{}'::jsonb),
    'role', (select jsonb_build_object('id', ro.id, 'name', ro.name) from people.user_roles u join people.roles ro on ro.id = u.role_id where u.employee_id = emp.id order by ro.name limit 1),
    'roles', coalesce((select jsonb_agg(jsonb_build_object('id', ro.id, 'name', ro.name) order by ro.name) from people.user_roles u join people.roles ro on ro.id = u.role_id where u.employee_id = emp.id), '[]'::jsonb),
    'reports', (select count(*) from people.employees r where r.supervisor_id = emp.id and r.status = 'active'),
    'apps', to_jsonb(app.licensed_apps()),
    'apps_expired', to_jsonb(app.expired_apps()));
end $function$;

-- 2. Admin > Field app > Enable Field App. Off until an Admin turns it on; while off, field app sessions get no access.
create or replace function public.admin_save_setting(p_key text, p_value jsonb) returns jsonb
language plpgsql security definer set search_path to '' as $function$
declare me uuid := app.need_admin();
begin
  if p_key = 'field.enabled' then
    if jsonb_typeof(p_value) <> 'boolean' then raise exception 'Turn it on or off.'; end if;
  elsif p_key = 'field.relock_minutes' then
    if jsonb_typeof(p_value) <> 'number' or (p_value::text)::numeric not between 0 and 1440 or (p_value::text)::numeric % 1 <> 0 then
      raise exception 'Enter whole minutes from 0 to 1440 (0 turns it off).';
    end if;
  elsif p_key = 'field.lock_shows' then
    if p_value #>> '{}' not in ('employee_no', 'name') then raise exception 'Choose employee ID or full name.'; end if;
  else
    raise exception 'Unknown setting.';
  end if;
  insert into app.settings (key, value, updated_by) values (p_key, p_value, me)
  on conflict (key) do update set value = excluded.value, updated_by = me, updated_at = now();
  if p_key = 'field.enabled' then perform audit.write('settings', p_key, 'update', null, jsonb_build_object('enabled', p_value)); end if;
  return public.field_settings();
end $function$;

create or replace function app.field_on() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select (s.value #>> '{}')::boolean from app.settings s where s.key = 'field.enabled'), false);
$$;
revoke all on function app.field_on() from public, anon, authenticated;

create or replace function app.me() returns uuid
language sql stable security definer set search_path to '' as $function$
  select app.me_session()
  where not (select app.tenant_blocked())
    and exists (
    select 1 from app.devices d
    where d.session_id = (select app.session_id())
      and d.activated and d.ended_at is null
      and ((d.kind = 'field' and (select app.field_on())) or (d.kind <> 'field' and (select app.aal2()))));
$function$;

-- 3. App info released from App Backend: terms of service, privacy policy, about (version and notes).
create table if not exists vendor.app_info (
  key text primary key check (key in ('terms', 'privacy', 'about')),
  title text not null,
  body text not null default '',
  version text,
  published_body text, published_version text, published_at timestamptz,
  updated_at timestamptz not null default now(), updated_by uuid
);
alter table vendor.app_info enable row level security;
revoke all on vendor.app_info from public, anon, authenticated;
insert into vendor.app_info (key, title) values ('terms', 'Terms of service'), ('privacy', 'Privacy policy'), ('about', 'About the app')
on conflict (key) do nothing;

create or replace function public.app_info() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when auth.uid() is null then null else coalesce((select jsonb_agg(jsonb_build_object('key', i.key, 'title', i.title,
      'body', i.published_body, 'version', i.published_version, 'published_at', i.published_at) order by array_position(array['about', 'terms', 'privacy'], i.key))
    from vendor.app_info i where i.published_at is not null), '[]'::jsonb) end;
$$;
revoke all on function public.app_info() from public, anon;
grant execute on function public.app_info() to authenticated;

create or replace function public.vb_app_info() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform vendor.me();
  return coalesce((select jsonb_agg(jsonb_build_object('key', i.key, 'title', i.title, 'body', i.body, 'version', i.version,
      'published_body', i.published_body, 'published_version', i.published_version, 'published_at', i.published_at, 'updated_at', i.updated_at)
    order by array_position(array['about', 'terms', 'privacy'], i.key)) from vendor.app_info i), '[]'::jsonb);
end $$;

create or replace function public.vb_app_info_save(p_key text, p_title text, p_body text, p_version text, p_publish boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(true);
begin
  if p_key not in ('terms', 'privacy', 'about') then raise exception 'Unknown page.'; end if;
  if nullif(trim(p_title), '') is null then raise exception 'Give it a title.'; end if;
  if coalesce(p_publish, false) and nullif(trim(p_body), '') is null then raise exception 'Write the text before you release it.'; end if;
  update vendor.app_info set title = trim(left(p_title, 120)), body = left(coalesce(p_body, ''), 100000), version = nullif(trim(left(p_version, 40)), ''),
    published_body = case when coalesce(p_publish, false) then left(coalesce(p_body, ''), 100000) else published_body end,
    published_version = case when coalesce(p_publish, false) then nullif(trim(left(p_version, 40)), '') else published_version end,
    published_at = case when coalesce(p_publish, false) then now() else published_at end,
    updated_at = now(), updated_by = me.user_id
  where key = p_key;
  perform vendor.note(case when coalesce(p_publish, false) then 'appinfo.release' else 'appinfo.save' end, jsonb_build_object('page', p_key, 'version', nullif(trim(p_version), '')));
end $$;

do $$ declare f text; begin
  foreach f in array array['vb_app_info()', 'vb_app_info_save(text,text,text,text,boolean)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
