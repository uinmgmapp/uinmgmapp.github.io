-- =====================================================================
-- Device management (user, Dec 24 08:59):
--   * every person: one signed-in session on a computer at a time, and the field app on one phone at a time;
--     the newest sign-in wins and the older one is signed out;
--   * everyone sees their own devices under Profile and can sign one out;
--   * admins set the limits and see or sign out anyone's devices in Admin.
-- Supabase's own "single session per user" needs a paid plan, so this is done here:
-- each app checks in with its session, and ending a session deletes it from auth.sessions
-- (no more token refresh). app.me() only answers for a session that still exists, so a
-- signed-out device loses access at once, not when its token expires.
-- Later (not built): an activation code before the field app works on a new phone.
-- =====================================================================

create table app.devices (
  session_id  uuid primary key,
  user_id     uuid not null,
  employee_id uuid references people.employees(id) on delete cascade,
  kind        text not null check (kind in ('web', 'field')),
  label       text,
  device_key  text,
  created_at  timestamptz not null default now(),
  last_seen   timestamptz not null default now(),
  ended_at    timestamptz,
  ended_why   text
);
create index devices_user on app.devices (user_id) where ended_at is null;
alter table app.devices enable row level security;

insert into app.settings (key, value) values ('devices.policy', '{"one_web": true, "one_field": true, "one_total": false}')
on conflict (key) do nothing;

-- this request's session, from the token
create or replace function app.session_id() returns uuid
language sql stable set search_path = '' as $$
  select nullif(auth.jwt() ->> 'session_id', '')::uuid;
$$;

-- the signed-in employee, but only while their session is still live
create or replace function app.me() returns uuid
language sql stable security definer set search_path = '' as $$
  select e.id from people.employees e
  where e.user_id = (select auth.uid()) and e.status = 'active'
    and exists (select 1 from auth.sessions s where s.id = (select app.session_id()));
$$;

create or replace function app.end_session(p_session uuid, p_why text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  delete from auth.sessions where id = p_session;
  update app.devices set ended_at = now(), ended_why = p_why where session_id = p_session and ended_at is null;
end $$;

create or replace function public.device_policy() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce((select value from app.settings where key = 'devices.policy'), '{}'::jsonb) where app.me() is not null;
$$;

-- Called by each app when it opens. Returns {ok:true} or {ok:false} when a newer sign-in replaced this one.
create or replace function public.device_checkin(p_kind text, p_label text, p_device text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); sid uuid := app.session_id(); me uuid := app.me(); pol jsonb; mine timestamptz;
  newer uuid; ended int := 0; r record;
begin
  if me is null or sid is null then return jsonb_build_object('ok', false); end if;
  if p_kind not in ('web', 'field') then raise exception 'Unknown app.'; end if;
  insert into app.devices (session_id, user_id, employee_id, kind, label, device_key)
  values (sid, uid, me, p_kind, left(p_label, 120), left(p_device, 64))
  on conflict (session_id) do update set kind = excluded.kind, label = excluded.label, device_key = excluded.device_key, last_seen = now();
  pol := coalesce((select value from app.settings where key = 'devices.policy'), '{}'::jsonb);
  select s.created_at into mine from auth.sessions s where s.id = sid;
  -- the live sessions this one competes with under the limits
  for r in
    select d.session_id, s.created_at from app.devices d join auth.sessions s on s.id = d.session_id
    where d.user_id = uid and d.ended_at is null and d.session_id <> sid
      and (coalesce((pol->>'one_total')::boolean, false)
           or (d.kind = 'web' and p_kind = 'web' and coalesce((pol->>'one_web')::boolean, true))
           or (d.kind = 'field' and p_kind = 'field' and coalesce((pol->>'one_field')::boolean, true)))
  loop
    if r.created_at > mine then newer := r.session_id;
    else perform app.end_session(r.session_id, 'newer sign-in'); ended := ended + 1;
    end if;
  end loop;
  if newer is not null then
    perform app.end_session(sid, 'newer sign-in');
    return jsonb_build_object('ok', false);
  end if;
  return jsonb_build_object('ok', true, 'ended', ended);
end $$;

-- Is this session still live? Also keeps "last seen" fresh.
create or replace function public.device_alive() returns boolean
language plpgsql security definer set search_path = '' as $$
declare sid uuid := app.session_id();
begin
  if sid is null or not exists (select 1 from auth.sessions where id = sid) then return false; end if;
  update app.devices set last_seen = now() where session_id = sid and last_seen < now() - interval '1 minute';
  return true;
end $$;

-- Your own live devices
create or replace function public.device_list() returns table (session_id uuid, kind text, label text, signed_in timestamptz, last_seen timestamptz, this_device boolean)
language sql stable security definer set search_path = '' as $$
  select d.session_id, d.kind, d.label, s.created_at, greatest(d.last_seen, coalesce(s.refreshed_at, s.created_at)), d.session_id = app.session_id()
  from app.devices d join auth.sessions s on s.id = d.session_id
  where d.user_id = auth.uid() and d.ended_at is null and app.me() is not null
  order by d.last_seen desc;
$$;

-- Sign out one of your own devices (admins: anyone's, with two-step sign-in)
create or replace function public.device_signout(p_session uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare owner uuid;
begin
  if app.me() is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  select user_id into owner from app.devices where session_id = p_session;
  if owner is null then select user_id into owner from auth.sessions where id = p_session; end if;
  if owner is distinct from auth.uid() then
    perform app.need_admin();
  end if;
  perform app.end_session(p_session, case when owner = auth.uid() then 'signed out by you' else 'signed out by an admin' end);
end $$;

-- Admin: every live device
create or replace function public.admin_devices() returns table (session_id uuid, employee_id uuid, full_name text, email text, kind text, label text, signed_in timestamptz, last_seen timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return query
    select d.session_id, d.employee_id, e.full_name, e.email, d.kind, d.label, s.created_at, greatest(d.last_seen, coalesce(s.refreshed_at, s.created_at))
    from app.devices d join auth.sessions s on s.id = d.session_id left join people.employees e on e.id = d.employee_id
    where d.ended_at is null order by e.full_name, d.last_seen desc;
end $$;

create or replace function public.device_policy_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); v jsonb;
begin
  v := jsonb_build_object('one_web', coalesce((p->>'one_web')::boolean, true), 'one_field', coalesce((p->>'one_field')::boolean, true),
                          'one_total', coalesce((p->>'one_total')::boolean, false));
  insert into app.settings (key, value, updated_by) values ('devices.policy', v, me)
  on conflict (key) do update set value = excluded.value, updated_by = me, updated_at = now();
  return v;
end $$;

revoke execute on function app.session_id(), app.end_session(uuid, text) from public, anon, authenticated;
revoke execute on function public.device_policy(), public.device_checkin(text, text, text), public.device_alive(), public.device_list(),
  public.device_signout(uuid), public.admin_devices(), public.device_policy_save(jsonb) from public, anon;
grant execute on function public.device_policy(), public.device_checkin(text, text, text), public.device_alive(), public.device_list(),
  public.device_signout(uuid), public.admin_devices(), public.device_policy_save(jsonb) to authenticated;
