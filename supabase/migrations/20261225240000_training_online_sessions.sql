-- Training: online sessions. A session can be on site, online or both, with a meeting link. Besides the QR, the trainer's
-- screen shows a 6-digit code that changes every minute; people type it in on a computer or phone to check in.
-- Five wrong codes in 10 minutes pause typed check-in for that person on that session.
alter table trn.sessions
  add column mode text not null default 'onsite' check (mode in ('onsite', 'online', 'hybrid')),
  add column meeting_link text check (meeting_link is null or meeting_link ~* '^https://');
grant select (mode, meeting_link) on trn.sessions to authenticated;

create table trn.pin_fails (
  id          uuid primary key default gen_random_uuid(),
  session_id  uuid not null references trn.sessions(id) on delete cascade,
  employee_id uuid not null references people.employees(id) on delete cascade,
  at          timestamptz not null default now()
);
create index on trn.pin_fails (session_id, employee_id, at);
alter table trn.pin_fails enable row level security;  -- no one reads it directly

create or replace view public.trn_sessions with (security_invoker = true) as
  select s.id, s.ref, s.course_id, s.starts_at, s.ends_at, s.place, s.site_id, s.trainer_id, s.trainer_name, s.capacity, s.status, s.note, s.closed_at, s.created_at,
    c.code course_code, c.title course_title, c.title_th course_title_th, c.pass_mark, st.name site_name,
    coalesce(app.person_name(s.trainer_id), s.trainer_name) trainer,
    (select count(*) from trn.session_people p where p.session_id = s.id)::int people_n,
    (select count(*) from trn.session_people p where p.session_id = s.id and p.checked_in_at is not null)::int checked_n,
    s.mode, s.meeting_link
  from trn.sessions s join trn.courses c on c.id = s.course_id left join ops.sites st on st.id = s.site_id;

-- 6 digits from the same per-session secret as the QR
create or replace function app.trn_session_pin(s trn.sessions, p_slot bigint) returns text
language sql immutable set search_path = '' as $$
  select lpad((('x' || left(encode(extensions.hmac('pin:' || s.id::text || ':' || p_slot::text, s.qr_secret, 'sha256'), 'hex'), 8))::bit(32)::bigint % 1000000)::text, 6, '0');
$$;
revoke execute on function app.trn_session_pin(trn.sessions, bigint) from public, anon, authenticated;

-- What the trainer's screen shows: the QR text and the typed code, both for this minute
create or replace function public.trn_session_codes(p_session uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(array['admin', 'trainer']); s trn.sessions; slot bigint := floor(extract(epoch from now()) / 60);
begin
  select * into s from trn.sessions where id = p_session;
  if s.id is null or s.status <> 'planned' then raise exception 'This session is not open for check-in.'; end if;
  return jsonb_build_object('qr', 'TRN:' || s.id::text || ':' || slot || ':' || app.trn_session_sig(s, slot), 'pin', app.trn_session_pin(s, slot),
    'seconds_left', 60 - floor(extract(epoch from now()))::bigint % 60);
end $$;

-- Check in by typing the code from the trainer's screen (accepted for this minute and the 3 before)
create or replace function public.trn_check_in_pin(p_session uuid, p_pin text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); s trn.sessions; slot bigint := floor(extract(epoch from now()) / 60); ok boolean := false; sp trn.session_people; k int;
begin
  if me is null then raise exception 'Sign in first.'; end if;
  select * into s from trn.sessions where id = p_session;
  if s.id is null or s.status <> 'planned' then raise exception 'This session is not open for check-in.'; end if;
  if now() < s.starts_at - interval '30 minutes' or now() > s.ends_at then raise exception 'Check-in is open from 30 minutes before the session until it ends.'; end if;
  if (select count(*) from trn.pin_fails where session_id = s.id and employee_id = me and at > now() - interval '10 minutes') >= 5 then
    raise exception 'Too many wrong codes. Wait 10 minutes, or ask the trainer to tick you present.'; end if;
  for k in 0..3 loop
    if app.trn_session_pin(s, slot - k) = regexp_replace(coalesce(p_pin, ''), '\D', '', 'g') then ok := true; end if;
  end loop;
  if not ok then
    insert into trn.pin_fails (session_id, employee_id) values (s.id, me);
    return jsonb_build_object('ok', false);
  end if;
  select * into sp from trn.session_people where session_id = s.id and employee_id = me;
  if sp.session_id is null then
    if s.capacity is not null and (select count(*) from trn.session_people where session_id = s.id) >= s.capacity then raise exception 'The session is full. Ask the trainer.'; end if;
    insert into trn.session_people (session_id, employee_id, invited, checked_in_at, check_in_how, added_by) values (s.id, me, false, now(), 'code', me) returning * into sp;
  elsif sp.checked_in_at is null then
    update trn.session_people set checked_in_at = now(), check_in_how = 'code' where session_id = s.id and employee_id = me returning * into sp;
  end if;
  return jsonb_build_object('ok', true, 'session', s.ref, 'checked_in_at', sp.checked_in_at);
end $$;

alter table trn.session_people drop constraint if exists session_people_check_in_how_check;
alter table trn.session_people add constraint session_people_check_in_how_check check (check_in_how in ('qr', 'trainer', 'code'));

-- session save takes the mode and link
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.trn_session_save(jsonb)'::regprocedure);
  d := replace(d, $x$if (p->>'ends_at')::timestamptz <= (p->>'starts_at')::timestamptz then raise exception 'The session must end after it starts.'; end if;$x$,
    $x$if (p->>'ends_at')::timestamptz <= (p->>'starts_at')::timestamptz then raise exception 'The session must end after it starts.'; end if;
  if coalesce(p->>'mode', 'onsite') not in ('onsite', 'online', 'hybrid') then raise exception 'Choose where the session happens.'; end if;
  if nullif(trim(p->>'meeting_link'), '') is not null and trim(p->>'meeting_link') !~* '^https://' then raise exception 'The meeting link must start with https://'; end if;
  if coalesce(p->>'mode', 'onsite') <> 'onsite' and nullif(trim(p->>'meeting_link'), '') is null then raise exception 'Give the meeting link for an online session.'; end if;$x$);
  d := replace(d, $x$insert into trn.sessions (course_id, starts_at, ends_at, place, site_id, trainer_id, trainer_name, capacity, note, created_by)$x$,
    $x$insert into trn.sessions (course_id, starts_at, ends_at, place, site_id, trainer_id, trainer_name, capacity, note, mode, meeting_link, created_by)$x$);
  d := replace(d, $x$nullif(p->>'capacity', '')::int, nullif(trim(p->>'note'), ''), me) returning * into s;$x$,
    $x$nullif(p->>'capacity', '')::int, nullif(trim(p->>'note'), ''), coalesce(nullif(p->>'mode', ''), 'onsite'), nullif(trim(p->>'meeting_link'), ''), me) returning * into s;$x$);
  d := replace(d, $x$capacity = nullif(p->>'capacity', '')::int, note = nullif(trim(p->>'note'), '')
     where id = sid$x$, $x$capacity = nullif(p->>'capacity', '')::int, note = nullif(trim(p->>'note'), ''),
      mode = coalesce(nullif(p->>'mode', ''), 'onsite'), meeting_link = nullif(trim(p->>'meeting_link'), '')
     where id = sid$x$);
  if position('meeting_link = nullif' in d) = 0 or position('mode, meeting_link, created_by' in d) = 0 or position('Give the meeting link' in d) = 0 then raise exception 'trn_session_save not changed'; end if;
  execute d;
  d := pg_get_functiondef('app.clear_groups()'::regprocedure);
  d := replace(d, $x$array['trn.attempts', 'trn.session_people', 'trn.sessions',$x$, $x$array['trn.attempts', 'trn.pin_fails', 'trn.session_people', 'trn.sessions',$x$);
  if position('trn.pin_fails' in d) = 0 then raise exception 'clear_groups not changed'; end if;
  execute d;
  d := pg_get_functiondef('app.clear_order()'::regprocedure);
  d := replace(d, $x$'trn.attempts', 'trn.session_people',$x$, $x$'trn.attempts', 'trn.pin_fails', 'trn.session_people',$x$);
  if position('trn.pin_fails' in d) = 0 then raise exception 'clear_order not changed'; end if;
  execute d;
end $do$;

revoke execute on function public.trn_session_codes(uuid), public.trn_check_in_pin(uuid, text) from public, anon;
grant execute on function public.trn_session_codes(uuid), public.trn_check_in_pin(uuid, text) to authenticated;
