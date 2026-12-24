-- IT platform, part 1: access requests (user, Dec 24 20:29 Bangkok "Go!").
-- Systems are the assets in the Assets platform's "Applications and data" group (APP); a system's owner is
-- its "Responsible" person there. Flow: request -> supervisor -> system owner -> IT grants. Every approval
-- needs two-step sign-in and nobody approves their own access. Granted access goes into a register that
-- access reviews and leavers will use next.

create sequence ops.access_request_no;

create table ops.access_requests (
  id           uuid primary key default gen_random_uuid(),
  ref          text not null unique default 'AR-' || lpad(nextval('ops.access_request_no')::text, 4, '0'),
  kind         text not null default 'grant' check (kind in ('grant', 'remove')),
  system_id    uuid not null references ops.assets(id),
  for_id       uuid not null references people.employees(id) on delete cascade,
  requested_by uuid not null references people.employees(id),
  level        text not null default 'User',
  reason       text,
  needed_by    date,
  status       text not null default 'supervisor' check (status in ('supervisor', 'owner', 'it', 'granted', 'removed', 'rejected', 'cancelled')),
  supervisor_by uuid, supervisor_at timestamptz,
  owner_by      uuid, owner_at timestamptz,
  done_by       uuid, done_at timestamptz,
  note         text,
  created_at   timestamptz not null default now()
);
create index on ops.access_requests (status);
create index on ops.access_requests (for_id);

create table ops.system_access (
  id          uuid primary key default gen_random_uuid(),
  system_id   uuid not null references ops.assets(id) on delete cascade,
  employee_id uuid not null references people.employees(id) on delete cascade,
  level       text not null default 'User',
  granted_at  timestamptz not null default now(),
  granted_by  uuid,
  request_id  uuid references ops.access_requests(id) on delete set null,
  removed_at  timestamptz, removed_by uuid
);
create unique index system_access_live on ops.system_access (system_id, employee_id, level) where removed_at is null;
create index on ops.system_access (employee_id) where removed_at is null;

create trigger track after insert or update or delete on ops.access_requests for each row execute function audit.track();
create trigger track after insert or update or delete on ops.system_access for each row execute function audit.track();

create or replace function app.is_it() returns boolean
language sql stable security definer set search_path = '' as $$ select app.is_admin() or app.has_access('it'); $$;
create or replace function app.system_owner(p_system uuid) returns uuid
language sql stable security definer set search_path = '' as $$ select responsible_id from ops.assets where id = p_system; $$;

alter table ops.access_requests enable row level security;
alter table ops.system_access enable row level security;
create policy read_ar on ops.access_requests for select to authenticated using (
  (select app.is_it()) or for_id = (select app.me()) or requested_by = (select app.me())
  or app.system_owner(system_id) = (select app.me())
  or for_id in (select e.id from people.employees e where e.supervisor_id = (select app.me())));
create policy read_sa on ops.system_access for select to authenticated using (
  (select app.is_it()) or employee_id = (select app.me()) or app.system_owner(system_id) = (select app.me())
  or employee_id in (select e.id from people.employees e where e.supervisor_id = (select app.me())));
grant select on ops.access_requests, ops.system_access to authenticated;

create or replace view public.access_requests with (security_invoker = on) as
  select r.id, r.ref, r.kind, r.system_id, a.code as system_code, a.name as system_name, r.for_id, f.full_name as for_name,
         r.requested_by, app.person_name(r.requested_by) as requested_by_name, r.level, r.reason, r.needed_by, r.status,
         r.supervisor_by, app.person_name(r.supervisor_by) as supervisor_name, r.supervisor_at,
         r.owner_by, app.person_name(r.owner_by) as owner_name, r.owner_at,
         r.done_by, app.person_name(r.done_by) as done_by_name, r.done_at, r.note, r.created_at,
         f.supervisor_id as for_supervisor_id, a.responsible_id as system_owner_id
  from ops.access_requests r join ops.assets a on a.id = r.system_id join people.employees f on f.id = r.for_id;
create or replace view public.system_access with (security_invoker = on) as
  select s.id, s.system_id, a.code as system_code, a.name as system_name, s.employee_id, e.full_name as employee_name, e.status as employee_status,
         s.level, s.granted_at, app.person_name(s.granted_by) as granted_by_name, s.request_id, s.removed_at
  from ops.system_access s join ops.assets a on a.id = s.system_id join people.employees e on e.id = s.employee_id;
grant select on public.access_requests, public.system_access to authenticated;

-- Systems anyone can ask for: active assets in the APP group, with their owner
create or replace function public.it_systems() returns table (id uuid, code text, name text, name_th text, asset_type text, owner_id uuid, owner_name text)
language sql stable security definer set search_path = '' as $$
  select a.id, a.code, a.name, a.name_th, a.asset_type, a.responsible_id, app.person_name(a.responsible_id)
  from ops.assets a join ops.asset_groups g on g.id = a.group_id
  where g.code = 'APP' and a.status = 'active' and app.me() is not null
  order by a.name;
$$;

-- Ask for access (for yourself, or as a supervisor for someone in your team; IT can ask for anyone)
create or replace function public.access_request(p_system uuid, p_for uuid, p_level text, p_reason text, p_needed_by date, p_kind text default 'grant') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); who uuid := coalesce(p_for, app.me()); e people.employees; r ops.access_requests; first text;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if not exists (select 1 from ops.assets a join ops.asset_groups g on g.id = a.group_id where a.id = p_system and g.code = 'APP' and a.status = 'active') then
    raise exception 'Choose a system from the list.'; end if;
  select * into e from people.employees where id = who;
  if e.id is null or e.status = 'left' then raise exception 'This person is not active.'; end if;
  if who <> me and e.supervisor_id is distinct from me and not app.is_it() then
    raise exception 'You can ask for yourself or for people in your team.' using errcode = '42501'; end if;
  if coalesce(p_kind, 'grant') = 'grant' and coalesce(trim(p_reason), '') = '' then raise exception 'Say why the access is needed.'; end if;
  if exists (select 1 from ops.access_requests x where x.system_id = p_system and x.for_id = who and x.kind = coalesce(p_kind, 'grant')
             and x.status in ('supervisor', 'owner', 'it')) then raise exception 'There is already an open request for this.'; end if;
  -- removals go straight to IT; grants start with the supervisor, unless the person has none or the supervisor asked
  first := case when coalesce(p_kind, 'grant') = 'remove' then 'it'
                when e.supervisor_id is null or e.supervisor_id = me then 'owner' else 'supervisor' end;
  insert into ops.access_requests (kind, system_id, for_id, requested_by, level, reason, needed_by, status, supervisor_by, supervisor_at)
  values (coalesce(p_kind, 'grant'), p_system, who, me, coalesce(nullif(trim(p_level), ''), 'User'), left(p_reason, 1000), p_needed_by, first,
          case when e.supervisor_id = me then me end, case when e.supervisor_id = me then now() end)
  returning * into r;
  -- the owner step is skipped when there is no owner, or the owner already approved as supervisor
  if r.status = 'owner' and (app.system_owner(p_system) is null or app.system_owner(p_system) = r.supervisor_by) then
    update ops.access_requests set status = 'it', owner_by = r.supervisor_by, owner_at = r.supervisor_at where id = r.id returning * into r;
  end if;
  return to_jsonb(r);
end $$;

-- Approve or reject at the step that waits on you
create or replace function public.access_decide(p_id uuid, p_approve boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r ops.access_requests; e people.employees; owner uuid;
begin
  perform app.need_mfa();
  select * into r from ops.access_requests where id = p_id for update;
  if not found then raise exception 'Request not found.'; end if;
  if r.for_id = me then raise exception 'You cannot approve your own access.' using errcode = '42501'; end if;
  select * into e from people.employees where id = r.for_id;
  owner := app.system_owner(r.system_id);
  if r.status = 'supervisor' then
    if e.supervisor_id is distinct from me and not app.is_admin() then raise exception 'Only their supervisor can approve this step.' using errcode = '42501'; end if;
  elsif r.status = 'owner' then
    if owner is distinct from me and not app.is_admin() then raise exception 'Only the system owner can approve this step.' using errcode = '42501'; end if;
  elsif r.status = 'it' then
    if not app.is_it() then raise exception 'Only IT can complete this step.' using errcode = '42501'; end if;
  else raise exception 'This request is already %.', r.status;
  end if;
  if not p_approve then
    update ops.access_requests set status = 'rejected', note = left(p_note, 500), done_by = me, done_at = now() where id = p_id returning * into r;
    return to_jsonb(r);
  end if;
  if r.status = 'supervisor' then
    update ops.access_requests set supervisor_by = me, supervisor_at = now(),
      status = case when owner is null or owner = me then 'it' else 'owner' end,
      owner_by = case when owner = me then me end, owner_at = case when owner = me then now() end
     where id = p_id returning * into r;
  elsif r.status = 'owner' then
    update ops.access_requests set owner_by = me, owner_at = now(), status = 'it' where id = p_id returning * into r;
  else
    if r.kind = 'grant' then
      insert into ops.system_access (system_id, employee_id, level, granted_by, request_id) values (r.system_id, r.for_id, r.level, me, r.id)
      on conflict do nothing;
    else
      update ops.system_access set removed_at = now(), removed_by = me where system_id = r.system_id and employee_id = r.for_id and removed_at is null;
    end if;
    update ops.access_requests set status = case when r.kind = 'grant' then 'granted' else 'removed' end, done_by = me, done_at = now(),
      note = coalesce(left(p_note, 500), note) where id = p_id returning * into r;
  end if;
  return to_jsonb(r);
end $$;

create or replace function public.access_cancel(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update ops.access_requests set status = 'cancelled' where id = p_id and requested_by = app.me() and status in ('supervisor', 'owner', 'it');
  if not found then raise exception 'Only your own open requests can be cancelled.'; end if;
end $$;

-- IT records access that already exists (moving in the current state), or removes it directly
create or replace function public.it_record_access(p_system uuid, p_employee uuid, p_level text, p_remove boolean default false) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  perform app.need_mfa();
  if not app.is_it() then raise exception 'Only IT can do this.' using errcode = '42501'; end if;
  if p_remove then
    update ops.system_access set removed_at = now(), removed_by = me where system_id = p_system and employee_id = p_employee
      and level = coalesce(nullif(trim(p_level), ''), level) and removed_at is null;
  else
    insert into ops.system_access (system_id, employee_id, level, granted_by) values (p_system, p_employee, coalesce(nullif(trim(p_level), ''), 'User'), me)
    on conflict do nothing;
  end if;
end $$;

-- people IT and supervisors can pick from (names only)
create or replace function public.it_people() returns table (id uuid, full_name text, email text, supervisor_id uuid)
language sql stable security definer set search_path = '' as $$
  select e.id, e.full_name, e.email, e.supervisor_id from people.employees e
  where e.status <> 'left' and app.me() is not null
    and (app.is_it() or e.id = app.me() or e.supervisor_id = app.me())
  order by e.full_name;
$$;

revoke execute on function app.is_it(), app.system_owner(uuid) from public, anon;
grant execute on function app.is_it(), app.system_owner(uuid) to authenticated;
revoke execute on function public.it_systems(), public.access_request(uuid, uuid, text, text, date, text), public.access_decide(uuid, boolean, text),
  public.access_cancel(uuid), public.it_record_access(uuid, uuid, text, boolean), public.it_people() from public, anon;
grant execute on function public.it_systems(), public.access_request(uuid, uuid, text, text, date, text), public.access_decide(uuid, boolean, text),
  public.access_cancel(uuid), public.it_record_access(uuid, uuid, text, boolean), public.it_people() to authenticated;
