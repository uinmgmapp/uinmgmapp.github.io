-- Expired licences (still on, end date passed) show greyed out; turned-off or never-bought apps stay hidden.
create or replace function app.expired_apps() returns text[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(l.app order by l.app), '{}') from app.licences l
  where l.active and l.ends_on is not null and l.ends_on < (now() at time zone 'Asia/Bangkok')::date;
$$;
create or replace function public.app_licence_state(p_app text) returns text
language sql stable security definer set search_path = '' as $$
  select case when p_app = any(app.licensed_apps()) then 'ok' when p_app = any(app.expired_apps()) then 'expired' else 'none' end
  where auth.uid() is not null;
$$;
do $w$
declare def text := pg_get_functiondef('public.whoami()'::regprocedure);
  a text := $a$'apps', to_jsonb(app.licensed_apps()));$a$;
  b text := $a$'apps', to_jsonb(app.licensed_apps()),
    'apps_expired', to_jsonb(app.expired_apps()));$a$;
begin
  if position('expired_apps' in def) > 0 then return; end if;
  if position(a in def) = 0 then raise exception 'whoami changed'; end if;
  execute replace(def, a, b);
end $w$;
revoke all on function app.expired_apps(), public.app_licence_state(text) from public, anon;
grant execute on function public.app_licence_state(text) to authenticated;
