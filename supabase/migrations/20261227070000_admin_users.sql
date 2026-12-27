-- Admin manages platform users (accounts and access); HR keeps the employee record.
-- 2026-12-27 user: Employees in Admin becomes "Users Management", copy eGRC's User & access and Organisation profile,
-- move "Send to eGRC" to HR > Settings.

-- HR > Settings now shows the eGRC send status, so HR (and Admins) can read the queue count.
create or replace function public.admin_egrc_event_status() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform app.need_hr();
  return (select jsonb_build_object(
    'waiting', count(*) filter (where sent_at is null),
    'sent_today', count(*) filter (where sent_at > now() - interval '1 day'),
    'oldest_waiting', min(occurred_at) filter (where sent_at is null)) from outbox.events);
end $$;

-- One row per person with a platform account, an invitation or any access: what Admin needs to manage the user.
create or replace function public.admin_users() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', e.id, 'name', e.full_name, 'email', e.email, 'employee_no', e.employee_no, 'status', e.status, 'left_on', e.left_on,
      'unit', (select u.code from people.units u where u.id = e.unit_id),
      'account', e.user_id is not null,
      'signed_up', u.email_confirmed_at is not null or u.last_sign_in_at is not null,
      'invited_at', u.invited_at, 'last_sign_in', u.last_sign_in_at,
      'code', exists (select 1 from auth.mfa_factors f where f.user_id = e.user_id and f.factor_type = 'totp' and f.status = 'verified'),
      'passkeys', (select count(*) from auth.webauthn_credentials w where w.user_id = e.user_id),
      'computer_seen', (select max(d.last_seen) from app.devices d where d.employee_id = e.id and d.kind = 'web' and d.ended_at is null),
      'phone_seen', (select max(d.last_seen) from app.devices d where d.employee_id = e.id and d.kind = 'field' and d.ended_at is null and d.activated))
    order by e.full_name)
    from people.employees e left join auth.users u on u.id = e.user_id), '[]'::jsonb);
end $$;
revoke all on function public.admin_users() from public, anon;
grant execute on function public.admin_users() to authenticated;

-- Organisation profile (copied from eGRC Administration > Organisation > Profile).
create or replace function public.org_profile() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when app.me() is null then '{}'::jsonb
    else coalesce((select s.value from app.settings s where s.key = 'org.profile'), '{}'::jsonb) end;
$$;
revoke all on function public.org_profile() from public, anon;
grant execute on function public.org_profile() to authenticated;

create or replace function public.admin_org_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); old jsonb; v jsonb;
begin
  if coalesce(trim(p ->> 'name'), '') = '' then raise exception 'Organisation name is required.'; end if;
  if coalesce(p ->> 'lang', 'en') not in ('en', 'th') then raise exception 'Choose English or Thai.'; end if;
  select jsonb_object_agg(k, nullif(trim(p ->> k), '')) into v
    from unnest(array['name', 'legal_name', 'reg_no', 'website', 'address', 'email', 'phone', 'lang']) k;
  select s.value into old from app.settings s where s.key = 'org.profile';
  insert into app.settings (key, value, updated_by, updated_at) values ('org.profile', v, me, now())
    on conflict (key) do update set value = excluded.value, updated_by = excluded.updated_by, updated_at = now();
  perform audit.write('setting', 'org.profile', 'update', old, v);
  return v;
end $$;
revoke all on function public.admin_org_save(jsonb) from public, anon;
grant execute on function public.admin_org_save(jsonb) to authenticated;

-- Access review (copied from eGRC Users & access > Access review): an Admin confirms who has access, with a note.
create or replace function public.admin_access_reviews() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return coalesce((select s.value from app.settings s where s.key = 'admin.access_reviews'), '[]'::jsonb);
end $$;
revoke all on function public.admin_access_reviews() from public, anon;
grant execute on function public.admin_access_reviews() to authenticated;

create or replace function public.admin_access_review_done(p_note text, p_people int, p_changes int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); hist jsonb; row jsonb;
begin
  row := jsonb_build_object('date', now(), 'by', me,
    'by_name', (select e.full_name from people.employees e where e.id = me),
    'people', greatest(coalesce(p_people, 0), 0), 'changes', greatest(coalesce(p_changes, 0), 0), 'note', nullif(trim(coalesce(p_note, '')), ''));
  select s.value into hist from app.settings s where s.key = 'admin.access_reviews';
  hist := coalesce(hist, '[]'::jsonb) || jsonb_build_array(row);
  insert into app.settings (key, value, updated_by, updated_at) values ('admin.access_reviews', hist, me, now())
    on conflict (key) do update set value = excluded.value, updated_by = excluded.updated_by, updated_at = now();
  perform audit.write('access_review', to_char(now(), 'YYYY-MM-DD'), 'done', null, row);
  return row;
end $$;
revoke all on function public.admin_access_review_done(text, int, int) from public, anon;
grant execute on function public.admin_access_review_done(text, int, int) to authenticated;
