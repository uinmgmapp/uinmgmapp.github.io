-- Starting a BCP alert or drill asks for a fresh check every time (user 2026-12-27): a passkey (Face ID or fingerprint) or the
-- authenticator code, done in the last 5 minutes. The sign-in alone is not enough.
create or replace function app.fresh_check(p_minutes int) returns boolean language sql stable set search_path = '' as $$
  select exists (select 1 from jsonb_array_elements(coalesce((select auth.jwt()) -> 'amr', '[]'::jsonb)) a
                 where a ->> 'method' in ('passkey', 'totp', 'webauthn')
                   and coalesce((a ->> 'timestamp')::bigint, 0) >= extract(epoch from now())::bigint - p_minutes * 60);
$$;
create or replace function app.need_fresh_check() returns void language plpgsql stable set search_path = '' as $$
begin
  if not app.fresh_check(5) then raise exception 'Confirm it is you first (Face ID, fingerprint or the authenticator code).' using errcode = '42501'; end if;
end $$;

-- bcp_activate: the fresh check takes the place of the once-per-sign-in check
do $m$
declare src text := pg_get_functiondef('public.bcp_activate(jsonb)'::regprocedure);
begin
  if position('app.need_fresh_check()' in src) > 0 then return; end if;
  execute replace(src, 'perform app.need_mfa();', 'perform app.need_fresh_check();');
end $m$;

-- Admin > Field app: what the "Welcome back" page shows (employee ID by default, or the full name)
insert into app.settings (key, value) values ('field.lock_shows', '"employee_no"') on conflict (key) do nothing;
create or replace function public.admin_save_setting(p_key text, p_value jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin();
begin
  if p_key = 'field.relock_minutes' then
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
  return public.field_settings();
end $$;
