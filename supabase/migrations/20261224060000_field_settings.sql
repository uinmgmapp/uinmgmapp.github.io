-- Field app settings, kept here and edited on the Admin page (Field app tab).
--   field.relock_minutes: ask for Face ID, fingerprint or password again after
--   the app has been away this many minutes (0 = never). Default 5.
create table app.settings (
  key        text primary key check (key ~ '^[a-z_.]+$'),
  value      jsonb not null,
  updated_by uuid references people.employees(id) on delete set null,
  updated_at timestamptz not null default now()
);
alter table app.settings enable row level security;
revoke all on app.settings from anon, authenticated;
insert into app.settings (key, value) values ('field.relock_minutes', '5');
create trigger track after insert or update or delete on app.settings for each row execute function audit.track();

create or replace function public.field_settings() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when app.me() is null then '{}'::jsonb else
    coalesce((select jsonb_object_agg(s.key, s.value) from app.settings s where s.key like 'field.%'), '{}'::jsonb) end;
$$;

create or replace function public.admin_save_setting(p_key text, p_value jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin();
begin
  if p_key = 'field.relock_minutes' then
    if jsonb_typeof(p_value) <> 'number' or (p_value::text)::numeric not between 0 and 1440 or (p_value::text)::numeric % 1 <> 0 then
      raise exception 'Enter whole minutes from 0 to 1440 (0 turns it off).';
    end if;
  else
    raise exception 'Unknown setting.';
  end if;
  insert into app.settings (key, value, updated_by) values (p_key, p_value, me)
  on conflict (key) do update set value = excluded.value, updated_by = me, updated_at = now();
  return public.field_settings();
end $$;

revoke execute on function public.field_settings(), public.admin_save_setting(text, jsonb) from public, anon;
grant execute on function public.field_settings(), public.admin_save_setting(text, jsonb) to authenticated;
