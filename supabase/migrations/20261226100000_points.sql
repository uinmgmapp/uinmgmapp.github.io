-- Points: earned from confirmed work results, spent on rewards. One ledger in HR that other apps add to.
-- HR sets the earning rules, rewards, unit budgets and approves requests. Part of the HR licence.
create schema if not exists pts;
revoke all on schema pts from public, anon;

create table pts.settings (
  id int primary key default 1 check (id = 1),
  data jsonb not null,
  updated_by uuid references people.employees(id) on delete set null,
  updated_at timestamptz not null default now()
);
insert into pts.settings (data) values ('{
  "rules": {"training": 20, "licence": 30, "job": 10, "patrol": 5, "doc_read": 2},
  "caps": {"training": 100, "licence": 100, "job": 50, "patrol": 30, "doc_read": 10},
  "recognition_monthly": 100, "recognition_max": 50, "expiry_months": 12, "point_value": 1, "doc_read_days": 14
}') on conflict do nothing;

create table pts.ledger (
  id          uuid primary key default gen_random_uuid(),
  employee_id uuid not null references people.employees(id) on delete cascade,
  kind        text not null check (kind in ('earn', 'spend')),
  delta       int not null check (delta <> 0),
  source      text not null,
  ref         text,
  note        text,
  created_by  uuid references people.employees(id) on delete set null,
  created_at  timestamptz not null default now(),
  expires_on  date
);
create unique index pts_ledger_award on pts.ledger (employee_id, source, ref) where kind = 'earn' and delta > 0 and ref is not null;
create unique index pts_ledger_reverse on pts.ledger (employee_id, source, ref) where kind = 'earn' and delta < 0 and ref is not null;
create index pts_ledger_emp on pts.ledger (employee_id, created_at desc);

create table pts.rewards (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  name_th     text,
  description text,
  kind        text not null check (kind in ('item', 'leave')),
  points      int not null check (points > 0),
  leave_type  text references people.leave_types(code),
  leave_days  numeric check (leave_days is null or (leave_days > 0 and leave_days <= 5 and leave_days * 2 = floor(leave_days * 2))),
  stock       int check (stock is null or stock >= 0),
  active      boolean not null default true,
  sort        int not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check (kind = 'item' or (leave_type is not null and leave_days is not null))
);
create trigger touch before update on pts.rewards for each row execute function app.touch();

create table pts.budgets (
  unit_id uuid not null references people.units(id) on delete cascade,
  year    int not null,
  points  int not null check (points >= 0),
  primary key (unit_id, year)
);

create table pts.redemptions (
  id            uuid primary key default gen_random_uuid(),
  employee_id   uuid not null references people.employees(id) on delete cascade,
  reward_id     uuid not null references pts.rewards(id),
  reward_name   text not null,
  points        int not null check (points > 0),
  status        text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  note          text,
  decided_by    uuid references people.employees(id) on delete set null,
  decided_at    timestamptz,
  decision_note text,
  created_at    timestamptz not null default now()
);
create index pts_red_emp on pts.redemptions (employee_id, created_at desc);

create trigger track after insert or update or delete on pts.rewards for each row execute function audit.track();
create trigger track after insert or update or delete on pts.redemptions for each row execute function audit.track();
create trigger track after insert or update or delete on pts.settings for each row execute function audit.track();
alter table pts.settings enable row level security;
alter table pts.ledger enable row level security;
alter table pts.rewards enable row level security;
alter table pts.budgets enable row level security;
alter table pts.redemptions enable row level security;

-- ---------- helpers ----------
create or replace function app.pts_on() returns boolean language sql stable security definer set search_path = '' as $$
  select 'hr' = any(app.licensed_apps());
$$;
create or replace function app.pts_today() returns date language sql stable set search_path = '' as $$ select (now() at time zone 'Asia/Bangkok')::date; $$;

-- Balance: points still to use. Spending uses the oldest points first, so only unspent points expire.
create or replace function app.pts_balance(p_emp uuid) returns int language sql stable security definer set search_path = '' as $$
  with x as (
    select coalesce(sum(delta) filter (where kind = 'earn' and (expires_on is null or expires_on > app.pts_today())), 0) as live,
           coalesce(sum(delta) filter (where kind = 'earn' and expires_on <= app.pts_today()), 0) as expired,
           coalesce(-sum(delta) filter (where kind = 'spend'), 0) as spent
    from pts.ledger where employee_id = p_emp)
  select (live - greatest(0, spent - expired))::int from x;
$$;

-- Add points for a confirmed result, once per result, within the daily cap for its source. Never stops the work it follows.
create or replace function app.pts_award(p_emp uuid, p_source text, p_ref text, p_note text) returns int language plpgsql security definer set search_path = '' as $$
declare s jsonb; n int; cap int; got int; give int;
begin
  if p_emp is null or not app.pts_on() then return 0; end if;
  if not exists (select 1 from people.employees e where e.id = p_emp and e.status = 'active') then return 0; end if;
  select data into s from pts.settings where id = 1;
  n := coalesce((s -> 'rules' ->> p_source)::int, 0);
  if n <= 0 then return 0; end if;
  cap := coalesce((s -> 'caps' ->> p_source)::int, 1000000);
  select coalesce(sum(delta), 0) into got from pts.ledger
   where employee_id = p_emp and source = p_source and kind = 'earn' and delta > 0 and (created_at at time zone 'Asia/Bangkok')::date = app.pts_today();
  give := least(n, cap - got);
  if give <= 0 then return 0; end if;
  insert into pts.ledger (employee_id, kind, delta, source, ref, note, expires_on)
  values (p_emp, 'earn', give, p_source, p_ref, p_note, (app.pts_today() + make_interval(months => coalesce((s ->> 'expiry_months')::int, 12)))::date)
  on conflict do nothing;
  return give;
exception when others then return 0;
end $$;

-- Take back the points of a result that was undone (a job reopened, training reset, licence removed).
create or replace function app.pts_reverse(p_emp uuid, p_source text, p_ref text, p_note text) returns void language plpgsql security definer set search_path = '' as $$
declare a pts.ledger;
begin
  for a in select * from pts.ledger l where l.employee_id = p_emp and l.source = p_source and (l.ref = p_ref or l.ref like p_ref || ':%') and l.kind = 'earn' and l.delta > 0
            and not exists (select 1 from pts.ledger z where z.employee_id = l.employee_id and z.source = l.source and z.ref = l.ref and z.delta < 0) loop
    insert into pts.ledger (employee_id, kind, delta, source, ref, note, expires_on)
    values (p_emp, 'earn', -a.delta, p_source, a.ref, p_note, a.expires_on) on conflict do nothing;
  end loop;
exception when others then null;
end $$;

-- ---------- where points come from ----------
create or replace function app.pts_on_training() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'done' and coalesce(new.result, '') in ('passed', 'attended') and (tg_op = 'INSERT' or old.status is distinct from 'done') then
    perform app.pts_award(new.employee_id, 'training', 'asg:' || new.id, (select c.code || ' ' || c.title from trn.courses c where c.id = new.course_id));
  elsif tg_op = 'UPDATE' and old.status = 'done' and new.status <> 'done' then
    perform app.pts_reverse(new.employee_id, 'training', 'asg:' || new.id, 'Training result taken back');
  end if;
  return null;
end $$;
create trigger pts_points after insert or update of status, result on trn.assignments for each row execute function app.pts_on_training();

create or replace function app.pts_on_licence() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'verified' and (tg_op = 'INSERT' or old.status is distinct from 'verified') then
    perform app.pts_award(new.employee_id, 'licence', 'lic:' || new.id, new.name);
  elsif tg_op = 'UPDATE' and old.status = 'verified' and new.status in ('removed', 'rejected') then
    perform app.pts_reverse(new.employee_id, 'licence', 'lic:' || new.id, 'Licence removed');
  end if;
  return null;
end $$;
create trigger pts_points after insert or update of status on trn.licences for each row execute function app.pts_on_licence();

-- A job counts once a supervisor has checked it. Nobody earns points for a job they checked themselves.
create or replace function app.pts_on_job() returns trigger language plpgsql security definer set search_path = '' as $$
declare who uuid := coalesce(new.completed_by, new.assignee_id);
begin
  if new.status = 'closed' and old.status <> 'closed' and new.verified_at is not null and who is distinct from new.verified_by then
    perform app.pts_award(who, 'job', 'job:' || new.id || ':' || extract(epoch from new.verified_at)::bigint, new.ref || ' ' || new.title);
  elsif old.status = 'closed' and new.status <> 'closed' then
    perform app.pts_reverse(coalesce(old.completed_by, old.assignee_id), 'job', 'job:' || new.id, 'Job reopened');
  end if;
  return null;
end $$;
create trigger pts_points after update of status, verified_at on ops.work_orders for each row execute function app.pts_on_job();

-- A patrol round counts when every checkpoint was scanned in its window; everyone who scanned in it earns points.
create or replace function app.pts_on_scan() returns trigger language plpgsql security definer set search_path = '' as $$
declare r ops.patrol_routes; tm text; st timestamptz; en timestamptz; t_at timestamptz := coalesce(new.device_time, new.scanned_at); dd date := (coalesce(new.device_time, new.scanned_at) at time zone 'Asia/Bangkok')::date; e uuid;
begin
  for r in select * from ops.patrol_routes pr where pr.active and new.checkpoint_id = any(pr.checkpoints) and extract(isodow from dd)::int = any(pr.days) loop
    foreach tm in array r.times loop
      st := ((dd + tm::time) at time zone 'Asia/Bangkok') - interval '15 minutes';
      en := ((dd + tm::time) at time zone 'Asia/Bangkok') + make_interval(mins => r.window_min);
      continue when t_at < st or t_at > en;
      if (select count(distinct ps.checkpoint_id) from ops.patrol_scans ps where ps.checkpoint_id = any(r.checkpoints) and coalesce(ps.device_time, ps.scanned_at) between st and en) >= cardinality(r.checkpoints) then
        for e in select distinct ps.employee_id from ops.patrol_scans ps where ps.checkpoint_id = any(r.checkpoints) and coalesce(ps.device_time, ps.scanned_at) between st and en loop
          perform app.pts_award(e, 'patrol', 'patrol:' || r.id || ':' || dd || ':' || tm, r.name || ' ' || tm);
        end loop;
      end if;
    end loop;
  end loop;
  return null;
exception when others then return null;
end $$;
create trigger pts_points after insert on ops.patrol_scans for each row execute function app.pts_on_scan();

-- Reading a document you were asked to read, within the days HR sets after it takes effect.
create or replace function app.pts_on_doc_ack() returns trigger language plpgsql security definer set search_path = '' as $$
declare d dc.documents; days int := coalesce((select (data ->> 'doc_read_days')::int from pts.settings where id = 1), 14);
begin
  select * into d from dc.documents where id = new.doc_id;
  if d.read_ack and d.effective_on is not null and (new.at at time zone 'Asia/Bangkok')::date <= d.effective_on + days then
    perform app.pts_award(new.employee_id, 'doc_read', 'doc:' || new.doc_id || ':' || new.version, d.no);
  end if;
  return null;
end $$;
create trigger pts_points after insert on dc.acks for each row execute function app.pts_on_doc_ack();

create or replace function app.pts_on_res_ack() returns trigger language plpgsql security definer set search_path = '' as $$
declare r trn.resources;
begin
  select * into r from trn.resources where id = new.resource_id;
  if coalesce(r.ack_scope, 'none') <> 'none' and (r.ack_days is null or new.acked_at <= coalesce(r.version_at, r.created_at) + make_interval(days => r.ack_days)) then
    perform app.pts_award(new.employee_id, 'doc_read', 'res:' || new.resource_id || ':' || new.version, r.title);
  end if;
  return null;
end $$;
create trigger pts_points after insert on trn.acks for each row execute function app.pts_on_res_ack();

revoke all on function app.pts_award(uuid, text, text, text), app.pts_reverse(uuid, text, text, text), app.pts_on_training(), app.pts_on_licence(),
  app.pts_on_job(), app.pts_on_scan(), app.pts_on_doc_ack(), app.pts_on_res_ack() from public, anon, authenticated;

-- ---------- for everyone: my points ----------
create or replace function public.pts_me() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'on', app.pts_on(),
    'balance', app.pts_balance(app.me()),
    'expiring', (select coalesce(sum(l.delta), 0) from pts.ledger l where l.employee_id = app.me() and l.kind = 'earn' and l.expires_on > app.pts_today() and l.expires_on <= app.pts_today() + 30),
    'history', (select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'kind', l.kind, 'delta', l.delta, 'source', l.source, 'note', l.note, 'at', l.created_at, 'expires_on', l.expires_on,
        'by', app.person_name(l.created_by)) order by l.created_at desc), '[]') from (select * from pts.ledger where employee_id = app.me() order by created_at desc limit 100) l),
    'rewards', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'name_th', r.name_th, 'description', r.description, 'kind', r.kind, 'points', r.points,
        'leave_type', r.leave_type, 'leave_days', r.leave_days, 'left', case when r.stock is null then null else r.stock - (select count(*) from pts.redemptions x where x.reward_id = r.id and x.status = 'pending') end)
        order by r.sort, r.points), '[]') from pts.rewards r where r.active),
    'requests', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'reward_name', x.reward_name, 'points', x.points, 'status', x.status, 'at', x.created_at, 'decision_note', x.decision_note)
        order by x.created_at desc), '[]') from (select * from pts.redemptions where employee_id = app.me() order by created_at desc limit 30) x),
    'recognise', case when exists (select 1 from people.employees e where e.supervisor_id = app.me() and e.status = 'active') then jsonb_build_object(
        'left', greatest(0, coalesce((s.data ->> 'recognition_monthly')::int, 0) - (select coalesce(sum(l.delta), 0) from pts.ledger l where l.source = 'recognition' and l.created_by = app.me()
            and date_trunc('month', l.created_at at time zone 'Asia/Bangkok') = date_trunc('month', now() at time zone 'Asia/Bangkok') and l.delta > 0)),
        'max', coalesce((s.data ->> 'recognition_max')::int, 0),
        'team', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', e.full_name) order by e.full_name), '[]') from people.employees e where e.supervisor_id = app.me() and e.status = 'active'))
      end,
    'rules', s.data -> 'rules', 'expiry_months', s.data -> 'expiry_months')
  from pts.settings s where s.id = 1 and app.me() is not null;
$$;

create or replace function public.pts_redeem(p_reward uuid, p_note text) returns uuid language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r pts.rewards; rid uuid;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if not app.pts_on() then raise exception 'Points are not switched on.'; end if;
  select * into r from pts.rewards where id = p_reward and active for update;
  if r.id is null then raise exception 'This reward is not offered now.'; end if;
  if r.stock is not null and r.stock - (select count(*) from pts.redemptions where reward_id = r.id and status = 'pending') <= 0 then raise exception 'This reward has run out.'; end if;
  perform pg_advisory_xact_lock(hashtext('pts:' || me));
  if app.pts_balance(me) < r.points then raise exception 'You do not have enough points for this reward.'; end if;
  insert into pts.redemptions (employee_id, reward_id, reward_name, points, note) values (me, r.id, r.name, r.points, nullif(trim(p_note), '')) returning id into rid;
  insert into pts.ledger (employee_id, kind, delta, source, ref, note, created_by) values (me, 'spend', -r.points, 'redeem', 'red:' || rid, r.name, me);
  return rid;
end $$;

create or replace function public.pts_cancel(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare x pts.redemptions;
begin
  select * into x from pts.redemptions where id = p_id for update;
  if x.id is null or x.employee_id is distinct from app.me() then raise exception 'Request not found.'; end if;
  if x.status <> 'pending' then raise exception 'Only a request still waiting can be cancelled.'; end if;
  update pts.redemptions set status = 'cancelled' where id = p_id;
  insert into pts.ledger (employee_id, kind, delta, source, ref, note, created_by) values (x.employee_id, 'spend', x.points, 'refund', 'red:' || x.id, 'Cancelled: ' || x.reward_name, app.me());
end $$;

-- A supervisor thanks someone in their team, from a monthly allowance. Never to themselves.
create or replace function public.pts_recognise(p_emp uuid, p_points int, p_reason text) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); s jsonb; used int;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if not app.pts_on() then raise exception 'Points are not switched on.'; end if;
  if p_emp = me then raise exception 'Nobody can give points to themselves.' using errcode = '42501'; end if;
  if not exists (select 1 from people.employees e where e.id = p_emp and e.supervisor_id = me and e.status = 'active') then
    raise exception 'You can thank only people in your own team.' using errcode = '42501'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Say what they did.'; end if;
  select data into s from pts.settings where id = 1;
  if p_points is null or p_points < 1 or p_points > coalesce((s ->> 'recognition_max')::int, 0) then raise exception 'Give between 1 and % points.', coalesce((s ->> 'recognition_max')::int, 0); end if;
  perform pg_advisory_xact_lock(hashtext('ptsrec:' || me));
  select coalesce(sum(delta), 0) into used from pts.ledger where source = 'recognition' and created_by = me and delta > 0
    and date_trunc('month', created_at at time zone 'Asia/Bangkok') = date_trunc('month', now() at time zone 'Asia/Bangkok');
  if used + p_points > coalesce((s ->> 'recognition_monthly')::int, 0) then raise exception 'This is more than your points left to give this month.'; end if;
  insert into pts.ledger (employee_id, kind, delta, source, ref, note, created_by, expires_on)
  values (p_emp, 'earn', p_points, 'recognition', 'rec:' || gen_random_uuid(), trim(p_reason), me, (app.pts_today() + make_interval(months => coalesce((s ->> 'expiry_months')::int, 12)))::date);
end $$;

-- ---------- HR ----------
create or replace function public.pts_admin() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare yr int := extract(year from app.pts_today())::int;
begin
  if not app.is_hr() then raise exception 'Only HR can see this.' using errcode = '42501'; end if;
  return jsonb_build_object(
    'settings', (select data from pts.settings where id = 1),
    'rewards', (select coalesce(jsonb_agg(to_jsonb(r) order by r.sort, r.points), '[]') from pts.rewards r),
    'year', yr,
    'budgets', (select coalesce(jsonb_agg(jsonb_build_object('unit_id', u.id, 'code', u.code, 'name', u.name, 'points', b.points,
        'used', (select coalesce(sum(x.points), 0) from pts.redemptions x join people.employees e on e.id = x.employee_id where e.unit_id = u.id and x.status = 'approved' and extract(year from x.decided_at at time zone 'Asia/Bangkok') = yr),
        'waiting', (select coalesce(sum(x.points), 0) from pts.redemptions x join people.employees e on e.id = x.employee_id where e.unit_id = u.id and x.status = 'pending')) order by u.code), '[]')
      from people.units u left join pts.budgets b on b.unit_id = u.id and b.year = yr where u.active),
    'requests', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'employee_id', x.employee_id, 'employee_name', e.full_name, 'unit_name', u.name, 'reward_name', x.reward_name,
        'points', x.points, 'status', x.status, 'note', x.note, 'at', x.created_at, 'decided_by', app.person_name(x.decided_by), 'decided_at', x.decided_at, 'decision_note', x.decision_note,
        'mine', x.employee_id = app.me()) order by (x.status = 'pending') desc, x.created_at desc), '[]')
      from (select * from pts.redemptions order by (status = 'pending') desc, created_at desc limit 200) x join people.employees e on e.id = x.employee_id left join people.units u on u.id = e.unit_id),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', e.full_name, 'unit_name', u.name, 'balance', app.pts_balance(e.id),
        'earned_year', (select coalesce(sum(l.delta), 0) from pts.ledger l where l.employee_id = e.id and l.kind = 'earn' and extract(year from l.created_at at time zone 'Asia/Bangkok') = yr)) order by e.full_name), '[]')
      from people.employees e left join people.units u on u.id = e.unit_id where e.status = 'active'));
end $$;

create or replace function public.pts_settings_save(p jsonb) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr(); k text; v int;
begin
  foreach k in array array['training', 'licence', 'job', 'patrol', 'doc_read'] loop
    v := (p -> 'rules' ->> k)::int; if v is null or v < 0 or v > 1000 then raise exception 'Points for each result must be 0 to 1000.'; end if;
    v := (p -> 'caps' ->> k)::int; if v is null or v < 0 or v > 10000 then raise exception 'Each daily cap must be 0 to 10000.'; end if;
  end loop;
  if coalesce((p ->> 'recognition_monthly')::int, -1) not between 0 and 10000 then raise exception 'The monthly allowance must be 0 to 10000.'; end if;
  if coalesce((p ->> 'recognition_max')::int, -1) not between 0 and 1000 then raise exception 'The most points for one thank-you must be 0 to 1000.'; end if;
  if coalesce((p ->> 'expiry_months')::int, -1) not between 1 and 60 then raise exception 'Points must expire after 1 to 60 months.'; end if;
  if coalesce((p ->> 'point_value')::numeric, -1) < 0 then raise exception 'A point''s value cannot be below zero.'; end if;
  if coalesce((p ->> 'doc_read_days')::int, -1) not between 1 and 90 then raise exception 'Days to read must be 1 to 90.'; end if;
  update pts.settings set data = jsonb_build_object('rules', p -> 'rules', 'caps', p -> 'caps', 'recognition_monthly', (p ->> 'recognition_monthly')::int,
    'recognition_max', (p ->> 'recognition_max')::int, 'expiry_months', (p ->> 'expiry_months')::int, 'point_value', (p ->> 'point_value')::numeric,
    'doc_read_days', (p ->> 'doc_read_days')::int), updated_by = me, updated_at = now() where id = 1;
end $$;

create or replace function public.pts_reward_save(p jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr(); rid uuid := nullif(p ->> 'id', '')::uuid; r pts.rewards;
begin
  if coalesce(trim(p ->> 'name'), '') = '' then raise exception 'Give the reward a name.'; end if;
  if p ->> 'kind' not in ('item', 'leave') then raise exception 'Choose an item or extra leave.'; end if;
  if p ->> 'kind' = 'leave' and not exists (select 1 from people.leave_types t where t.code = p ->> 'leave_type' and t.active) then raise exception 'Choose the leave type.'; end if;
  insert into pts.rewards (id, name, name_th, description, kind, points, leave_type, leave_days, stock, active, sort)
  values (coalesce(rid, gen_random_uuid()), trim(p ->> 'name'), nullif(trim(p ->> 'name_th'), ''), nullif(trim(p ->> 'description'), ''), p ->> 'kind', (p ->> 'points')::int,
    case when p ->> 'kind' = 'leave' then p ->> 'leave_type' end, case when p ->> 'kind' = 'leave' then (p ->> 'leave_days')::numeric end,
    nullif(p ->> 'stock', '')::int, coalesce((p ->> 'active')::boolean, true), coalesce(nullif(p ->> 'sort', '')::int, 0))
  on conflict (id) do update set name = excluded.name, name_th = excluded.name_th, description = excluded.description, kind = excluded.kind, points = excluded.points,
    leave_type = excluded.leave_type, leave_days = excluded.leave_days, stock = excluded.stock, active = excluded.active, sort = excluded.sort
  returning * into r;
  return r.id;
end $$;

create or replace function public.pts_budget_set(p_unit uuid, p_year int, p_points int) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr(); prev int;
begin
  select points into prev from pts.budgets where unit_id = p_unit and year = p_year;
  if p_points is null then
    delete from pts.budgets where unit_id = p_unit and year = p_year;
  else
    if p_points < 0 then raise exception 'A budget cannot be below zero.'; end if;
    insert into pts.budgets (unit_id, year, points) values (p_unit, p_year, p_points) on conflict (unit_id, year) do update set points = excluded.points;
  end if;
  perform audit.write('pts.budgets', p_unit || '/' || p_year, case when p_points is null then 'delete' when prev is null then 'insert' else 'update' end,
    case when prev is null then null else jsonb_build_object('points', prev) end, case when p_points is null then null else jsonb_build_object('points', p_points) end);
end $$;

-- HR approves or turns down a request. Extra leave goes straight into the person's leave allowance for this year.
create or replace function public.pts_decide(p_id uuid, p_ok boolean, p_note text) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr(); x pts.redemptions; r pts.rewards; u uuid; yr int := extract(year from app.pts_today())::int; bud int; used int; base numeric;
begin
  select * into x from pts.redemptions where id = p_id for update;
  if x.id is null then raise exception 'Request not found.'; end if;
  if x.status <> 'pending' then raise exception 'This request was already decided.'; end if;
  if x.employee_id = me then raise exception 'Nobody decides their own request.' using errcode = '42501'; end if;
  if not p_ok then
    if coalesce(trim(p_note), '') = '' then raise exception 'Say why it is turned down.'; end if;
    update pts.redemptions set status = 'rejected', decided_by = me, decided_at = now(), decision_note = trim(p_note) where id = p_id;
    insert into pts.ledger (employee_id, kind, delta, source, ref, note, created_by) values (x.employee_id, 'spend', x.points, 'refund', 'red:' || x.id, 'Turned down: ' || x.reward_name, me);
    return;
  end if;
  select * into r from pts.rewards where id = x.reward_id for update;
  select unit_id into u from people.employees where id = x.employee_id;
  select points into bud from pts.budgets where unit_id = u and year = yr;
  if bud is not null then
    select coalesce(sum(y.points), 0) into used from pts.redemptions y join people.employees e on e.id = y.employee_id
     where e.unit_id = u and y.status = 'approved' and extract(year from y.decided_at at time zone 'Asia/Bangkok') = yr;
    if used + x.points > bud then raise exception 'This would go over the unit''s points budget for %.', yr; end if;
  end if;
  if r.stock is not null then
    if r.stock <= 0 then raise exception 'This reward has run out.'; end if;
    update pts.rewards set stock = stock - 1 where id = r.id;
  end if;
  if r.kind = 'leave' then
    select coalesce(a.days, t.annual_days, 0) into base from people.leave_types t
      left join people.leave_allowances a on a.employee_id = x.employee_id and a.year = yr and a.leave_type = t.code where t.code = r.leave_type;
    insert into people.leave_allowances (employee_id, year, leave_type, days) values (x.employee_id, yr, r.leave_type, coalesce(base, 0) + r.leave_days)
    on conflict (employee_id, year, leave_type) do update set days = excluded.days;
  end if;
  update pts.redemptions set status = 'approved', decided_by = me, decided_at = now(), decision_note = nullif(trim(p_note), '') where id = p_id;
end $$;

-- HR corrects a balance, with a reason. Never their own.
create or replace function public.pts_adjust(p_emp uuid, p_points int, p_reason text) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr();
begin
  if p_emp = me then raise exception 'Nobody can change their own points.' using errcode = '42501'; end if;
  if p_points is null or p_points = 0 or abs(p_points) > 10000 then raise exception 'Give a number of points between -10000 and 10000.'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Give the reason.'; end if;
  insert into pts.ledger (employee_id, kind, delta, source, ref, note, created_by, expires_on)
  values (p_emp, 'earn', p_points, 'adjust', 'adj:' || gen_random_uuid(), trim(p_reason), me,
    case when p_points > 0 then (app.pts_today() + make_interval(months => coalesce((select (data ->> 'expiry_months')::int from pts.settings where id = 1), 12)))::date end);
  perform audit.write('pts.ledger', p_emp::text, 'adjust', null, jsonb_build_object('points', p_points, 'reason', trim(p_reason)));
end $$;

create or replace function public.pts_person(p_emp uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.is_hr() then raise exception 'Only HR can see this.' using errcode = '42501'; end if;
  return jsonb_build_object('balance', app.pts_balance(p_emp),
    'history', (select coalesce(jsonb_agg(jsonb_build_object('kind', l.kind, 'delta', l.delta, 'source', l.source, 'note', l.note, 'at', l.created_at, 'expires_on', l.expires_on,
      'by', app.person_name(l.created_by)) order by l.created_at desc), '[]') from (select * from pts.ledger where employee_id = p_emp order by created_at desc limit 200) l));
end $$;

revoke all on function app.pts_balance(uuid), app.pts_on(), app.pts_today() from public, anon;
revoke all on function public.pts_me(), public.pts_redeem(uuid, text), public.pts_cancel(uuid), public.pts_recognise(uuid, int, text), public.pts_admin(),
  public.pts_settings_save(jsonb), public.pts_reward_save(jsonb), public.pts_budget_set(uuid, int, int), public.pts_decide(uuid, boolean, text),
  public.pts_adjust(uuid, int, text), public.pts_person(uuid) from public, anon;
grant execute on function public.pts_me(), public.pts_redeem(uuid, text), public.pts_cancel(uuid), public.pts_recognise(uuid, int, text), public.pts_admin(),
  public.pts_settings_save(jsonb), public.pts_reward_save(jsonb), public.pts_budget_set(uuid, int, int), public.pts_decide(uuid, boolean, text),
  public.pts_adjust(uuid, int, text), public.pts_person(uuid) to authenticated;
