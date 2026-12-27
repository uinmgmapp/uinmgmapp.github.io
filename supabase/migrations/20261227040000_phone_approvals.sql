-- Approve Workplace checks on your phone (user's go 2026-12-27, all three suggestions):
-- a computer asks, the person's registered phone shows the request, they pick the matching number and confirm with
-- Face ID or fingerprint. The approval counts for the rest of that computer's sign-in, like the authenticator code;
-- starting a BCP alert still needs a fresh one. "This wasn't me" ends that computer's sign-in and alerts the Admins.
-- The authenticator code stays as everyone's fallback.
create table app.phone_approvals (
  id uuid primary key default gen_random_uuid(),
  employee_id uuid not null references people.employees(id) on delete cascade,
  user_id uuid not null,
  session_id uuid not null,                       -- the computer's sign-in that asked
  label text,                                     -- "Windows · Chrome"
  code int not null check (code between 10 and 99),
  choices int[] not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'denied', 'expired', 'wrong')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '2 minutes',
  decided_at timestamptz,
  phone_session uuid
);
create index phone_approvals_emp on app.phone_approvals (employee_id, created_at desc);
create index phone_approvals_sess on app.phone_approvals (session_id) where status = 'approved';
alter table app.phone_approvals enable row level security;

-- the session counts as two-step: the authenticator code, a passkey sign-in, or a phone approval for this very sign-in
create or replace function app.aal2() returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select auth.jwt()) ->> 'aal', '') = 'aal2'
      or exists (select 1 from jsonb_array_elements(coalesce((select auth.jwt()) -> 'amr', '[]'::jsonb)) a where a ->> 'method' = 'passkey')
      or exists (select 1 from app.phone_approvals p where p.session_id = app.session_id() and p.user_id = auth.uid() and p.status = 'approved');
$$;
-- a fresh check: a passkey or code in the last few minutes, or a phone approval for this sign-in in the last few minutes
create or replace function app.fresh_check(p_minutes int) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from jsonb_array_elements(coalesce((select auth.jwt()) -> 'amr', '[]'::jsonb)) a
                 where a ->> 'method' in ('passkey', 'totp', 'webauthn')
                   and coalesce((a ->> 'timestamp')::bigint, 0) >= extract(epoch from now())::bigint - p_minutes * 60)
      or exists (select 1 from app.phone_approvals p where p.session_id = app.session_id() and p.user_id = auth.uid()
                   and p.status = 'approved' and p.decided_at >= now() - make_interval(mins => p_minutes));
$$;

-- for the apps: does this sign-in already count as two-step?
create or replace function public.step_ok() returns boolean language sql stable security definer set search_path = '' as $$
  select app.aal2();
$$;

-- computer: ask my phone
create or replace function public.approval_request(p_label text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); sid uuid := app.session_id(); c int; ch int[]; r app.phone_approvals; n int;
begin
  if me is null or sid is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if not exists (select 1 from app.devices d where d.employee_id = me and d.kind = 'field' and d.activated and d.ended_at is null) then
    raise exception 'Your phone is not signed in to the field app. Use the authenticator code.'; end if;
  select count(*) into n from app.phone_approvals p where p.employee_id = me and p.created_at > now() - interval '10 minutes';
  if n >= 3 then raise exception 'Too many requests. Wait a few minutes or use the authenticator code.'; end if;
  update app.phone_approvals set status = 'expired' where session_id = sid and status = 'pending';
  c := 10 + floor(random() * 90)::int;
  ch := array[c] || array(select distinct z.y from (select 10 + floor(random() * 90)::int y from generate_series(1, 20)) z where z.y <> c limit 2);
  select array_agg(x order by random()) into ch from unnest(ch) x;
  insert into app.phone_approvals (employee_id, user_id, session_id, label, code, choices)
  values (me, auth.uid(), sid, left(p_label, 80), c, ch) returning * into r;
  perform audit.write('app.phone_approvals', r.id::text, 'request', null, jsonb_build_object('label', r.label));
  perform app.bcp_push(array[me], 'Confirm it is you', 'Workplace on ' || coalesce(r.label, 'a computer') || ' is asking. Open to approve.', '/field/#approve', 'approve-' || r.id);
  return jsonb_build_object('id', r.id, 'code', r.code, 'expires_at', r.expires_at);
end $$;

-- computer: has my phone answered?
create or replace function public.approval_status(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare r app.phone_approvals;
begin
  select * into r from app.phone_approvals where id = p_id and user_id = auth.uid() and session_id = app.session_id();
  if r.id is null then return 'unknown'; end if;
  if r.status = 'pending' and r.expires_at < now() then
    update app.phone_approvals set status = 'expired' where id = p_id;
    perform audit.write('app.phone_approvals', p_id::text, 'expired', null, null);
    return 'expired';
  end if;
  return r.status;
end $$;

-- phone: requests waiting for me (without the number, which only the computer shows)
create or replace function public.approval_pending() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'label', p.label, 'choices', p.choices, 'created_at', p.created_at, 'expires_at', p.expires_at) order by p.created_at desc), '[]')
  from app.phone_approvals p where p.employee_id = app.me() and p.status = 'pending' and p.expires_at > now();
$$;

-- phone: approve (the matching number, after a fresh Face ID or fingerprint) or "This wasn't me"
create or replace function public.approval_decide(p_id uuid, p_pick int, p_ok boolean) returns text language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); sid uuid := app.session_id(); r app.phone_approvals;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if not exists (select 1 from app.devices d where d.session_id = sid and d.employee_id = me and d.kind = 'field' and d.activated and d.ended_at is null) then
    raise exception 'Only your registered phone can answer this.' using errcode = '42501'; end if;
  select * into r from app.phone_approvals where id = p_id and employee_id = me for update;
  if r.id is null then raise exception 'This request was not found.'; end if;
  if r.status <> 'pending' or r.expires_at < now() then raise exception 'This request has ended. Ask again on the computer.'; end if;
  if not p_ok then
    update app.phone_approvals set status = 'denied', decided_at = now(), phone_session = sid where id = p_id;
    perform app.end_session(r.session_id, 'refused on phone');
    perform audit.write('app.phone_approvals', p_id::text, 'denied', null, jsonb_build_object('label', r.label));
    perform app.bcp_push(array(select a.employee_id from people.access a where a.platform = 'admin' and a.employee_id <> me),
      'Sign-in refused on phone', app.person_name(me) || ' said a Workplace check on ' || coalesce(r.label, 'a computer') || ' was not them. That sign-in was ended.', '/field/#more', 'refused-' || p_id);
    return 'denied';
  end if;
  if not app.fresh_check(2) then raise exception 'Confirm with Face ID or fingerprint first.' using errcode = '42501'; end if;
  if p_pick is distinct from r.code then
    update app.phone_approvals set status = 'wrong', decided_at = now(), phone_session = sid where id = p_id;
    perform audit.write('app.phone_approvals', p_id::text, 'wrong_number', null, jsonb_build_object('label', r.label));
    return 'wrong';
  end if;
  update app.phone_approvals set status = 'approved', decided_at = now(), phone_session = sid where id = p_id;
  perform audit.write('app.phone_approvals', p_id::text, 'approved', null, jsonb_build_object('label', r.label));
  return 'approved';
end $$;

revoke all on function public.step_ok(), public.approval_request(text), public.approval_status(uuid), public.approval_pending(), public.approval_decide(uuid, int, boolean) from public, anon;
grant execute on function public.step_ok(), public.approval_request(text), public.approval_status(uuid), public.approval_pending(), public.approval_decide(uuid, int, boolean) to authenticated;
