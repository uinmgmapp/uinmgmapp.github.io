-- Training part 2: licences and certificates. Each one has an issue date, an optional expiry date and the scanned file.
-- The Training Team adds them (checked at once) or a person adds their own (waits for the Training Team to check).
-- Renewing makes a new record and marks the old one replaced. No licence or ID numbers are kept, only the file.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('trn-licences', 'trn-licences', false, 10485760, array['application/pdf', 'image/png', 'image/jpeg'])
on conflict (id) do nothing;

create table trn.licences (
  id           uuid primary key default gen_random_uuid(),
  employee_id  uuid not null references people.employees(id) on delete cascade,
  name         text not null,
  name_th      text,
  issuer       text,
  issued_on    date,
  expires_on   date,
  file_path    text check (file_path ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(pdf|png|jpg)$'),
  course_id    uuid references trn.courses(id) on delete set null,
  status       text not null default 'to_check' check (status in ('to_check', 'verified', 'rejected', 'replaced', 'removed')),
  renews_id    uuid references trn.licences(id) on delete set null,
  note         text,
  check_note   text,
  checked_by   uuid references people.employees(id),
  checked_at   timestamptz,
  created_by   uuid not null references people.employees(id),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  check (expires_on is null or issued_on is null or expires_on >= issued_on)
);
create index on trn.licences (employee_id, status);
create index on trn.licences (expires_on) where status = 'verified';
create trigger touch before update on trn.licences for each row execute function app.touch();
create trigger track after insert or update or delete on trn.licences for each row execute function audit.track();

-- Training Team, HR, the person and their supervisor can see a person's licences
create or replace function app.trn_sees_lic(p_emp uuid) returns boolean
language sql stable security definer set search_path = '' as $$ select app.trn_sees(p_emp) or app.has_access('hr'); $$;
alter table trn.licences enable row level security;
create policy read_licences on trn.licences for select to authenticated using (app.trn_sees_lic(employee_id));
grant select on trn.licences to authenticated;

-- Files sit in a folder named after the person
create policy trn_lic_read on storage.objects for select to authenticated using (
  bucket_id = 'trn-licences' and app.trn_sees_lic(((storage.foldername(name))[1])::uuid));
create policy trn_lic_insert on storage.objects for insert to authenticated with check (
  bucket_id = 'trn-licences' and ((storage.foldername(name))[1] = (select app.me())::text or (select app.trn_role()) in ('admin', 'trainer')));

create or replace function app.trn_lic_defaults() returns jsonb language sql immutable set search_path = '' as $$ select '{"remind_days": 60}'::jsonb $$;
create or replace function public.trn_settings() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when app.me() is null then null else app.trn_lic_defaults() || coalesce((select s.value from app.settings s where s.key = 'trn.licence'), '{}'::jsonb) end;
$$;
create or replace function public.trn_settings_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(); v jsonb; dd int := nullif(p->>'remind_days', '')::int;
begin
  if dd is null or dd not between 1 and 365 then raise exception 'Give a number of days from 1 to 365.'; end if;
  v := jsonb_build_object('remind_days', dd);
  insert into app.settings (key, value, updated_by) values ('trn.licence', v, me)
    on conflict (key) do update set value = excluded.value, updated_by = excluded.updated_by, updated_at = now();
  perform audit.write('app.settings', 'trn.licence', 'update', null, v);
  return v;
end $$;

create view public.trn_licences with (security_invoker = true) as
  select l.*,
    case when l.status <> 'verified' then l.status
         when l.expires_on is null then 'valid'
         when l.expires_on < (now() at time zone 'Asia/Bangkok')::date then 'expired'
         when l.expires_on <= (now() at time zone 'Asia/Bangkok')::date + coalesce((select (s.value->>'remind_days')::int from app.settings s where s.key = 'trn.licence'), 60) then 'expiring'
         else 'valid' end live_status,
    e.employee_no, e.full_name, e.full_name_th, e.position, e.unit_id, u.name unit_name, e.supervisor_id, e.status employee_status,
    c.code course_code, app.person_name(l.checked_by) checked_by_name, app.person_name(l.created_by) created_by_name
  from trn.licences l join people.employees e on e.id = l.employee_id left join people.units u on u.id = e.unit_id left join trn.courses c on c.id = l.course_id;
grant select on public.trn_licences to authenticated;

-- Add or change a licence. The Training Team's entries are checked at once; a person's own entry waits for a check.
create or replace function public.trn_licence_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); team boolean := coalesce(app.trn_role() in ('admin', 'trainer'), false); l trn.licences; lid uuid := nullif(p->>'id', '')::uuid;
  emp uuid := coalesce(nullif(p->>'employee_id', '')::uuid, me); old trn.licences; path text := nullif(p->>'file_path', '');
begin
  if me is null then raise exception 'Sign in first.'; end if;
  if team then perform app.need_mfa(); end if;
  if not team and emp <> me then raise exception 'You can only add your own licences.' using errcode = '42501'; end if;
  if coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the licence or certificate a name.'; end if;
  if nullif(p->>'issued_on', '')::date > (now() at time zone 'Asia/Bangkok')::date then raise exception 'The issue date is in the future.'; end if;
  if nullif(p->>'expires_on', '')::date < nullif(p->>'issued_on', '')::date then raise exception 'The expiry date is before the issue date.'; end if;
  if path is not null and path !~ ('^' || emp::text || '/') then raise exception 'The file could not be used.'; end if;
  if lid is null then
    if path is null and not team then raise exception 'Attach the scanned licence or certificate.'; end if;
    if nullif(p->>'renews_id', '') is not null then
      select * into old from trn.licences where id = (p->>'renews_id')::uuid;
      if old.id is null or old.employee_id <> emp or old.status not in ('verified', 'to_check') then raise exception 'The licence being renewed was not found.'; end if;
    end if;
    insert into trn.licences (employee_id, name, name_th, issuer, issued_on, expires_on, file_path, course_id, status, renews_id, note, checked_by, checked_at, created_by)
    values (emp, trim(p->>'name'), nullif(trim(p->>'name_th'), ''), nullif(trim(p->>'issuer'), ''), nullif(p->>'issued_on', '')::date, nullif(p->>'expires_on', '')::date,
      path, nullif(p->>'course_id', '')::uuid, case when team then 'verified' else 'to_check' end, old.id, nullif(trim(p->>'note'), ''),
      case when team then me end, case when team then now() end, me)
    returning * into l;
    if team and old.id is not null then update trn.licences set status = 'replaced' where id = old.id; end if;
  else
    select * into l from trn.licences where id = lid for update;
    if l.id is null then raise exception 'Not found.'; end if;
    if not team and not (l.employee_id = me and l.status in ('to_check', 'rejected')) then raise exception 'The Training Team has checked this one. Ask them to change it.' using errcode = '42501'; end if;
    if path is not null and path !~ ('^' || l.employee_id::text || '/') then raise exception 'The file could not be used.'; end if;
    update trn.licences set name = trim(p->>'name'), name_th = nullif(trim(p->>'name_th'), ''), issuer = nullif(trim(p->>'issuer'), ''),
      issued_on = nullif(p->>'issued_on', '')::date, expires_on = nullif(p->>'expires_on', '')::date, file_path = coalesce(path, file_path),
      course_id = nullif(p->>'course_id', '')::uuid, note = nullif(trim(p->>'note'), ''),
      status = case when not team and status = 'rejected' then 'to_check' else status end
     where id = lid returning * into l;
  end if;
  return to_jsonb(l);
end $$;

-- The Training Team checks a licence a person added: accept it (it replaces the one it renews) or turn it down with a reason
create or replace function public.trn_licence_check(p_id uuid, p_ok boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(array['admin', 'trainer']); l trn.licences;
begin
  select * into l from trn.licences where id = p_id for update;
  if l.id is null or l.status <> 'to_check' then raise exception 'Only licences waiting for a check can be checked.'; end if;
  if l.employee_id = me then raise exception 'Someone else in the Training Team needs to check your own licence.' using errcode = '42501'; end if;
  if not p_ok and coalesce(trim(p_note), '') = '' then raise exception 'Say why it is turned down.'; end if;
  if p_ok and l.file_path is null then raise exception 'There is no file to check.'; end if;
  update trn.licences set status = case when p_ok then 'verified' else 'rejected' end, check_note = nullif(trim(p_note), ''), checked_by = me, checked_at = now()
   where id = p_id returning * into l;
  if p_ok and l.renews_id is not null then update trn.licences set status = 'replaced' where id = l.renews_id and status = 'verified'; end if;
  return to_jsonb(l);
end $$;

-- Take a licence off a record: the person can withdraw one still waiting; the Training Team can remove any, with a reason
create or replace function public.trn_licence_remove(p_id uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); team boolean := coalesce(app.trn_role() = 'admin', false); l trn.licences;
begin
  select * into l from trn.licences where id = p_id for update;
  if l.id is null or l.status in ('removed', 'replaced') then raise exception 'Not found.'; end if;
  if team then perform app.need_mfa();
    if coalesce(trim(p_note), '') = '' then raise exception 'Say why.'; end if;
  elsif not (l.employee_id = me and l.status in ('to_check', 'rejected')) then raise exception 'Ask the Training Team to remove this one.' using errcode = '42501'; end if;
  update trn.licences set status = 'removed', check_note = coalesce(nullif(trim(p_note), ''), check_note), checked_by = me, checked_at = now() where id = p_id returning * into l;
  return to_jsonb(l);
end $$;

revoke execute on function app.trn_sees_lic(uuid) from public, anon;
grant execute on function app.trn_sees_lic(uuid) to authenticated;
revoke execute on function public.trn_settings(), public.trn_settings_save(jsonb), public.trn_licence_save(jsonb), public.trn_licence_check(uuid, boolean, text), public.trn_licence_remove(uuid, text) from public, anon;
grant execute on function public.trn_settings(), public.trn_settings_save(jsonb), public.trn_licence_save(jsonb), public.trn_licence_check(uuid, boolean, text), public.trn_licence_remove(uuid, text) to authenticated;

do $do$
declare d text;
begin
  d := pg_get_functiondef('app.clear_groups()'::regprocedure);
  d := replace(d, $x$'{}', false, 22),$x$, $x$'{}', false, 22),
  ('licences', 'Training', 'Licences and certificates (files stay in storage)', 'ใบอนุญาตและใบรับรอง (ไฟล์ยังอยู่ในที่เก็บ)', array['trn.licences'], '{}', false, 24),$x$);
  if position('trn.licences' in d) = 0 then raise exception 'clear_groups not changed'; end if;
  execute d;
  d := pg_get_functiondef('app.clear_order()'::regprocedure);
  d := replace(d, $x$'trn.assignments', 'trn.rules', 'trn.courses',$x$, $x$'trn.licences', 'trn.assignments', 'trn.rules', 'trn.courses',$x$);
  if position('trn.licences' in d) = 0 then raise exception 'clear_order not changed'; end if;
  execute d;
end $do$;

-- The view reads the reminder days through a function, because staff cannot read app.settings directly
create or replace function app.trn_remind_days() returns int
language sql stable security definer set search_path = '' as $$
  select coalesce((select (s.value->>'remind_days')::int from app.settings s where s.key = 'trn.licence'), 60);
$$;
revoke execute on function app.trn_remind_days() from public, anon;
grant execute on function app.trn_remind_days() to authenticated;
create or replace view public.trn_licences with (security_invoker = true) as
  select l.*,
    case when l.status <> 'verified' then l.status
         when l.expires_on is null then 'valid'
         when l.expires_on < (now() at time zone 'Asia/Bangkok')::date then 'expired'
         when l.expires_on <= (now() at time zone 'Asia/Bangkok')::date + app.trn_remind_days() then 'expiring'
         else 'valid' end live_status,
    e.employee_no, e.full_name, e.full_name_th, e.position, e.unit_id, u.name unit_name, e.supervisor_id, e.status employee_status,
    c.code course_code, app.person_name(l.checked_by) checked_by_name, app.person_name(l.created_by) created_by_name
  from trn.licences l join people.employees e on e.id = l.employee_id left join people.units u on u.id = e.unit_id left join trn.courses c on c.id = l.course_id;

-- A Training Team member's own licence also waits for someone else in the team to check it
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.trn_licence_save(jsonb)'::regprocedure);
  d := replace(d, $x$case when team then 'verified' else 'to_check' end, old.id, nullif(trim(p->>'note'), ''),
      case when team then me end, case when team then now() end, me)$x$,
    $x$case when team and emp <> me then 'verified' else 'to_check' end, old.id, nullif(trim(p->>'note'), ''),
      case when team and emp <> me then me end, case when team and emp <> me then now() end, me)$x$);
  d := replace(d, $x$if team and old.id is not null then update trn.licences$x$, $x$if team and emp <> me and old.id is not null then update trn.licences$x$);
  d := replace(d, $x$if path is null and not team then raise exception$x$, $x$if path is null and not (team and emp <> me) then raise exception$x$);
  if position('emp <> me then ''verified''' in d) = 0 or position('team and emp <> me and old.id' in d) = 0 then raise exception 'trn_licence_save not changed'; end if;
  execute d;
end $do$;
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.trn_licence_save(jsonb)'::regprocedure);
  d := replace(d, $x$if not team and not (l.employee_id = me and l.status in ('to_check', 'rejected'))$x$,
    $x$if (not team or l.employee_id = me) and not (l.employee_id = me and l.status in ('to_check', 'rejected'))$x$);
  if position('(not team or l.employee_id = me)' in d) = 0 then raise exception 'trn_licence_save not changed'; end if;
  execute d;
end $do$;
