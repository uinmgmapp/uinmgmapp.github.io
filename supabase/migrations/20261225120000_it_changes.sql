-- IT change log: plan, approve, carry out and review changes to systems.
-- Standard changes are pre-approved. Normal changes wait for the system owner (or IT when the system has no owner).
-- Emergency changes can be carried out first and must be approved before they are closed.
-- Nobody approves a change they asked for or carry out. Closing a change sends it.change.closed to eGRC.
create sequence ops.change_no;

create table ops.changes (
  id            uuid primary key default gen_random_uuid(),
  ref           text not null unique default 'CHG-' || lpad(nextval('ops.change_no')::text, 4, '0'),
  title         text not null,
  description   text,
  system_id     uuid references ops.assets(id) on delete set null,
  affects       text,
  category      text not null default 'normal' check (category in ('standard', 'normal', 'emergency')),
  risk          text not null default 'low' check (risk in ('low', 'medium', 'high')),
  reason        text,
  impact        text,
  plan          text,
  backout       text,
  test_plan     text,
  planned_start timestamptz,
  planned_end   timestamptz,
  requested_by  uuid not null references people.employees(id),
  assigned_to   uuid references people.employees(id),
  status        text not null default 'approval' check (status in ('approval', 'approved', 'done', 'closed', 'rejected', 'cancelled')),
  approved_by   uuid references people.employees(id), approved_at timestamptz, approval_note text,
  done_by       uuid references people.employees(id), done_at timestamptz,
  actual_start  timestamptz, actual_end timestamptz,
  result        text check (result in ('success', 'partial', 'failed', 'rolled_back')),
  result_note   text,
  closed_by     uuid references people.employees(id), closed_at timestamptz, review_note text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  check (planned_end is null or planned_start is null or planned_end >= planned_start)
);
create index on ops.changes (status);
create index on ops.changes (planned_start);
create trigger track after insert or update or delete on ops.changes for each row execute function audit.track();
create trigger touch before update on ops.changes for each row execute function app.touch();

/** Who approves: the system owner, unless they asked for or carry out the change. Null means any IT member. */
create or replace function app.change_approver(c ops.changes) returns uuid
language sql stable security definer set search_path = '' as $$
  select case when o is not null and o <> c.requested_by and o is distinct from c.assigned_to then o end
  from (select app.system_owner(c.system_id) o) x;
$$;

alter table ops.changes enable row level security;
create policy read_changes on ops.changes for select to authenticated using (
  (select app.is_it()) or requested_by = (select app.me()) or assigned_to = (select app.me()) or app.system_owner(system_id) = (select app.me()));
grant select on ops.changes to authenticated;

create view public.changes with (security_invoker = true) as
  select c.*, a.code system_code, a.name system_name,
    app.person_name(c.requested_by) requested_by_name, app.person_name(c.assigned_to) assigned_name,
    app.person_name(c.approved_by) approved_by_name, app.person_name(c.done_by) done_by_name, app.person_name(c.closed_by) closed_by_name,
    app.change_approver(c) approver_id, app.person_name(app.change_approver(c)) approver_name
  from ops.changes c left join ops.assets a on a.id = c.system_id;
grant select on public.changes to authenticated;

create or replace function app.need_it() returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  if me is null or not app.is_it() then raise exception 'Only IT can do this.'; end if;
  return me;
end $$;

create or replace function public.change_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_it(); c ops.changes; cid uuid := nullif(p->>'id', '')::uuid; cat text := coalesce(nullif(p->>'category', ''), 'normal');
  ps timestamptz := nullif(p->>'planned_start', '')::timestamptz; pe timestamptz := nullif(p->>'planned_end', '')::timestamptz;
begin
  if coalesce(trim(p->>'title'), '') = '' then raise exception 'Give the change a short title.'; end if;
  if nullif(p->>'system_id', '') is null and coalesce(trim(p->>'affects'), '') = '' then raise exception 'Choose the system, or say what the change affects.'; end if;
  if cat <> 'standard' and coalesce(trim(p->>'backout'), '') = '' then raise exception 'Say how the change would be undone if it goes wrong.'; end if;
  if pe < ps then raise exception 'The planned end is before the start.'; end if;
  if cid is null then
    insert into ops.changes (title, description, system_id, affects, category, risk, reason, impact, plan, backout, test_plan, planned_start, planned_end,
      requested_by, assigned_to, status)
    values (trim(p->>'title'), nullif(trim(p->>'description'), ''), nullif(p->>'system_id', '')::uuid, nullif(trim(p->>'affects'), ''), cat,
      coalesce(nullif(p->>'risk', ''), 'low'), nullif(trim(p->>'reason'), ''), nullif(trim(p->>'impact'), ''), nullif(trim(p->>'plan'), ''),
      nullif(trim(p->>'backout'), ''), nullif(trim(p->>'test_plan'), ''), ps, pe, me, nullif(p->>'assigned_to', '')::uuid,
      case when cat = 'normal' then 'approval' else 'approved' end)
    returning * into c;
  else
    select * into c from ops.changes where id = cid for update;
    if c.id is null then raise exception 'Change not found.'; end if;
    if c.status not in ('approval', 'approved') then raise exception 'This change is already carried out or closed.'; end if;
    update ops.changes set title = trim(p->>'title'), description = nullif(trim(p->>'description'), ''), system_id = nullif(p->>'system_id', '')::uuid,
      affects = nullif(trim(p->>'affects'), ''), category = cat, risk = coalesce(nullif(p->>'risk', ''), 'low'), reason = nullif(trim(p->>'reason'), ''),
      impact = nullif(trim(p->>'impact'), ''), plan = nullif(trim(p->>'plan'), ''), backout = nullif(trim(p->>'backout'), ''),
      test_plan = nullif(trim(p->>'test_plan'), ''), planned_start = ps, planned_end = pe, assigned_to = nullif(p->>'assigned_to', '')::uuid,
      -- a normal change that is edited goes back for approval
      status = case when cat = 'normal' then 'approval' else 'approved' end,
      approved_by = case when cat = 'standard' then null when cat = 'normal' then null else approved_by end,
      approved_at = case when cat = 'standard' then null when cat = 'normal' then null else approved_at end
    where id = cid returning * into c;
  end if;
  return to_jsonb(c);
end $$;

create or replace function public.change_decide(p_id uuid, p_approve boolean, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); c ops.changes; who uuid;
begin
  perform app.need_mfa();
  select * into c from ops.changes where id = p_id for update;
  if c.id is null then raise exception 'Change not found.'; end if;
  if not (c.status = 'approval' or (c.category = 'emergency' and c.approved_by is null and c.status in ('approved', 'done'))) then
    raise exception 'This change is not waiting for approval.'; end if;
  if me = c.requested_by or me = c.assigned_to or me = c.done_by then raise exception 'Someone who did not ask for or carry out the change must approve it.'; end if;
  who := app.change_approver(c);
  if not (me = who or app.is_admin() or (who is null and app.is_it())) then raise exception 'This change waits for its system owner.'; end if;
  if not p_approve then
    if c.status <> 'approval' then raise exception 'An emergency change that was carried out can only be approved. Add your concerns in the note.'; end if;
    if coalesce(trim(p_note), '') = '' then raise exception 'Say why the change is rejected.'; end if;
    update ops.changes set status = 'rejected', approved_by = me, approved_at = now(), approval_note = trim(p_note) where id = p_id returning * into c;
  else
    update ops.changes set status = case when status = 'approval' then 'approved' else status end, approved_by = me, approved_at = now(),
      approval_note = nullif(trim(p_note), '') where id = p_id returning * into c;
  end if;
  return to_jsonb(c);
end $$;

create or replace function public.change_done(p_id uuid, p_result text, p_note text, p_start timestamptz, p_end timestamptz) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_it(); c ops.changes;
begin
  perform app.need_mfa();
  select * into c from ops.changes where id = p_id for update;
  if c.id is null then raise exception 'Change not found.'; end if;
  if c.status <> 'approved' then raise exception 'Only an approved change can be carried out.'; end if;
  if p_result not in ('success', 'partial', 'failed', 'rolled_back') then raise exception 'Choose how it went.'; end if;
  if p_result <> 'success' and coalesce(trim(p_note), '') = '' then raise exception 'Say what happened.'; end if;
  if p_end < p_start then raise exception 'The end is before the start.'; end if;
  update ops.changes set status = 'done', result = p_result, result_note = nullif(trim(p_note), ''), done_by = me, done_at = now(),
    actual_start = coalesce(p_start, now()), actual_end = coalesce(p_end, now()), assigned_to = coalesce(assigned_to, me)
  where id = p_id returning * into c;
  return to_jsonb(c);
end $$;

create or replace function public.change_close(p_id uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_it(); c ops.changes;
begin
  perform app.need_mfa();
  select * into c from ops.changes where id = p_id for update;
  if c.id is null then raise exception 'Change not found.'; end if;
  if c.status <> 'done' then raise exception 'Record how the change went before closing it.'; end if;
  if c.category = 'emergency' and c.approved_by is null then raise exception 'This emergency change needs approval before it is closed.'; end if;
  if me = c.done_by and not app.is_admin() then raise exception 'Someone other than the person who carried out the change must review and close it.'; end if;
  update ops.changes set status = 'closed', closed_by = me, closed_at = now(), review_note = nullif(trim(p_note), '') where id = p_id returning * into c;
  insert into outbox.events (type, source, subject, data) values ('it.change.closed', 'it',
    jsonb_build_object('change_id', c.id, 'ref', c.ref),
    jsonb_build_object('ref', c.ref, 'title', c.title, 'category', c.category, 'risk', c.risk,
      'system', (select a.code || ' ' || a.name from ops.assets a where a.id = c.system_id), 'affects', c.affects,
      'requested_by', app.person_name(c.requested_by), 'approved_by', app.person_name(c.approved_by), 'approved_at', app.iso(c.approved_at),
      'done_by', app.person_name(c.done_by), 'actual_start', app.iso(c.actual_start), 'actual_end', app.iso(c.actual_end),
      'result', c.result, 'result_note', c.result_note, 'closed_by', app.person_name(me), 'closed_at', app.iso(c.closed_at), 'review_note', c.review_note));
  return to_jsonb(c);
end $$;

create or replace function public.change_cancel(p_id uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_it(); c ops.changes;
begin
  update ops.changes set status = 'cancelled', result_note = nullif(trim(p_note), '') where id = p_id and status in ('approval', 'approved') returning * into c;
  if c.id is null then raise exception 'Only a change that is not yet carried out can be cancelled.'; end if;
  return to_jsonb(c);
end $$;

revoke execute on function app.need_it(), app.change_approver(ops.changes) from public, anon;
grant execute on function app.need_it(), app.change_approver(ops.changes) to authenticated;
revoke execute on function public.change_save(jsonb), public.change_decide(uuid, boolean, text), public.change_done(uuid, text, text, timestamptz, timestamptz),
  public.change_close(uuid, text), public.change_cancel(uuid, text) from public, anon;
grant execute on function public.change_save(jsonb), public.change_decide(uuid, boolean, text), public.change_done(uuid, text, text, timestamptz, timestamptz),
  public.change_close(uuid, text), public.change_cancel(uuid, text) to authenticated;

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
  ('floorplans', 'Facility', 'Floor plans and their pins (picture files stay in storage)', 'แผนผังชั้นและหมุด (ไฟล์รูปยังอยู่ในที่เก็บ)', array['ops.floor_pins', 'ops.floor_plans'], '{}', false, 15),
  ('it_changes', 'IT', 'IT change log', 'บันทึกการเปลี่ยนแปลงระบบไอที', array['ops.changes'], '{}', false, 16),
  ('stock_items', 'Master data', 'Stock items (polo shirts, stationery and others)', 'รายการพัสดุ (เสื้อโปโล เครื่องเขียน และอื่นๆ)', array['ops.stock_items'], array['stock'], true, 17),
  ('assets', 'Master data', 'Asset register (equipment and systems)', 'ทะเบียนทรัพย์สิน (อุปกรณ์และระบบ)', array['ops.assets'], array['asset_moves', 'it_access', 'plans'], true, 18),
  ('asset_groups', 'Master data', 'Asset groups and their teams', 'กลุ่มทรัพย์สินและทีม', array['ops.asset_group_members', 'ops.asset_groups'], array['assets', 'asset_moves', 'it_access', 'plans'], true, 19)
$$;

create or replace function app.clear_order()
returns text[] language sql immutable set search_path = '' as $$
  select array['ops.punches', 'people.leave_requests', 'people.change_requests', 'people.lifecycle_tasks',
    'ops.photos', 'ops.log_entries', 'ops.incidents', 'ops.work_orders', 'ops.pm_plans', 'ops.checklists',
    'ops.asset_count_lines', 'ops.asset_counts', 'ops.asset_handovers',
    'ops.access_review_items', 'ops.access_reviews', 'ops.system_access', 'ops.access_requests', 'ops.changes',
    'ops.visitors', 'ops.key_issues', 'ops.keys', 'ops.patrol_scans', 'ops.patrol_routes', 'ops.checkpoints',
    'ops.stock_moves', 'ops.stock_request_lines', 'ops.stock_requests', 'ops.stock_items',
    'ops.archive_loans', 'ops.archive_destroy', 'ops.archive_boxes', 'ops.floor_pins', 'ops.floor_plans',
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
  if not exists (select 1 from ops.changes) then perform setval('ops.change_no', 1, false); end if;
  perform audit.write('app.clear_data', 'clear', 'clear', null, jsonb_build_object('groups', gs, 'rows', done, 'total', total));
  return jsonb_build_object('groups', gs, 'rows', done, 'total', total);
end $$;
