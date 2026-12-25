-- Facility part 3: stock (polo shirts by size, stationery, other supplies).
-- Balances come from stock moves per store (a store is a site). Staff ask for items; Facility hands them out.

create table ops.stock_items (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  name       text not null,
  name_th    text,
  category   text not null default 'stationery' check (category in ('uniform', 'stationery', 'cleaning', 'other')),
  variant    text,                       -- size or colour, e.g. M, XL
  unit       text not null default 'pcs',
  min_qty    integer not null default 0 check (min_qty >= 0),
  can_request boolean not null default true,
  active     boolean not null default true,
  note       text,
  created_at timestamptz not null default now()
);

create sequence ops.stock_request_no;
create table ops.stock_requests (
  id           uuid primary key,          -- the phone makes the id, so a resend never doubles
  ref          text not null unique default 'SR-' || lpad(nextval('ops.stock_request_no')::text, 5, '0'),
  employee_id  uuid not null references people.employees(id),
  site_id      uuid not null references ops.sites(id),
  status       text not null default 'pending' check (status in ('pending', 'issued', 'rejected', 'cancelled')),
  note         text,
  reason       text,                      -- why it was turned down
  created_by   uuid not null references people.employees(id),
  created_at   timestamptz not null default now(),
  handled_by   uuid references people.employees(id),
  handled_at   timestamptz
);
create index on ops.stock_requests (status) where status = 'pending';
create index on ops.stock_requests (employee_id);

create table ops.stock_request_lines (
  id         uuid primary key default gen_random_uuid(),
  request_id uuid not null references ops.stock_requests(id) on delete cascade,
  item_id    uuid not null references ops.stock_items(id),
  qty        integer not null check (qty > 0),
  issued_qty integer not null default 0 check (issued_qty >= 0)
);
create index on ops.stock_request_lines (request_id);

create table ops.stock_moves (
  id          uuid primary key default gen_random_uuid(),
  item_id     uuid not null references ops.stock_items(id),
  site_id     uuid not null references ops.sites(id),
  qty         integer not null check (qty <> 0),   -- plus comes in, minus goes out
  kind        text not null check (kind in ('in', 'out', 'issue', 'adjust', 'transfer')),
  request_id  uuid references ops.stock_requests(id) on delete set null,
  employee_id uuid references people.employees(id), -- who received it
  note        text,
  created_by  uuid not null references people.employees(id),
  created_at  timestamptz not null default now()
);
create index on ops.stock_moves (item_id, site_id);
create index on ops.stock_moves (created_at desc);

alter table ops.stock_items enable row level security;
alter table ops.stock_requests enable row level security;
alter table ops.stock_request_lines enable row level security;
alter table ops.stock_moves enable row level security;

create policy read_items on ops.stock_items for select to authenticated using (true);
create policy read_sr on ops.stock_requests for select to authenticated
  using ((select app.is_fac()) or employee_id = (select app.me()) or created_by = (select app.me()));
create policy read_srl on ops.stock_request_lines for select to authenticated
  using (exists (select 1 from ops.stock_requests r where r.id = request_id));
create policy read_moves on ops.stock_moves for select to authenticated
  using ((select app.is_fac()) or employee_id = (select app.me()));

create trigger track after insert or update or delete on ops.stock_items for each row execute function audit.track();
create trigger track after insert or update or delete on ops.stock_requests for each row execute function audit.track();
create trigger track after insert or update or delete on ops.stock_moves for each row execute function audit.track();

-- balance of one item in one store
create or replace function app.stock_on_hand(p_item uuid, p_site uuid) returns integer
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(qty), 0)::int from ops.stock_moves where item_id = p_item and site_id = p_site;
$$;

-- views
create view public.stock_items with (security_invoker = true) as
  select i.*, case when app.is_fac() then (select coalesce(sum(m.qty), 0)::int from ops.stock_moves m where m.item_id = i.id) end as on_hand
  from ops.stock_items i;

create view public.stock_levels with (security_invoker = true) as
  select m.item_id, i.code item_code, i.name item_name, i.name_th item_name_th, i.variant, i.unit, i.category, i.min_qty,
         m.site_id, s.code site_code, s.name site_name, sum(m.qty)::int on_hand, max(m.created_at) last_move
  from ops.stock_moves m join ops.stock_items i on i.id = m.item_id join ops.sites s on s.id = m.site_id
  group by m.item_id, i.code, i.name, i.name_th, i.variant, i.unit, i.category, i.min_qty, m.site_id, s.code, s.name;

create view public.stock_moves with (security_invoker = true) as
  select m.*, i.code item_code, i.name item_name, i.variant, i.unit, s.code site_code, s.name site_name,
         r.ref request_ref, (app.emp_brief(m.employee_id)).full_name employee_name, app.person_name(m.created_by) created_by_name
  from ops.stock_moves m join ops.stock_items i on i.id = m.item_id join ops.sites s on s.id = m.site_id
  left join ops.stock_requests r on r.id = m.request_id;

create view public.stock_requests with (security_invoker = true) as
  select r.*, s.code site_code, s.name site_name, (app.emp_brief(r.employee_id)).full_name employee_name,
         app.person_name(r.handled_by) handled_by_name,
         coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'item_id', l.item_id, 'code', i.code, 'name', i.name, 'name_th', i.name_th,
                   'variant', i.variant, 'unit', i.unit, 'qty', l.qty, 'issued_qty', l.issued_qty) order by i.name, i.variant)
                   from ops.stock_request_lines l join ops.stock_items i on i.id = l.item_id where l.request_id = r.id), '[]') lines
  from ops.stock_requests r join ops.sites s on s.id = r.site_id;

grant select on public.stock_items, public.stock_levels, public.stock_moves, public.stock_requests to authenticated;

-- items
create or replace function public.stock_item_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r ops.stock_items;
begin
  perform app.need_fac();
  if coalesce(trim(p->>'code'), '') = '' or coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the item a code and a name.'; end if;
  insert into ops.stock_items (id, code, name, name_th, category, variant, unit, min_qty, can_request, active, note)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), upper(trim(p->>'code')), trim(p->>'name'), nullif(trim(p->>'name_th'), ''),
          coalesce(nullif(p->>'category', ''), 'stationery'), nullif(trim(p->>'variant'), ''), coalesce(nullif(trim(p->>'unit'), ''), 'pcs'),
          coalesce(nullif(p->>'min_qty', '')::int, 0), coalesce((p->>'can_request')::boolean, true), coalesce((p->>'active')::boolean, true),
          nullif(trim(p->>'note'), ''))
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th, category = excluded.category,
    variant = excluded.variant, unit = excluded.unit, min_qty = excluded.min_qty, can_request = excluded.can_request,
    active = excluded.active, note = excluded.note
  returning * into r;
  return to_jsonb(r);
exception when unique_violation then raise exception 'Another item already has the code %.', upper(trim(p->>'code'));
end $$;

-- stock coming in (a delivery) or counted again
create or replace function public.stock_receive(p_item uuid, p_site uuid, p_qty integer, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac();
begin
  if coalesce(p_qty, 0) <= 0 then raise exception 'Enter how many came in.'; end if;
  insert into ops.stock_moves (item_id, site_id, qty, kind, note, created_by) values (p_item, p_site, p_qty, 'in', nullif(trim(p_note), ''), me);
end $$;

create or replace function public.stock_count(p_item uuid, p_site uuid, p_counted integer, p_note text) returns integer
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); diff integer;
begin
  if p_counted is null or p_counted < 0 then raise exception 'Enter the number counted.'; end if;
  perform pg_advisory_xact_lock(hashtext(p_item::text || p_site::text));
  diff := p_counted - app.stock_on_hand(p_item, p_site);
  if diff <> 0 then
    if coalesce(trim(p_note), '') = '' then raise exception 'Say why the count is different.'; end if;
    insert into ops.stock_moves (item_id, site_id, qty, kind, note, created_by) values (p_item, p_site, diff, 'adjust', trim(p_note), me);
  end if;
  return diff;
end $$;

create or replace function public.stock_transfer(p_item uuid, p_from uuid, p_to uuid, p_qty integer, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac();
begin
  if p_from = p_to then raise exception 'Choose two different stores.'; end if;
  if coalesce(p_qty, 0) <= 0 then raise exception 'Enter how many to move.'; end if;
  perform pg_advisory_xact_lock(hashtext(p_item::text || p_from::text));
  if app.stock_on_hand(p_item, p_from) < p_qty then raise exception 'Only % in that store.', app.stock_on_hand(p_item, p_from); end if;
  insert into ops.stock_moves (item_id, site_id, qty, kind, note, created_by) values
    (p_item, p_from, -p_qty, 'transfer', nullif(trim(p_note), ''), me), (p_item, p_to, p_qty, 'transfer', nullif(trim(p_note), ''), me);
end $$;

-- staff ask for supplies; Facility may also ask on someone's behalf
create or replace function public.stock_request(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); emp uuid; rid uuid := coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()); l jsonb; it ops.stock_items; n int := 0;
begin
  if me is null then raise exception 'Sign in first.'; end if;
  if exists (select 1 from ops.stock_requests where id = rid) then
    return (select to_jsonb(r) from ops.stock_requests r where r.id = rid);  -- sent twice from a phone
  end if;
  emp := coalesce(nullif(p->>'employee_id', '')::uuid, me);
  if emp <> me and not app.is_fac() then raise exception 'You can only ask for yourself.'; end if;
  if nullif(p->>'site_id', '') is null then raise exception 'Choose where to collect.'; end if;
  insert into ops.stock_requests (id, employee_id, site_id, note, created_by)
  values (rid, emp, (p->>'site_id')::uuid, nullif(trim(p->>'note'), ''), me);
  for l in select * from jsonb_array_elements(coalesce(p->'lines', '[]')) loop
    select * into it from ops.stock_items where id = (l->>'item_id')::uuid;
    if it.id is null or not it.active or (not it.can_request and not app.is_fac()) then raise exception 'One of the items cannot be requested.'; end if;
    if coalesce((l->>'qty')::int, 0) <= 0 then raise exception 'Enter how many of %.', it.name; end if;
    if coalesce((l->>'qty')::int, 0) > 500 then raise exception 'Ask for at most 500 of %.', it.name; end if;
    insert into ops.stock_request_lines (request_id, item_id, qty) values (rid, it.id, (l->>'qty')::int);
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'Add at least one item.'; end if;
  return (select to_jsonb(r) from ops.stock_requests r where r.id = rid);
end $$;

create or replace function public.stock_request_cancel(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update ops.stock_requests set status = 'cancelled', handled_at = now(), handled_by = app.me()
   where id = p_id and status = 'pending' and (employee_id = app.me() or created_by = app.me() or app.is_fac());
  if not found then raise exception 'Only a waiting request can be cancelled.'; end if;
end $$;

-- hand out: p_lines = [{id: line id, qty}] ; a missing line means the full amount
create or replace function public.stock_issue(p_id uuid, p_lines jsonb, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); r ops.stock_requests; l ops.stock_request_lines; q int; have int; it ops.stock_items; total int := 0;
begin
  select * into r from ops.stock_requests where id = p_id for update;
  if r.id is null or r.status <> 'pending' then raise exception 'This request is not waiting.'; end if;
  for l in select * from ops.stock_request_lines where request_id = p_id loop
    q := coalesce((select (x->>'qty')::int from jsonb_array_elements(coalesce(p_lines, '[]')) x where (x->>'id')::uuid = l.id), l.qty);
    if q < 0 or q > l.qty then raise exception 'Hand out between 0 and the amount asked for.'; end if;
    if q > 0 then
      perform pg_advisory_xact_lock(hashtext(l.item_id::text || r.site_id::text));
      have := app.stock_on_hand(l.item_id, r.site_id);
      if have < q then select * into it from ops.stock_items where id = l.item_id;
        raise exception 'Only % of % % in this store.', have, it.name, coalesce(it.variant, ''); end if;
      insert into ops.stock_moves (item_id, site_id, qty, kind, request_id, employee_id, note, created_by)
      values (l.item_id, r.site_id, -q, 'issue', r.id, r.employee_id, nullif(trim(p_note), ''), me);
    end if;
    update ops.stock_request_lines set issued_qty = q where id = l.id;
    total := total + q;
  end loop;
  if total = 0 then raise exception 'Nothing to hand out. Turn the request down instead.'; end if;
  update ops.stock_requests set status = 'issued', handled_by = me, handled_at = now(), note = coalesce(note || ' · ', '') || nullif(trim(p_note), '') where id = p_id;
end $$;

create or replace function public.stock_reject(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac();
begin
  if coalesce(trim(p_reason), '') = '' then raise exception 'Say why, so the person knows.'; end if;
  update ops.stock_requests set status = 'rejected', reason = trim(p_reason), handled_by = me, handled_at = now() where id = p_id and status = 'pending';
  if not found then raise exception 'This request is not waiting.'; end if;
end $$;

-- items at or under their minimum (counted across all stores)
create or replace function public.stock_low() returns table (item_id uuid, code text, name text, variant text, unit text, min_qty int, on_hand int)
language sql stable security definer set search_path = '' as $$
  select i.id, i.code, i.name, i.variant, i.unit, i.min_qty, coalesce(sum(m.qty), 0)::int
  from ops.stock_items i left join ops.stock_moves m on m.item_id = i.id
  where i.active and i.min_qty > 0 and app.is_fac()
  group by i.id having coalesce(sum(m.qty), 0) <= i.min_qty order by i.name, i.variant;
$$;

revoke execute on function app.stock_on_hand(uuid, uuid) from public, anon;
revoke execute on function public.stock_item_save(jsonb), public.stock_receive(uuid, uuid, integer, text), public.stock_count(uuid, uuid, integer, text),
  public.stock_transfer(uuid, uuid, uuid, integer, text), public.stock_request(jsonb), public.stock_request_cancel(uuid),
  public.stock_issue(uuid, jsonb, text), public.stock_reject(uuid, text), public.stock_low() from public, anon;
grant execute on function app.stock_on_hand(uuid, uuid) to authenticated;
grant execute on function public.stock_item_save(jsonb), public.stock_receive(uuid, uuid, integer, text), public.stock_count(uuid, uuid, integer, text),
  public.stock_transfer(uuid, uuid, uuid, integer, text), public.stock_request(jsonb), public.stock_request_cancel(uuid),
  public.stock_issue(uuid, jsonb, text), public.stock_reject(uuid, text), public.stock_low() to authenticated;

-- Admin > Clear data covers stock too
create or replace function app.clear_groups()
returns table (key text, area text, label text, label_th text, tables text[], needs text[], master boolean, ord int)
language sql immutable set search_path = '' as $$
  values
  ('attendance', 'People', 'Time attendance (clock in and out)', 'การลงเวลาเข้าออกงาน', array['ops.punches'], '{}'::text[], false, 1),
  ('leave', 'People', 'Leave requests', 'ใบลา', array['people.leave_requests'], '{}', false, 2),
  ('requests', 'People', 'Change requests and attendance fixes', 'คำขอแก้ไขข้อมูลและแก้ไขเวลา', array['people.change_requests'], '{}', false, 3),
  ('lifecycle', 'People', 'Joining and leaving checklist tasks', 'งานตามรายการตรวจเข้างานและออกงาน', array['people.lifecycle_tasks'], '{}', false, 4),
  ('field_log', 'Field app', 'Daily log, incidents and photos', 'บันทึกประจำวัน เหตุการณ์ และรูปถ่าย', array['ops.photos', 'ops.log_entries', 'ops.incidents'], '{}', false, 5),
  ('jobs', 'Maintenance', 'Maintenance jobs', 'งานซ่อมบำรุง', array['ops.work_orders'], '{}', false, 6),
  ('plans', 'Maintenance', 'Maintenance plans and checklists', 'แผนบำรุงรักษาและรายการตรวจ', array['ops.pm_plans', 'ops.checklists'], '{}', false, 7),
  ('asset_moves', 'Assets', 'Asset handovers and asset counts', 'การส่งมอบและการตรวจนับทรัพย์สิน', array['ops.asset_count_lines', 'ops.asset_counts', 'ops.asset_handovers'], '{}', false, 8),
  ('it_access', 'IT', 'Access requests, granted access and access reviews', 'คำขอสิทธิ์ สิทธิ์ที่ได้รับ และการทบทวนสิทธิ์', array['ops.access_review_items', 'ops.access_reviews', 'ops.system_access', 'ops.access_requests'], '{}', false, 9),
  ('visitors', 'Facility', 'Visitors', 'ผู้มาติดต่อ', array['ops.visitors'], '{}', false, 10),
  ('keys', 'Facility', 'Key cards and keys, with who held them', 'คีย์การ์ดและกุญแจ พร้อมประวัติผู้ถือ', array['ops.key_issues', 'ops.keys'], '{}', false, 11),
  ('patrols', 'Facility', 'Patrol checkpoints, routes and scans', 'จุดตรวจ เส้นทาง และการสแกนตรวจตรา', array['ops.patrol_scans', 'ops.patrol_routes', 'ops.checkpoints'], '{}', false, 12),
  ('stock', 'Facility', 'Stock requests and stock in and out (balances go to 0)', 'คำขอเบิกและการรับจ่ายพัสดุ (ยอดคงเหลือเป็น 0)', array['ops.stock_moves', 'ops.stock_request_lines', 'ops.stock_requests'], '{}', false, 13),
  ('stock_items', 'Master data', 'Stock items (polo shirts, stationery and others)', 'รายการพัสดุ (เสื้อโปโล เครื่องเขียน และอื่นๆ)', array['ops.stock_items'], array['stock'], true, 14),
  ('assets', 'Master data', 'Asset register (equipment and systems)', 'ทะเบียนทรัพย์สิน (อุปกรณ์และระบบ)', array['ops.assets'], array['asset_moves', 'it_access', 'plans'], true, 15),
  ('asset_groups', 'Master data', 'Asset groups and their teams', 'กลุ่มทรัพย์สินและทีม', array['ops.asset_group_members', 'ops.asset_groups'], array['assets', 'asset_moves', 'it_access', 'plans'], true, 16)
$$;

create or replace function app.clear_order()
returns text[] language sql immutable set search_path = '' as $$
  select array['ops.punches', 'people.leave_requests', 'people.change_requests', 'people.lifecycle_tasks',
    'ops.photos', 'ops.log_entries', 'ops.incidents', 'ops.work_orders', 'ops.pm_plans', 'ops.checklists',
    'ops.asset_count_lines', 'ops.asset_counts', 'ops.asset_handovers',
    'ops.access_review_items', 'ops.access_reviews', 'ops.system_access', 'ops.access_requests',
    'ops.visitors', 'ops.key_issues', 'ops.keys', 'ops.patrol_scans', 'ops.patrol_routes', 'ops.checkpoints',
    'ops.stock_moves', 'ops.stock_request_lines', 'ops.stock_requests', 'ops.stock_items',
    'ops.assets', 'ops.asset_group_members', 'ops.asset_groups'];
$$;

create or replace function public.admin_clear_data(p_groups text[], p_confirm text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare gs text[]; t text; n bigint; done jsonb := '{}'; total bigint := 0;
begin
  perform app.need_clear();
  if coalesce(p_confirm, '') <> 'DELETE' then raise exception 'Type DELETE to confirm.'; end if;
  if coalesce(array_length(p_groups, 1), 0) = 0 then raise exception 'Choose what to clear.'; end if;
  gs := app.clear_expand(p_groups);
  for t in select x from unnest(app.clear_order()) with ordinality u(x, i)
           where x in (select unnest(g.tables) from app.clear_groups() g where g.key = any (gs)) order by i loop
    execute format('delete from %s', t);
    get diagnostics n = row_count;
    done := done || jsonb_build_object(t, n); total := total + n;
  end loop;
  if not exists (select 1 from ops.work_orders) then perform setval('ops.wo_seq', 1, false); end if;
  if not exists (select 1 from ops.incidents) then perform setval('ops.inc_seq', 1, false); end if;
  if not exists (select 1 from ops.access_requests) then perform setval('ops.access_request_no', 1, false); end if;
  if not exists (select 1 from ops.access_reviews) then perform setval('ops.access_review_no', 1, false); end if;
  if not exists (select 1 from ops.visitors) then perform setval('ops.visitor_no', 1, false); end if;
  if not exists (select 1 from ops.stock_requests) then perform setval('ops.stock_request_no', 1, false); end if;
  perform audit.write('app.clear_data', 'clear', 'clear', null, jsonb_build_object('groups', gs, 'rows', done, 'total', total));
  return jsonb_build_object('groups', gs, 'rows', done, 'total', total);
end $$;

-- the views read the tables as the signed-in person (row rules above decide what they see)
grant usage on schema ops to authenticated;
grant select on ops.stock_items, ops.stock_requests, ops.stock_request_lines, ops.stock_moves to authenticated;
