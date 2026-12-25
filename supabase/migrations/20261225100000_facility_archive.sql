-- Facility part 4: archive boxes. Numbered boxes with a QR sticker, kept at a site, room and shelf, with a contents list
-- and a destroy date. Boxes can be lent out and returned. Destroying needs a second person's approval, and the
-- destruction record is sent to eGRC as an event.
create sequence ops.archive_box_no;
create table ops.archive_boxes (
  id            uuid primary key default gen_random_uuid(),
  code          text not null unique default 'AB-' || lpad(nextval('ops.archive_box_no')::text, 5, '0'),
  title         text not null,
  unit_id       uuid references people.units(id),
  site_id       uuid references ops.sites(id),
  room          text,
  shelf         text,
  contents      text,
  doc_from      date,
  doc_to        date,
  destroy_after date,
  status        text not null default 'stored' check (status in ('stored', 'out', 'destroyed')),
  note          text,
  created_by    uuid not null references people.employees(id),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index on ops.archive_boxes (destroy_after) where status <> 'destroyed';

create table ops.archive_loans (
  id          uuid primary key default gen_random_uuid(),
  box_id      uuid not null references ops.archive_boxes(id) on delete cascade,
  employee_id uuid not null references people.employees(id),
  out_at      timestamptz not null default now(),
  out_by      uuid not null references people.employees(id),
  due_back    date,
  returned_at timestamptz,
  returned_to uuid references people.employees(id),
  note        text
);
create unique index archive_one_open_loan on ops.archive_loans (box_id) where returned_at is null;

create table ops.archive_destroy (
  id           uuid primary key default gen_random_uuid(),
  box_id       uuid not null references ops.archive_boxes(id) on delete cascade,
  status       text not null default 'waiting' check (status in ('waiting', 'approved', 'rejected', 'done')),
  reason       text not null,
  requested_by uuid not null references people.employees(id),
  requested_at timestamptz not null default now(),
  decided_by   uuid references people.employees(id),
  decided_at   timestamptz,
  decision_note text,
  method       text,
  witness      text,
  destroyed_on date,
  done_by      uuid references people.employees(id),
  done_at      timestamptz
);
create unique index archive_one_open_destroy on ops.archive_destroy (box_id) where status in ('waiting', 'approved');

alter table ops.archive_boxes enable row level security;
alter table ops.archive_loans enable row level security;
alter table ops.archive_destroy enable row level security;
create policy read_boxes on ops.archive_boxes for select to authenticated
  using ((select app.is_fac()) or exists (select 1 from ops.archive_loans l where l.box_id = id and l.employee_id = (select app.me()) and l.returned_at is null));
create policy read_loans on ops.archive_loans for select to authenticated using ((select app.is_fac()) or employee_id = (select app.me()));
create policy read_destroy on ops.archive_destroy for select to authenticated using ((select app.is_fac()));
grant select on ops.archive_boxes, ops.archive_loans, ops.archive_destroy to authenticated;
create trigger track after insert or update or delete on ops.archive_boxes for each row execute function audit.track();
create trigger track after insert or update or delete on ops.archive_loans for each row execute function audit.track();
create trigger track after insert or update or delete on ops.archive_destroy for each row execute function audit.track();
create trigger touch before update on ops.archive_boxes for each row execute function app.touch();

create view public.archive_boxes with (security_invoker = true) as
  select b.*, s.code site_code, s.name site_name, u.name unit_name,
    l.id loan_id, l.employee_id holder_id, (app.emp_brief(l.employee_id)).full_name holder_name, l.out_at, l.due_back,
    d.id destroy_id, d.status destroy_status, d.requested_by destroy_requested_by, app.person_name(d.requested_by) destroy_requested_by_name,
    d.reason destroy_reason, d.requested_at destroy_requested_at, app.person_name(d.decided_by) destroy_decided_by_name,
    (select max(x.destroyed_on) from ops.archive_destroy x where x.box_id = b.id and x.status = 'done') destroyed_on
  from ops.archive_boxes b left join ops.sites s on s.id = b.site_id left join people.units u on u.id = b.unit_id
  left join ops.archive_loans l on l.box_id = b.id and l.returned_at is null
  left join ops.archive_destroy d on d.box_id = b.id and d.status in ('waiting', 'approved');
create view public.archive_loans with (security_invoker = true) as
  select l.*, b.code box_code, b.title box_title, (app.emp_brief(l.employee_id)).full_name employee_name,
    app.person_name(l.out_by) out_by_name, app.person_name(l.returned_to) returned_to_name
  from ops.archive_loans l join ops.archive_boxes b on b.id = l.box_id;
create view public.archive_destroy with (security_invoker = true) as
  select d.*, b.code box_code, b.title box_title, app.person_name(d.requested_by) requested_by_name,
    app.person_name(d.decided_by) decided_by_name, app.person_name(d.done_by) done_by_name
  from ops.archive_destroy d join ops.archive_boxes b on b.id = d.box_id;
grant select on public.archive_boxes, public.archive_loans, public.archive_destroy to authenticated;

create or replace function public.box_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); r ops.archive_boxes; bid uuid := nullif(p->>'id', '')::uuid;
begin
  if coalesce(trim(p->>'title'), '') = '' then raise exception 'Give the box a title.'; end if;
  if nullif(p->>'doc_from', '') is not null and nullif(p->>'doc_to', '') is not null and (p->>'doc_to')::date < (p->>'doc_from')::date then
    raise exception 'The documents'' end date is before the start date.'; end if;
  if bid is not null and exists (select 1 from ops.archive_boxes where id = bid and status = 'destroyed') then
    raise exception 'A destroyed box cannot be changed.'; end if;
  if bid is null then
    insert into ops.archive_boxes (title, unit_id, site_id, room, shelf, contents, doc_from, doc_to, destroy_after, note, created_by)
    values (trim(p->>'title'), nullif(p->>'unit_id', '')::uuid, nullif(p->>'site_id', '')::uuid, nullif(trim(p->>'room'), ''), nullif(trim(p->>'shelf'), ''),
      nullif(trim(p->>'contents'), ''), nullif(p->>'doc_from', '')::date, nullif(p->>'doc_to', '')::date, nullif(p->>'destroy_after', '')::date,
      nullif(trim(p->>'note'), ''), me) returning * into r;
  else
    update ops.archive_boxes set title = trim(p->>'title'), unit_id = nullif(p->>'unit_id', '')::uuid, site_id = nullif(p->>'site_id', '')::uuid,
      room = nullif(trim(p->>'room'), ''), shelf = nullif(trim(p->>'shelf'), ''), contents = nullif(trim(p->>'contents'), ''),
      doc_from = nullif(p->>'doc_from', '')::date, doc_to = nullif(p->>'doc_to', '')::date, destroy_after = nullif(p->>'destroy_after', '')::date,
      note = nullif(trim(p->>'note'), '') where id = bid returning * into r;
    if r.id is null then raise exception 'Box not found.'; end if;
  end if;
  return to_jsonb(r);
end $$;

create or replace function public.box_lend(p_box uuid, p_employee uuid, p_due date, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); b ops.archive_boxes;
begin
  select * into b from ops.archive_boxes where id = p_box for update;
  if b.id is null or b.status <> 'stored' then raise exception 'Only a box in storage can be lent.'; end if;
  if p_employee is null then raise exception 'Choose who takes the box.'; end if;
  if exists (select 1 from ops.archive_destroy where box_id = p_box and status in ('waiting', 'approved')) then
    raise exception 'This box is waiting to be destroyed.'; end if;
  insert into ops.archive_loans (box_id, employee_id, out_by, due_back, note) values (p_box, p_employee, me, p_due, nullif(trim(p_note), ''));
  update ops.archive_boxes set status = 'out' where id = p_box;
end $$;

create or replace function public.box_return(p_box uuid, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac();
begin
  update ops.archive_loans set returned_at = now(), returned_to = me, note = coalesce(note || ' · ', '') || nullif(trim(p_note), '')
   where box_id = p_box and returned_at is null;
  if not found then raise exception 'This box is not out.'; end if;
  update ops.archive_boxes set status = 'stored' where id = p_box;
end $$;

create or replace function public.box_destroy_request(p_box uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); b ops.archive_boxes;
begin
  select * into b from ops.archive_boxes where id = p_box;
  if b.id is null or b.status <> 'stored' then raise exception 'Only a box in storage can be put forward for destruction.'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Say why the box can be destroyed, for example its keeping period has ended.'; end if;
  insert into ops.archive_destroy (box_id, reason, requested_by) values (p_box, trim(p_reason), me);
exception when unique_violation then raise exception 'This box already waits to be destroyed.';
end $$;

-- a second person approves or turns down; the person who asked cannot decide
create or replace function public.box_destroy_decide(p_id uuid, p_approve boolean, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); d ops.archive_destroy;
begin
  select * into d from ops.archive_destroy where id = p_id for update;
  if d.id is null or d.status <> 'waiting' then raise exception 'This request is not waiting for a decision.'; end if;
  if d.requested_by = me then raise exception 'Someone other than the person who asked has to approve this.'; end if;
  if not p_approve and coalesce(trim(p_note), '') = '' then raise exception 'Say why it is turned down.'; end if;
  update ops.archive_destroy set status = case when p_approve then 'approved' else 'rejected' end, decided_by = me, decided_at = now(),
    decision_note = nullif(trim(p_note), '') where id = p_id;
end $$;

-- after approval: record how and when the box was destroyed; the record goes to eGRC
create or replace function public.box_destroyed(p_id uuid, p_method text, p_witness text, p_on date) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); d ops.archive_destroy; b ops.archive_boxes;
begin
  select * into d from ops.archive_destroy where id = p_id for update;
  if d.id is null or d.status <> 'approved' then raise exception 'Only an approved destruction can be recorded.'; end if;
  if coalesce(trim(p_method), '') = '' then raise exception 'Say how it was destroyed, for example shredded by the vendor.'; end if;
  if p_on is null or p_on > (now() at time zone 'Asia/Bangkok')::date then raise exception 'Give the date it was destroyed (not in the future).'; end if;
  update ops.archive_destroy set status = 'done', method = trim(p_method), witness = nullif(trim(p_witness), ''), destroyed_on = p_on,
    done_by = me, done_at = now() where id = p_id;
  update ops.archive_boxes set status = 'destroyed' where id = d.box_id returning * into b;
  insert into outbox.events (type, source, subject, data) values ('facility.box.destroyed', 'facility',
    jsonb_build_object('box_id', b.id, 'code', b.code),
    jsonb_build_object('code', b.code, 'title', b.title, 'unit', (select name from people.units where id = b.unit_id),
      'site', (select code from ops.sites where id = b.site_id), 'contents', b.contents, 'doc_from', b.doc_from, 'doc_to', b.doc_to,
      'destroy_after', b.destroy_after, 'reason', d.reason, 'requested_by', app.person_name(d.requested_by), 'requested_at', app.iso(d.requested_at),
      'approved_by', app.person_name(d.decided_by), 'approved_at', app.iso(d.decided_at), 'method', trim(p_method),
      'witness', nullif(trim(p_witness), ''), 'destroyed_on', p_on, 'recorded_by', app.person_name(me)));
end $$;

-- open a box by its number (from the QR sticker "AB:AB-00001" or typed)
create or replace function public.box_lookup(p_code text) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from ops.archive_boxes where app.is_fac() and code = upper(trim(regexp_replace(p_code, '^AB:', '', 'i')));
$$;

revoke execute on function public.box_save(jsonb), public.box_lend(uuid, uuid, date, text), public.box_return(uuid, text),
  public.box_destroy_request(uuid, text), public.box_destroy_decide(uuid, boolean, text), public.box_destroyed(uuid, text, text, date),
  public.box_lookup(text) from public, anon;
grant execute on function public.box_save(jsonb), public.box_lend(uuid, uuid, date, text), public.box_return(uuid, text),
  public.box_destroy_request(uuid, text), public.box_destroy_decide(uuid, boolean, text), public.box_destroyed(uuid, text, text, date),
  public.box_lookup(text) to authenticated;

-- Admin > Clear data covers archive boxes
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
  ('archive', 'Facility', 'Archive boxes, loans and destruction records', 'กล่องเอกสาร การยืม และบันทึกการทำลาย', array['ops.archive_loans', 'ops.archive_destroy', 'ops.archive_boxes'], '{}', false, 14),
  ('stock_items', 'Master data', 'Stock items (polo shirts, stationery and others)', 'รายการพัสดุ (เสื้อโปโล เครื่องเขียน และอื่นๆ)', array['ops.stock_items'], array['stock'], true, 15),
  ('assets', 'Master data', 'Asset register (equipment and systems)', 'ทะเบียนทรัพย์สิน (อุปกรณ์และระบบ)', array['ops.assets'], array['asset_moves', 'it_access', 'plans'], true, 16),
  ('asset_groups', 'Master data', 'Asset groups and their teams', 'กลุ่มทรัพย์สินและทีม', array['ops.asset_group_members', 'ops.asset_groups'], array['assets', 'asset_moves', 'it_access', 'plans'], true, 17)
$$;

create or replace function app.clear_order()
returns text[] language sql immutable set search_path = '' as $$
  select array['ops.punches', 'people.leave_requests', 'people.change_requests', 'people.lifecycle_tasks',
    'ops.photos', 'ops.log_entries', 'ops.incidents', 'ops.work_orders', 'ops.pm_plans', 'ops.checklists',
    'ops.asset_count_lines', 'ops.asset_counts', 'ops.asset_handovers',
    'ops.access_review_items', 'ops.access_reviews', 'ops.system_access', 'ops.access_requests',
    'ops.visitors', 'ops.key_issues', 'ops.keys', 'ops.patrol_scans', 'ops.patrol_routes', 'ops.checkpoints',
    'ops.stock_moves', 'ops.stock_request_lines', 'ops.stock_requests', 'ops.stock_items',
    'ops.archive_loans', 'ops.archive_destroy', 'ops.archive_boxes',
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
  if not exists (select 1 from ops.archive_boxes) then perform setval('ops.archive_box_no', 1, false); end if;
  perform audit.write('app.clear_data', 'clear', 'clear', null, jsonb_build_object('groups', gs, 'rows', done, 'total', total));
  return jsonb_build_object('groups', gs, 'rows', done, 'total', total);
end $$;
