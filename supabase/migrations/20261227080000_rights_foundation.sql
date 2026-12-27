-- Roles and rights down to activities, like eGRC (user, 2026-12-27).
-- Today's per-platform roles become built-in roles. Admins can create their own roles that give rights in several platforms.
-- A platform uses rights only once it is listed in app.settings 'rights.ready'; until then it keeps its old role checks.

create table if not exists app.rights (
  platform text not null, key text not null, label text not null, label_th text, grp text, sort int not null default 0,
  primary key (platform, key));
alter table app.rights enable row level security;

create table if not exists people.roles (
  id text primary key, name text not null, name_th text, description text, builtin boolean not null default false,
  platform text, rights jsonb not null default '{}'::jsonb, created_by uuid, updated_by uuid,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  constraint roles_id check (id ~ '^[a-z0-9_]+\.[a-z0-9_]+$'));
alter table people.roles enable row level security;

create table if not exists people.user_roles (
  employee_id uuid primary key references people.employees(id) on delete cascade,
  role_id text not null references people.roles(id), granted_by uuid, granted_at timestamptz not null default now());
alter table people.user_roles enable row level security;

-- built-in roles: one per platform role in use today (rights are filled in when each platform is switched over)
insert into people.roles (id, name, name_th, description, builtin, platform) values
  ('portal.member', 'Workplace member', 'สมาชิก Workplace', 'Opens Workplace and the Self apps', true, 'portal'),
  ('portal.grc', 'GRC team', 'ทีม GRC', 'Also sees eGRC links and GRC tasks', true, 'portal'),
  ('field.technician', 'Technician', 'ช่างเทคนิค', 'Works jobs, patrols and reports on a phone', true, 'field'),
  ('field.supervisor', 'Field supervisor', 'หัวหน้าภาคสนาม', 'Also assigns and checks jobs', true, 'field'),
  ('hr.member', 'HR team', 'ทีมฝ่ายบุคคล', 'People, units, sites, leave, attendance, points and the call tree', true, 'hr'),
  ('documents.admin', 'Document admin', 'ผู้ดูแลเอกสาร', 'Settings, templates and every document', true, 'documents'),
  ('documents.member', 'Document member', 'สมาชิกศูนย์เอกสาร', 'Drafts and reviews documents for their unit', true, 'documents'),
  ('it.member', 'IT team', 'ทีมไอที', 'Access requests, access reviews, leavers and the change log', true, 'it'),
  ('facility.member', 'Facility team', 'ทีมอาคารสถานที่', 'Equipment, PM plans, jobs, visitors, keys, patrols, stock and archive', true, 'facility'),
  ('bizdev.sales', 'Sales', 'ฝ่ายขาย', 'Own leads and quotations', true, 'bizdev'),
  ('bizdev.implementation', 'Implementation', 'ทีมส่งมอบ', 'Handover and contracts to deliver', true, 'bizdev'),
  ('bizdev.salesadmin', 'Sales admin', 'ธุรการฝ่ายขาย', 'Catalog, defaults and every quotation', true, 'bizdev'),
  ('bizdev.head', 'Head of sales', 'หัวหน้าฝ่ายขาย', 'Approves quotations and sees the team', true, 'bizdev'),
  ('training.admin', 'Training admin', 'ผู้ดูแลการอบรม', 'Courses, licences and results', true, 'training'),
  ('training.trainer', 'Trainer', 'วิทยากร', 'Runs classes and records results', true, 'training'),
  ('projects.admin', 'Project admin', 'ผู้ดูแลโครงการ', 'Settings and every project', true, 'projects'),
  ('projects.salesadmin', 'Project requester', 'ผู้ขอเปิดโครงการ', 'Starts project requests', true, 'projects'),
  ('projects.member', 'Project reviewer', 'ผู้ทบทวนโครงการ', 'Reviews requests for their department', true, 'projects'),
  ('procurement.admin', 'Procurement admin', 'ผู้ดูแลจัดซื้อ', 'Settings and every request and order', true, 'procurement'),
  ('procurement.accounting', 'Accounting', 'บัญชี', 'Works requests into purchase orders', true, 'procurement'),
  ('procurement.viewer', 'Procurement viewer', 'ผู้อ่านจัดซื้อ', 'Reads requests and orders', true, 'procurement'),
  ('suppliers.admin', 'Supplier admin', 'ผู้ดูแลผู้ขาย', 'Settings and every supplier', true, 'suppliers'),
  ('suppliers.manager', 'Supplier manager', 'ผู้จัดการผู้ขาย', 'Adds and updates suppliers', true, 'suppliers'),
  ('suppliers.viewer', 'Supplier viewer', 'ผู้อ่านผู้ขาย', 'Reads suppliers', true, 'suppliers')
on conflict (id) do nothing;

-- platforms switched over to rights
create or replace function app.rights_ready(p text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select s.value ? p from app.settings s where s.key = 'rights.ready'), false);
$$;

-- what this person may do on a platform: their role for that platform, else their own role's rights there
create or replace function app.rights_for(p_emp uuid, p text) returns text[]
language sql stable security definer set search_path = '' as $$
  select case
    when exists (select 1 from people.access a where a.employee_id = p_emp and a.platform = 'admin')
      then coalesce((select array_agg(r.key) from app.rights r where r.platform = p), '{}')
    when exists (select 1 from people.access a where a.employee_id = p_emp and a.platform = p)
      then coalesce((select array(select jsonb_array_elements_text(ro.rights -> p)) from people.access a join people.roles ro on ro.id = p || '.' || a.role
                     where a.employee_id = p_emp and a.platform = p), '{}')
    when app.rights_ready(p)
      then coalesce((select array(select jsonb_array_elements_text(ro.rights -> p)) from people.user_roles u join people.roles ro on ro.id = u.role_id
                     join people.employees e on e.id = u.employee_id and e.status = 'active' where u.employee_id = p_emp), '{}')
    else '{}' end;
$$;
create or replace function app.rights_on(p text) returns text[]
language sql stable security definer set search_path = '' as $$ select app.rights_for(app.me(), p); $$;
create or replace function app.can(p text, r text) returns boolean
language sql stable security definer set search_path = '' as $$ select app.me() is not null and r = any(app.rights_on(p)); $$;
create or replace function app.need_right(p text, r text) returns uuid
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.can(p, r) then raise exception 'You do not have the right to do this. An admin can give it to you in Users Management.' using errcode = '42501'; end if;
  return app.me();
end $$;

-- opening a platform: a role for it, or (once the platform uses rights) an own role with any right there
create or replace function app.has_access(p_platform text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from people.access a where a.employee_id = app.me() and a.platform = p_platform)
    or (app.rights_ready(p_platform) and cardinality(app.rights_on(p_platform)) > 0);
$$;
create or replace function app.has_access_for(p_emp uuid, p_platform text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from people.access a where a.employee_id = p_emp and a.platform = p_platform)
    or (app.rights_ready(p_platform) and cardinality(app.rights_for(p_emp, p_platform)) > 0);
$$;

-- whoami adds 'rights' (platform -> rights) and opens platforms that an own role reaches
do $mig$
declare src text := pg_get_functiondef('public.whoami()'::regprocedure);
  a text := $a$'{}'::jsonb),
    'reports',$a$;
  b text := $b$'{}'::jsonb)
      || coalesce((select jsonb_object_agg(r.p, 'custom') from (select distinct x.platform p from app.rights x) r
           where emp.status = 'active' and app.rights_ready(r.p) and not exists (select 1 from people.access a where a.employee_id = emp.id and a.platform = r.p)
             and cardinality(app.rights_for(emp.id, r.p)) > 0), '{}'::jsonb),
    'rights', coalesce((select jsonb_object_agg(r.p, to_jsonb(app.rights_for(emp.id, r.p))) from (select distinct x.platform p from app.rights x) r
           where emp.status = 'active' and app.rights_ready(r.p)), '{}'::jsonb),
    'role', (select jsonb_build_object('id', ro.id, 'name', ro.name) from people.user_roles u join people.roles ro on ro.id = u.role_id where u.employee_id = emp.id),
    'reports',$b$;
begin
  if position('''rights''' in src) > 0 then return; end if;
  if position(a in src) = 0 then raise exception 'whoami changed: anchor not found'; end if;
  execute replace(src, a, b);
end $mig$;

-- ---------- Admin: reading and changing roles ----------
create or replace function public.admin_roles() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return jsonb_build_object(
    'ready', coalesce((select s.value from app.settings s where s.key = 'rights.ready'), '[]'::jsonb),
    'rights', coalesce((select jsonb_agg(jsonb_build_object('platform', r.platform, 'key', r.key, 'label', r.label, 'label_th', r.label_th, 'grp', r.grp) order by r.platform, r.sort, r.key) from app.rights r), '[]'::jsonb),
    'roles', coalesce((select jsonb_agg(jsonb_build_object('id', ro.id, 'name', ro.name, 'name_th', ro.name_th, 'description', ro.description, 'builtin', ro.builtin,
        'platform', ro.platform, 'rights', ro.rights, 'updated_at', ro.updated_at,
        'people', case when ro.builtin then (select count(*) from people.access a where ro.id = a.platform || '.' || a.role)
                       else (select count(*) from people.user_roles u where u.role_id = ro.id) end) order by ro.builtin, ro.platform, ro.name) from people.roles ro), '[]'::jsonb),
    'assigned', coalesce((select jsonb_object_agg(u.employee_id, u.role_id) from people.user_roles u), '{}'::jsonb));
end $$;

-- save a role: p = {id?, name, name_th, description, rights {platform:[keys]}}; only platforms that use rights can change, and only known rights
create or replace function public.admin_role_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); v_id text := nullif(p ->> 'id', ''); old people.roles; v_rights jsonb := '{}'::jsonb; k text; arr jsonb; v_new people.roles;
begin
  if v_id is not null then select * into old from people.roles r where r.id = v_id; if not found then raise exception 'That role no longer exists.'; end if; end if;
  if coalesce(trim(p ->> 'name'), '') = '' then raise exception 'Give the role a name.'; end if;
  -- keep rights on platforms that are not switched over yet exactly as they were
  if old.id is not null then
    select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into v_rights from jsonb_each(old.rights) e where not app.rights_ready(e.key);
  end if;
  for k, arr in select * from jsonb_each(coalesce(p -> 'rights', '{}'::jsonb)) loop
    if not app.rights_ready(k) then continue; end if;
    if old.builtin and old.platform <> k then continue; end if;   -- a built-in role gives rights only on its own platform
    v_rights := v_rights || jsonb_build_object(k, coalesce((select jsonb_agg(r.key order by r.sort, r.key) from app.rights r
      where r.platform = k and r.key in (select jsonb_array_elements_text(arr))), '[]'::jsonb));
  end loop;
  if old.id is null then
    v_id := 'own.' || left(trim(both '_' from regexp_replace(lower(p ->> 'name'), '[^a-z0-9]+', '_', 'g')), 30);
    if v_id = 'own.' then v_id := 'own.role'; end if;
    while exists (select 1 from people.roles r where r.id = v_id) loop v_id := v_id || '_' || substr(md5(random()::text), 1, 3); end loop;
    insert into people.roles (id, name, name_th, description, builtin, rights, created_by, updated_by)
      values (v_id, trim(p ->> 'name'), nullif(trim(p ->> 'name_th'), ''), nullif(trim(p ->> 'description'), ''), false, v_rights, me, me) returning * into v_new;
  else
    update people.roles r set name = trim(p ->> 'name'), name_th = nullif(trim(p ->> 'name_th'), ''), description = nullif(trim(p ->> 'description'), ''),
      rights = v_rights, updated_by = me, updated_at = now() where r.id = v_id returning * into v_new;
  end if;
  perform audit.write('role', v_id, case when old.id is null then 'create' else 'update' end, to_jsonb(old), to_jsonb(v_new));
  return to_jsonb(v_new);
end $$;

create or replace function public.admin_role_delete(p_id text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); old people.roles;
begin
  select * into old from people.roles r where r.id = p_id;
  if not found then return; end if;
  if old.builtin then raise exception 'Built-in roles cannot be deleted. Untick its rights instead.'; end if;
  if exists (select 1 from people.user_roles u where u.role_id = p_id) then raise exception 'Give the people who hold this role another role first.'; end if;
  delete from people.roles r where r.id = p_id;
  perform audit.write('role', p_id, 'delete', to_jsonb(old), null);
end $$;

-- give a person an own role (null removes it)
create or replace function public.admin_user_role_set(p_employee uuid, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); old text;
begin
  select u.role_id into old from people.user_roles u where u.employee_id = p_employee;
  if coalesce(p_role, '') = '' then
    delete from people.user_roles u where u.employee_id = p_employee;
  else
    if not exists (select 1 from people.roles r where r.id = p_role and not r.builtin) then raise exception 'Pick one of your own roles.'; end if;
    insert into people.user_roles (employee_id, role_id, granted_by) values (p_employee, p_role, me)
      on conflict (employee_id) do update set role_id = excluded.role_id, granted_by = me, granted_at = now();
  end if;
  if old is distinct from nullif(p_role, '') then
    perform audit.write('user_role', p_employee::text, 'set', jsonb_build_object('role', old), jsonb_build_object('role', nullif(p_role, '')));
  end if;
end $$;

-- the person's rights on a platform, for the Users list
create or replace function public.admin_user_rights(p_employee uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return coalesce((select jsonb_object_agg(x.p, to_jsonb(app.rights_for(p_employee, x.p))) from (select distinct r.platform p from app.rights r) x), '{}'::jsonb);
end $$;

do $g$ declare f text; begin
  foreach f in array array['public.admin_roles()', 'public.admin_role_save(jsonb)', 'public.admin_role_delete(text)', 'public.admin_user_role_set(uuid,text)', 'public.admin_user_rights(uuid)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $g$;
