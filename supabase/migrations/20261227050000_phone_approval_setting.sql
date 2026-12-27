-- Admin > Devices: "Approve on my phone" can be turned off (user 2026-12-27). On by default; the authenticator code works either way.
-- While it is off, no new requests can be made and earlier phone approvals stop counting.
create or replace function app.phone_approval_on() returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(((select value from app.settings where key = 'devices.policy') ->> 'phone_approval')::boolean, true);
$$;

create or replace function public.device_policy_save(p jsonb) returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); v jsonb;
begin
  v := jsonb_build_object('one_web', coalesce((p->>'one_web')::boolean, true), 'one_field', coalesce((p->>'one_field')::boolean, true),
                          'one_total', coalesce((p->>'one_total')::boolean, false), 'field_activation', coalesce((p->>'field_activation')::boolean, true),
                          'phone_approval', coalesce((p->>'phone_approval')::boolean, true));
  insert into app.settings (key, value, updated_by) values ('devices.policy', v, me)
  on conflict (key) do update set value = excluded.value, updated_by = me, updated_at = now();
  return v;
end $$;

create or replace function app.aal2() returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select auth.jwt()) ->> 'aal', '') = 'aal2'
      or exists (select 1 from jsonb_array_elements(coalesce((select auth.jwt()) -> 'amr', '[]'::jsonb)) a where a ->> 'method' = 'passkey')
      or (app.phone_approval_on() and exists (select 1 from app.phone_approvals p where p.session_id = app.session_id() and p.user_id = auth.uid() and p.status = 'approved'));
$$;
create or replace function app.fresh_check(p_minutes int) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from jsonb_array_elements(coalesce((select auth.jwt()) -> 'amr', '[]'::jsonb)) a
                 where a ->> 'method' in ('passkey', 'totp', 'webauthn')
                   and coalesce((a ->> 'timestamp')::bigint, 0) >= extract(epoch from now())::bigint - p_minutes * 60)
      or (app.phone_approval_on() and exists (select 1 from app.phone_approvals p where p.session_id = app.session_id() and p.user_id = auth.uid()
                   and p.status = 'approved' and p.decided_at >= now() - make_interval(mins => p_minutes)));
$$;

do $m$
declare src text := pg_get_functiondef('public.approval_request(text)'::regprocedure);
begin
  if position('phone_approval_on' in src) > 0 then return; end if;
  execute replace(src, $a$  if me is null or sid is null then raise exception 'Not signed in.' using errcode = '42501'; end if;$a$,
    $b$  if me is null or sid is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if not app.phone_approval_on() then raise exception 'Approving on your phone is turned off. Use the authenticator code.'; end if;$b$);
end $m$;
