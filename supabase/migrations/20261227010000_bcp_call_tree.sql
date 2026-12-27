-- BCP call tree: an alert goes to staff phones, each person answers (safe / need help / not affected) and the time is kept;
-- leaders see their team and phone those who have not answered. Who can start one: an Admin or a BCP coordinator HR names.
-- A real alert goes out at once; a second coordinator or Admin confirms it within 10 minutes, or it is marked unconfirmed.
-- The tree follows HR's reporting lines; HR can set a different BCP leader and a backup for anyone.
create schema if not exists bcp;
revoke all on schema bcp from public, anon;

create table bcp.coordinators (
  employee_id uuid primary key references people.employees(id) on delete cascade,
  added_by uuid references people.employees(id) on delete set null,
  added_at timestamptz not null default now()
);
create table bcp.leaders (
  employee_id uuid primary key references people.employees(id) on delete cascade,
  leader_id uuid references people.employees(id) on delete set null,
  backup_id uuid references people.employees(id) on delete set null,
  updated_by uuid references people.employees(id) on delete set null,
  updated_at timestamptz not null default now(),
  check (leader_id is distinct from employee_id and backup_id is distinct from employee_id)
);
-- a personal mobile the person chose to give for emergencies (used only during an alert or drill)
create table bcp.contacts (
  employee_id uuid primary key references people.employees(id) on delete cascade,
  mobile text not null check (mobile ~ '^[0-9+ -]{6,20}$'),
  consent_at timestamptz not null default now()
);
-- phones that agreed to get notifications (web push)
create table app.push_subs (
  id uuid primary key default gen_random_uuid(),
  employee_id uuid not null references people.employees(id) on delete cascade,
  endpoint text not null unique check (endpoint ~ '^https://'),
  p256dh text not null, auth text not null, ua text,
  created_at timestamptz not null default now(), last_ok_at timestamptz, fails int not null default 0
);
create index push_subs_emp on app.push_subs (employee_id);

create sequence bcp.event_no;
create table bcp.events (
  id uuid primary key default gen_random_uuid(),
  ref text not null default ('BCP-' || lpad(nextval('bcp.event_no')::text, 4, '0')),
  drill boolean not null default false,
  scenario text not null check (scenario in ('fire', 'flood', 'power', 'it', 'security', 'health', 'weather', 'other')),
  message text not null check (length(message) between 3 and 500),
  sites uuid[] not null default '{}', units uuid[] not null default '{}',
  status text not null default 'active' check (status in ('active', 'closed')),
  started_by uuid references people.employees(id) on delete set null, started_at timestamptz not null default now(),
  confirmed_by uuid references people.employees(id) on delete set null, confirmed_at timestamptz,
  unconfirmed boolean not null default false,
  leader_step_at timestamptz, up_step_at timestamptz,
  closed_by uuid references people.employees(id) on delete set null, closed_at timestamptz, close_note text,
  summary jsonb
);
create table bcp.recipients (
  event_id uuid not null references bcp.events(id) on delete cascade,
  employee_id uuid not null references people.employees(id) on delete cascade,
  leader_id uuid references people.employees(id) on delete set null,
  backup_id uuid references people.employees(id) on delete set null,
  answer text check (answer in ('safe', 'help', 'na')),
  answered_at timestamptz, device_time timestamptz, note text, lat double precision, lng double precision,
  call_result text check (call_result in ('safe', 'help', 'no_answer')),
  called_by uuid references people.employees(id) on delete set null, called_at timestamptz,
  pushed boolean not null default false,
  primary key (event_id, employee_id)
);
create index bcp_rec_leader on bcp.recipients (leader_id);
create trigger track after insert or update or delete on bcp.events for each row execute function audit.track();
alter table bcp.coordinators enable row level security; alter table bcp.leaders enable row level security; alter table bcp.contacts enable row level security;
alter table bcp.events enable row level security; alter table bcp.recipients enable row level security; alter table app.push_subs enable row level security;

-- ---------- helpers ----------
create or replace function app.bcp_coord() returns boolean language sql stable security definer set search_path = '' as $$
  select app.is_admin() or exists (select 1 from bcp.coordinators c where c.employee_id = app.me());
$$;
create or replace function app.bcp_leader_of(p_emp uuid) returns uuid language sql stable security definer set search_path = '' as $$
  select coalesce((select l.leader_id from bcp.leaders l where l.employee_id = p_emp), (select e.supervisor_id from people.employees e where e.id = p_emp));
$$;
create or replace function app.bcp_backup_of(p_emp uuid) returns uuid language sql stable security definer set search_path = '' as $$
  select l.backup_id from bcp.leaders l where l.employee_id = p_emp;
$$;
-- the people I lead in the call tree (direct reports, or BCP overrides naming me as leader or backup)
create or replace function app.bcp_my_team() returns setof uuid language sql stable security definer set search_path = '' as $$
  select e.id from people.employees e where e.status = 'active' and e.id <> app.me()
    and (app.bcp_leader_of(e.id) = app.me() or app.bcp_backup_of(e.id) = app.me());
$$;
create or replace function app.bcp_phone(p_emp uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('phone', e.phone, 'mobile', (select c.mobile from bcp.contacts c where c.employee_id = e.id)) from people.employees e where e.id = p_emp;
$$;

-- send phone notifications through the bcp-push function (signed with the shared secret)
create or replace function app.bcp_push(p_emps uuid[], p_title text, p_body text, p_url text, p_tag text) returns int
language plpgsql security definer set search_path = '' as $$
declare secret text; body text; subs jsonb; n int;
begin
  select s.decrypted_secret into secret from vault.decrypted_secrets s where s.name = 'bcp_push_secret';
  if secret is null then return 0; end if;
  select jsonb_agg(jsonb_build_object('id', p.id, 'endpoint', p.endpoint, 'p256dh', p.p256dh, 'auth', p.auth)), count(*)
    into subs, n from app.push_subs p where p.employee_id = any(p_emps) and p.fails < 5;
  if subs is null then return 0; end if;
  body := jsonb_build_object('ts', floor(extract(epoch from now()))::bigint, 'title', left(p_title, 80), 'body', left(p_body, 240), 'url', p_url, 'tag', p_tag, 'subs', subs)::text;
  perform net.http_post(url := 'https://gsibxpqwdtjjpnlimkvn.supabase.co/functions/v1/bcp-push',
    body := jsonb_build_object('p_body', body, 'p_sig', encode(extensions.hmac(body, secret, 'sha256'), 'hex')),
    headers := jsonb_build_object('Content-Type', 'application/json'), timeout_milliseconds := 20000);
  return n;
exception when others then return 0;
end $$;
-- the bcp-push function reports endpoints that are gone (phone unsubscribed) so they stop being tried
create or replace function public.bcp_push_result(p_body text, p_sig text) returns void language plpgsql security definer set search_path = '' as $$
declare secret text; j jsonb;
begin
  select s.decrypted_secret into secret from vault.decrypted_secrets s where s.name = 'bcp_push_secret';
  if secret is null or encode(extensions.hmac(p_body, secret, 'sha256'), 'hex') <> p_sig then raise exception 'Bad signature.' using errcode = '42501'; end if;
  j := p_body::jsonb;
  if (j ->> 'ts')::bigint < extract(epoch from now()) - 300 then raise exception 'Too old.'; end if;
  update app.push_subs set last_ok_at = now(), fails = 0 where id in (select (x #>> '{}')::uuid from jsonb_array_elements(j -> 'ok') x);
  update app.push_subs set fails = fails + 1 where id in (select (x #>> '{}')::uuid from jsonb_array_elements(j -> 'failed') x);
  delete from app.push_subs where id in (select (x #>> '{}')::uuid from jsonb_array_elements(j -> 'gone') x);
end $$;
grant execute on function public.bcp_push_result(text, text) to anon, authenticated;
-- the bcp-push function reads its keys here (service role only, never the browser)
create or replace function public.bcp_push_keys() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_object_agg(s.name, s.decrypted_secret) from vault.decrypted_secrets s where s.name in ('bcp_push_secret', 'vapid_public', 'vapid_private');
$$;
revoke all on function public.bcp_push_keys() from public, anon, authenticated;
grant execute on function public.bcp_push_keys() to service_role;

-- ---------- my phone, my mobile ----------
create or replace function public.bcp_push_save(p_endpoint text, p_p256dh text, p_auth text, p_ua text) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if p_endpoint !~ '^https://' or coalesce(p_p256dh, '') = '' or coalesce(p_auth, '') = '' then raise exception 'This phone did not give a notification address.'; end if;
  insert into app.push_subs (employee_id, endpoint, p256dh, auth, ua) values (me, p_endpoint, p_p256dh, p_auth, left(p_ua, 200))
  on conflict (endpoint) do update set employee_id = excluded.employee_id, p256dh = excluded.p256dh, auth = excluded.auth, ua = excluded.ua, fails = 0;
end $$;
create or replace function public.bcp_push_delete(p_endpoint text) returns void language sql security definer set search_path = '' as $$
  delete from app.push_subs where endpoint = p_endpoint and employee_id = app.me();
$$;
create or replace function public.bcp_contact_save(p_mobile text) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); m text := nullif(trim(p_mobile), '');
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if m is null then delete from bcp.contacts where employee_id = me; return; end if;
  if m !~ '^[0-9+ -]{6,20}$' then raise exception 'Write the number with digits only, like 081 234 5678.'; end if;
  insert into bcp.contacts (employee_id, mobile) values (me, m) on conflict (employee_id) do update set mobile = excluded.mobile, consent_at = now();
end $$;

-- ---------- alerts ----------
create or replace function app.bcp_units_down(p_units uuid[]) returns uuid[] language sql stable security definer set search_path = '' as $$
  with recursive t(id) as (select unnest(p_units) union select u.id from people.units u join t on u.parent_id = t.id)
  select coalesce(array_agg(distinct id), '{}') from t;
$$;

create or replace function public.bcp_activate(p jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); ev bcp.events; v_drill boolean := coalesce((p ->> 'drill')::boolean, false); v_sites uuid[]; v_units uuid[]; allu uuid[]; n int; label text;
begin
  perform app.need_mfa();
  if not app.bcp_coord() then raise exception 'Only an Admin or a BCP coordinator can start an alert.' using errcode = '42501'; end if;
  if exists (select 1 from bcp.events e where e.status = 'active' and e.drill = v_drill) then
    raise exception 'An % is already running. Close it first.', case when v_drill then 'emergency drill' else 'emergency alert' end; end if;
  select coalesce(array_agg(x::uuid), '{}') into v_sites from jsonb_array_elements_text(coalesce(p -> 'sites', '[]')) x;
  select coalesce(array_agg(x::uuid), '{}') into v_units from jsonb_array_elements_text(coalesce(p -> 'units', '[]')) x;
  allu := app.bcp_units_down(v_units);
  insert into bcp.events (drill, scenario, message, sites, units, started_by, confirmed_by, confirmed_at)
  values (v_drill, p ->> 'scenario', trim(p ->> 'message'), v_sites, v_units, me, case when v_drill then me end, case when v_drill then now() end) returning * into ev;
  insert into bcp.recipients (event_id, employee_id, leader_id, backup_id)
  select ev.id, e.id, app.bcp_leader_of(e.id), app.bcp_backup_of(e.id) from people.employees e
  where e.status = 'active' and (cardinality(v_sites) = 0 or e.site_id = any(v_sites)) and (cardinality(v_units) = 0 or e.unit_id = any(allu));
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Nobody works at the sites or units you chose.'; end if;
  label := case when v_drill then 'DRILL: ' else '' end || 'Emergency: tap to answer';
  perform app.bcp_push(array(select r.employee_id from bcp.recipients r where r.event_id = ev.id), label, ev.message, '/field/#bcp', 'bcp-' || ev.id);
  update bcp.recipients set pushed = true where event_id = ev.id and employee_id in (select p2.employee_id from app.push_subs p2);
  return ev.id;
end $$;

create or replace function public.bcp_confirm(p_event uuid) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); ev bcp.events;
begin
  perform app.need_mfa();
  if not app.bcp_coord() then raise exception 'Only an Admin or a BCP coordinator can confirm.' using errcode = '42501'; end if;
  select * into ev from bcp.events where id = p_event for update;
  if ev.id is null or ev.status <> 'active' then raise exception 'This alert is not running.'; end if;
  if ev.confirmed_at is not null then raise exception 'This alert is already confirmed.'; end if;
  if ev.started_by = me then raise exception 'Someone other than the person who started it confirms it.' using errcode = '42501'; end if;
  update bcp.events set confirmed_by = me, confirmed_at = now(), unconfirmed = false where id = p_event;
end $$;

-- my answer: safe, need help, or not affected (the phone's time is kept too, for answers sent later without signal)
create or replace function public.bcp_ack(p_event uuid, p_answer text, p_note text, p_device_time timestamptz, p_lat double precision, p_lng double precision) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if p_answer not in ('safe', 'help', 'na') then raise exception 'Choose an answer.'; end if;
  update bcp.recipients r set answer = p_answer, answered_at = coalesce(r.answered_at, now()), device_time = coalesce(r.device_time, least(coalesce(p_device_time, now()), now())),
    note = nullif(left(trim(p_note), 300), ''), lat = p_lat, lng = p_lng
  where r.event_id = p_event and r.employee_id = me
    and exists (select 1 from bcp.events e where e.id = p_event and e.status = 'active');
  if not found then raise exception 'This alert has closed or was not sent to you.'; end if;
  if p_answer = 'help' then
    perform app.bcp_push(array_remove(array[(select leader_id from bcp.recipients where event_id = p_event and employee_id = me), (select backup_id from bcp.recipients where event_id = p_event and employee_id = me)]
      || array(select c.employee_id from bcp.coordinators c), null), 'Needs help: ' || app.person_name(me), coalesce(nullif(trim(p_note), ''), 'Open the team list to call them.'), '/field/#team', 'bcp-help-' || me);
  end if;
end $$;

-- a leader (or coordinator) records the result of a phone call to someone who has not answered
create or replace function public.bcp_call(p_event uuid, p_emp uuid, p_result text) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r bcp.recipients;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if p_result not in ('safe', 'help', 'no_answer') then raise exception 'Choose what happened.'; end if;
  select * into r from bcp.recipients where event_id = p_event and employee_id = p_emp for update;
  if r.event_id is null then raise exception 'This person was not part of this alert.'; end if;
  if not (r.leader_id = me or r.backup_id = me or app.bcp_coord()) then raise exception 'Only their leader, backup or a BCP coordinator can record this.' using errcode = '42501'; end if;
  if not exists (select 1 from bcp.events e where e.id = p_event and e.status = 'active') then raise exception 'This alert has closed.'; end if;
  update bcp.recipients set call_result = p_result, called_by = me, called_at = now() where event_id = p_event and employee_id = p_emp;
end $$;

create or replace function app.bcp_summary(p_event uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  with r as (select x.*, coalesce(x.answered_at, case when x.call_result in ('safe', 'help') then x.called_at end) reached_at from bcp.recipients x where x.event_id = p_event),
  e as (select * from bcp.events where id = p_event),
  o as (select r.reached_at, row_number() over (order by r.reached_at) rn, count(*) over () tot from r where r.reached_at is not null)
  select jsonb_build_object('total', (select count(*) from r), 'answered', (select count(*) from r where answer is not null),
    'reached', (select count(*) from r where reached_at is not null), 'safe', (select count(*) from r where coalesce(answer, call_result) = 'safe'),
    'help', (select count(*) from r where coalesce(answer, call_result) = 'help'), 'not_affected', (select count(*) from r where answer = 'na'),
    'no_answer', (select count(*) from r where reached_at is null),
    'min_to_80', (select round(extract(epoch from (o.reached_at - e.started_at)) / 60) from o, e where o.rn = ceil(0.8 * (select count(*) from r)) limit 1),
    'min_to_all', case when (select count(*) from r where reached_at is null) = 0 then (select round(extract(epoch from (max(r.reached_at) - e.started_at)) / 60) from r, e group by e.started_at) end);
$$;

create or replace function public.bcp_close(p_event uuid, p_note text) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); ev bcp.events; s jsonb;
begin
  perform app.need_mfa();
  if not app.bcp_coord() then raise exception 'Only an Admin or a BCP coordinator can close an alert.' using errcode = '42501'; end if;
  select * into ev from bcp.events where id = p_event for update;
  if ev.id is null or ev.status <> 'active' then raise exception 'This alert is not running.'; end if;
  s := app.bcp_summary(p_event);
  update bcp.events set status = 'closed', closed_by = me, closed_at = now(), close_note = nullif(trim(p_note), ''), summary = s where id = p_event;
  -- eGRC gets a summary as BCP evidence, with no names
  insert into outbox.events (type, source, subject, data) values ('bcp.event.closed', 'bcp',
    jsonb_build_object('event_id', ev.id, 'ref', ev.ref),
    jsonb_build_object('drill', ev.drill, 'scenario', ev.scenario, 'started_at', ev.started_at, 'closed_at', now(), 'confirmed', ev.confirmed_at is not null) || s);
end $$;

-- every minute: mark unconfirmed alerts, ask leaders to call at 15 minutes, tell the next level and coordinators at 30
create or replace function app.bcp_tick() returns void language plpgsql security definer set search_path = '' as $$
declare ev bcp.events; l uuid; n int; tag text;
begin
  update bcp.events set unconfirmed = true where status = 'active' and not drill and confirmed_at is null and not unconfirmed and started_at < now() - interval '10 minutes';
  for ev in select * from bcp.events where status = 'active' and leader_step_at is null and started_at < now() - interval '15 minutes' loop
    update bcp.events set leader_step_at = now() where id = ev.id;
    tag := case when ev.drill then 'DRILL: ' else '' end;
    for l, n in select x.lid, count(*) from (select coalesce(r.leader_id, r.backup_id) lid from bcp.recipients r where r.event_id = ev.id and r.answer is null and r.call_result is null) x where x.lid is not null group by x.lid loop
      perform app.bcp_push(array[l] || array(select r.backup_id from bcp.recipients r where r.event_id = ev.id and r.leader_id = l and r.backup_id is not null),
        tag || n || ' in your team have not answered', 'Open your team list and call them.', '/field/#team', 'bcp-lead-' || ev.id);
    end loop;
  end loop;
  for ev in select * from bcp.events where status = 'active' and up_step_at is null and started_at < now() - interval '30 minutes' loop
    update bcp.events set up_step_at = now() where id = ev.id;
    select count(*) into n from bcp.recipients r where r.event_id = ev.id and r.answer is null and coalesce(r.call_result, 'no_answer') = 'no_answer';
    if n > 0 then
      perform app.bcp_push(array(select distinct app.bcp_leader_of(r.leader_id) from bcp.recipients r where r.event_id = ev.id and r.answer is null and r.leader_id is not null)
        || array(select c.employee_id from bcp.coordinators c) || array(select a.employee_id from people.access a where a.platform = 'admin'),
        case when ev.drill then 'DRILL: ' else '' end || n || ' people still not reached after 30 minutes', 'Open the BCP board.', '/field/#bcp', 'bcp-up-' || ev.id);
    end if;
  end loop;
end $$;

-- ---------- what I see ----------
create or replace function public.bcp_me() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'coord', app.bcp_coord(), 'alerts_on', exists (select 1 from app.push_subs p where p.employee_id = app.me()),
    'mobile', (select c.mobile from bcp.contacts c where c.employee_id = app.me()),
    'events', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'ref', e.ref, 'drill', e.drill, 'scenario', e.scenario, 'message', e.message, 'started_at', e.started_at,
        'started_by', app.person_name(e.started_by), 'confirmed', e.confirmed_at is not null, 'unconfirmed', e.unconfirmed, 'mine_started', e.started_by = app.me(),
        'me', (select jsonb_build_object('answer', r.answer, 'answered_at', r.answered_at) from bcp.recipients r where r.event_id = e.id and r.employee_id = app.me()),
        'team_open', (select count(*) from bcp.recipients r where r.event_id = e.id and (r.leader_id = app.me() or r.backup_id = app.me()) and r.answer is null and r.call_result is null),
        'counts', case when app.bcp_coord() then app.bcp_summary(e.id) end) order by e.started_at desc), '[]')
      from bcp.events e where e.status = 'active'
        and (app.bcp_coord() or exists (select 1 from bcp.recipients r where r.event_id = e.id and (r.employee_id = app.me() or r.leader_id = app.me() or r.backup_id = app.me())))))
  where app.me() is not null;
$$;

-- the BCP board: everyone in the alert, for coordinators
create or replace function public.bcp_board(p_event uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.bcp_coord() then raise exception 'Only an Admin or a BCP coordinator can see the board.' using errcode = '42501'; end if;
  return jsonb_build_object('event', (select to_jsonb(e) || jsonb_build_object('started_by_name', app.person_name(e.started_by), 'confirmed_by_name', app.person_name(e.confirmed_by)) from bcp.events e where e.id = p_event),
    'summary', app.bcp_summary(p_event),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('id', r.employee_id, 'name', e.full_name, 'unit', u.name, 'leader', app.person_name(r.leader_id), 'answer', r.answer,
        'answered_at', r.answered_at, 'note', r.note, 'call_result', r.call_result, 'called_by', app.person_name(r.called_by), 'called_at', r.called_at, 'pushed', r.pushed) || app.bcp_phone(r.employee_id)
        order by (coalesce(r.answer, r.call_result) = 'help') desc nulls last, (r.answer is null and r.call_result is null) desc, e.full_name), '[]')
      from bcp.recipients r join people.employees e on e.id = r.employee_id left join people.units u on u.id = e.unit_id where r.event_id = p_event));
end $$;

-- Team member list: my team today (clock-in, leave) and, during an alert, their answers, with phones to call
create or replace function public.team_members() returns jsonb language sql stable security definer set search_path = '' as $$
  with t as (select id from app.bcp_my_team() id),
  d as (select (now() at time zone 'Asia/Bangkok')::date as day),
  ev as (select e.* from bcp.events e where e.status = 'active' order by e.drill, e.started_at desc limit 1)
  select jsonb_build_object(
    'event', (select jsonb_build_object('id', ev.id, 'ref', ev.ref, 'drill', ev.drill, 'message', ev.message, 'started_at', ev.started_at) from ev),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', e.full_name, 'nickname', e.nickname, 'position', e.position, 'unit', u.name,
        'direct', e.supervisor_id = app.me(),
        'in_at', (select min(p.device_time) from ops.punches p, d where p.employee_id = e.id and p.kind = 'in' and not p.voided and coalesce(p.work_date, (p.device_time at time zone 'Asia/Bangkok')::date) = d.day),
        'out_at', (select max(p.device_time) from ops.punches p, d where p.employee_id = e.id and p.kind = 'out' and not p.voided and coalesce(p.work_date, (p.device_time at time zone 'Asia/Bangkok')::date) = d.day),
        'late_min', (select max(p.late_min) from ops.punches p, d where p.employee_id = e.id and p.kind = 'in' and not p.voided and coalesce(p.work_date, (p.device_time at time zone 'Asia/Bangkok')::date) = d.day),
        'early_min', (select max(p.early_min) from ops.punches p, d where p.employee_id = e.id and p.kind = 'out' and not p.voided and coalesce(p.work_date, (p.device_time at time zone 'Asia/Bangkok')::date) = d.day),
        'on_leave', exists (select 1 from people.leave_requests l, d where l.employee_id = e.id and l.status = 'approved' and d.day between l.start_date and l.end_date),
        'alerts_on', exists (select 1 from app.push_subs s where s.employee_id = e.id),
        'bcp', (select jsonb_build_object('answer', r.answer, 'answered_at', r.answered_at, 'note', r.note, 'call_result', r.call_result, 'called_at', r.called_at)
                from bcp.recipients r join ev on ev.id = r.event_id where r.employee_id = e.id)) || app.bcp_phone(e.id) order by e.full_name), '[]')
      from t join people.employees e on e.id = t.id left join people.units u on u.id = e.unit_id))
  where app.me() is not null;
$$;

-- ---------- HR ----------
create or replace function public.bcp_admin() returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not (app.is_hr() or app.bcp_coord()) then raise exception 'Only HR or a BCP coordinator can see this.' using errcode = '42501'; end if;
  return jsonb_build_object(
    'coordinators', (select coalesce(jsonb_agg(jsonb_build_object('id', c.employee_id, 'name', app.person_name(c.employee_id)) order by app.person_name(c.employee_id)), '[]') from bcp.coordinators c),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', e.full_name, 'unit', u.name, 'supervisor', app.person_name(e.supervisor_id),
        'leader_id', l.leader_id, 'leader', app.person_name(l.leader_id), 'backup_id', l.backup_id, 'backup', app.person_name(l.backup_id),
        'alerts_on', exists (select 1 from app.push_subs s where s.employee_id = e.id), 'has_account', e.user_id is not null, 'phone', e.phone is not null,
        'mobile', exists (select 1 from bcp.contacts c where c.employee_id = e.id)) order by e.full_name), '[]')
      from people.employees e left join people.units u on u.id = e.unit_id left join bcp.leaders l on l.employee_id = e.id where e.status = 'active'),
    'events', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'ref', e.ref, 'drill', e.drill, 'scenario', e.scenario, 'message', e.message, 'status', e.status,
        'started_at', e.started_at, 'started_by', app.person_name(e.started_by), 'confirmed_by', app.person_name(e.confirmed_by), 'unconfirmed', e.unconfirmed,
        'closed_at', e.closed_at, 'summary', coalesce(e.summary, app.bcp_summary(e.id))) order by e.started_at desc), '[]') from (select * from bcp.events order by started_at desc limit 50) e));
end $$;
create or replace function public.bcp_coordinator_set(p_emp uuid, p_on boolean) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr();
begin
  if p_on then insert into bcp.coordinators (employee_id, added_by) values (p_emp, me) on conflict do nothing;
  else delete from bcp.coordinators where employee_id = p_emp; end if;
  perform audit.write('bcp.coordinators', p_emp::text, case when p_on then 'add' else 'remove' end, null, null);
end $$;
create or replace function public.bcp_leader_set(p_emp uuid, p_leader uuid, p_backup uuid) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr();
begin
  if p_leader = p_emp or p_backup = p_emp then raise exception 'Someone cannot be their own leader or backup.'; end if;
  if p_leader is null and p_backup is null then delete from bcp.leaders where employee_id = p_emp;
  else insert into bcp.leaders (employee_id, leader_id, backup_id, updated_by) values (p_emp, p_leader, p_backup, me)
       on conflict (employee_id) do update set leader_id = excluded.leader_id, backup_id = excluded.backup_id, updated_by = me, updated_at = now(); end if;
  perform audit.write('bcp.leaders', p_emp::text, 'set', null, jsonb_build_object('leader', p_leader, 'backup', p_backup));
end $$;

revoke all on function app.bcp_coord(), app.bcp_leader_of(uuid), app.bcp_backup_of(uuid), app.bcp_my_team(), app.bcp_phone(uuid), app.bcp_push(uuid[], text, text, text, text),
  app.bcp_units_down(uuid[]), app.bcp_summary(uuid), app.bcp_tick() from public, anon, authenticated;
revoke all on function public.bcp_push_save(text, text, text, text), public.bcp_push_delete(text), public.bcp_contact_save(text), public.bcp_activate(jsonb), public.bcp_confirm(uuid),
  public.bcp_ack(uuid, text, text, timestamptz, double precision, double precision), public.bcp_call(uuid, uuid, text), public.bcp_close(uuid, text), public.bcp_me(), public.bcp_board(uuid),
  public.team_members(), public.bcp_admin(), public.bcp_coordinator_set(uuid, boolean), public.bcp_leader_set(uuid, uuid, uuid) from public, anon;
grant execute on function public.bcp_push_save(text, text, text, text), public.bcp_push_delete(text), public.bcp_contact_save(text), public.bcp_activate(jsonb), public.bcp_confirm(uuid),
  public.bcp_ack(uuid, text, text, timestamptz, double precision, double precision), public.bcp_call(uuid, uuid, text), public.bcp_close(uuid, text), public.bcp_me(), public.bcp_board(uuid),
  public.team_members(), public.bcp_admin(), public.bcp_coordinator_set(uuid, boolean), public.bcp_leader_set(uuid, uuid, uuid) to authenticated;

select cron.schedule('bcp-escalate', '* * * * *', 'select app.bcp_tick()');
