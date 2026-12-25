-- Business Development, part 1: customers, contacts, leads and activities.
-- Access 'bizdev' with a role: sales (Sales and Market), implementation, salesadmin (Sales Administration), head (BD head).
-- Customers are shared by everyone with access, so nobody adds the same company twice.
-- Sales see their own leads and activities and those of people who report to them; Sales Administration, the BD head and admins see all.
create schema if not exists bd;
grant usage on schema bd to authenticated;

create sequence bd.customer_no;
create sequence bd.lead_no;

create table bd.customers (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique default 'CU-' || lpad(nextval('bd.customer_no')::text, 4, '0'),
  name       text not null,
  name_th    text,
  status     text not null default 'prospect' check (status in ('prospect', 'customer', 'inactive')),
  industry   text,
  size       text,
  company_no text,
  website    text,
  phone      text,
  email      text,
  address    text,
  province   text,
  source     text,
  owner_id   uuid references people.employees(id) on delete set null,
  notes      text,
  created_by uuid references people.employees(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index customers_name_unique on bd.customers (lower(trim(name)));

create table bd.contacts (
  id          uuid primary key default gen_random_uuid(),
  customer_id uuid not null references bd.customers(id) on delete cascade,
  full_name   text not null,
  position    text,
  email       text,
  phone       text,
  line_id     text,
  is_primary  boolean not null default false,
  notes       text,
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index on bd.contacts (customer_id);

create table bd.leads (
  id             uuid primary key default gen_random_uuid(),
  ref            text not null unique default 'LD-' || lpad(nextval('bd.lead_no')::text, 4, '0'),
  customer_id    uuid not null references bd.customers(id) on delete cascade,
  contact_id     uuid references bd.contacts(id) on delete set null,
  title          text not null,
  products       text,
  source         text,
  stage          text not null default 'new' check (stage in ('new', 'contacted', 'qualified', 'proposal', 'negotiation', 'won', 'lost')),
  value          numeric(14, 2),
  probability    int check (probability between 0 and 100),
  expected_close date,
  owner_id       uuid references people.employees(id) on delete set null,
  next_action    text,
  next_on        date,
  lost_reason    text,
  notes          text,
  closed_at      timestamptz,
  created_by     uuid references people.employees(id) on delete set null,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index on bd.leads (stage);
create index on bd.leads (owner_id);
create index on bd.leads (customer_id);

create table bd.activities (
  id          uuid primary key default gen_random_uuid(),
  customer_id uuid not null references bd.customers(id) on delete cascade,
  lead_id     uuid references bd.leads(id) on delete cascade,
  contact_id  uuid references bd.contacts(id) on delete set null,
  kind        text not null default 'call' check (kind in ('call', 'visit', 'meeting', 'email', 'demo', 'note')),
  happened_at timestamptz not null default now(),
  summary     text not null,
  next_step   text,
  next_on     date,
  by_id       uuid not null references people.employees(id),
  created_at  timestamptz not null default now()
);
create index on bd.activities (customer_id);
create index on bd.activities (lead_id);

create trigger touch before update on bd.customers for each row execute function app.touch();
create trigger touch before update on bd.contacts for each row execute function app.touch();
create trigger touch before update on bd.leads for each row execute function app.touch();
create trigger track after insert or update or delete on bd.customers for each row execute function audit.track();
create trigger track after insert or update or delete on bd.contacts for each row execute function audit.track();
create trigger track after insert or update or delete on bd.leads for each row execute function audit.track();
create trigger track after insert or update or delete on bd.activities for each row execute function audit.track();

-- Who is who
create or replace function app.bd_role() returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_admin() then 'head' else (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'bizdev') end;
$$;
/** Sees every lead: the BD head, Sales Administration and admins. */
create or replace function app.bd_all() returns boolean
language sql stable security definer set search_path = '' as $$ select coalesce(app.bd_role() in ('head', 'salesadmin'), false); $$;
/** May see a record owned by p_owner: everyone-seers, the owner, or the owner's supervisor. */
create or replace function app.bd_sees(p_owner uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.bd_all() or (app.bd_role() = 'sales' and (p_owner = app.me()
    or exists (select 1 from people.employees e where e.id = p_owner and e.supervisor_id = app.me())));
$$;
create or replace function app.need_bd(p_roles text[] default array['sales', 'salesadmin', 'head']) returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  if me is null or coalesce(app.bd_role(), '') <> all (p_roles) then raise exception 'You do not have access to do this in Business Development.' using errcode = '42501'; end if;
  return me;
end $$;

alter table bd.customers enable row level security;
alter table bd.contacts enable row level security;
alter table bd.leads enable row level security;
alter table bd.activities enable row level security;
create policy read_customers on bd.customers for select to authenticated using ((select app.bd_role()) is not null);
create policy read_contacts on bd.contacts for select to authenticated using ((select app.bd_role()) is not null);
create policy read_leads on bd.leads for select to authenticated using (app.bd_sees(owner_id) or created_by = (select app.me()));
create policy read_activities on bd.activities for select to authenticated using (
  (select app.bd_all()) or by_id = (select app.me())
  or (lead_id is not null and exists (select 1 from bd.leads l where l.id = lead_id and app.bd_sees(l.owner_id)))
  or (lead_id is null and (select app.bd_role()) = 'sales' and exists (select 1 from people.employees e where e.id = by_id and e.supervisor_id = (select app.me()))));
grant select on bd.customers, bd.contacts, bd.leads, bd.activities to authenticated;

create view public.bd_customers with (security_invoker = true) as
  select c.*, app.person_name(c.owner_id) owner_name,
    (select count(*) from bd.leads l where l.customer_id = c.id and l.stage not in ('won', 'lost'))::int open_leads,
    (select coalesce(sum(l.value), 0) from bd.leads l where l.customer_id = c.id and l.stage not in ('won', 'lost')) open_value,
    (select max(a.happened_at) from bd.activities a where a.customer_id = c.id) last_contact
  from bd.customers c;
create view public.bd_contacts with (security_invoker = true) as
  select x.*, c.code customer_code, c.name customer_name from bd.contacts x join bd.customers c on c.id = x.customer_id;
create view public.bd_leads with (security_invoker = true) as
  select l.*, c.code customer_code, c.name customer_name, x.full_name contact_name, x.phone contact_phone, x.email contact_email,
    app.person_name(l.owner_id) owner_name
  from bd.leads l join bd.customers c on c.id = l.customer_id left join bd.contacts x on x.id = l.contact_id;
create view public.bd_activities with (security_invoker = true) as
  select a.*, c.code customer_code, c.name customer_name, l.ref lead_ref, l.title lead_title, x.full_name contact_name, app.person_name(a.by_id) by_name
  from bd.activities a join bd.customers c on c.id = a.customer_id left join bd.leads l on l.id = a.lead_id left join bd.contacts x on x.id = a.contact_id;
grant select on public.bd_customers, public.bd_contacts, public.bd_leads, public.bd_activities to authenticated;

create or replace function app.has_access_for(p_emp uuid, p_platform text) returns boolean
language sql stable security definer set search_path = '' as $$ select exists (select 1 from people.access a where a.employee_id = p_emp and a.platform = p_platform); $$;

-- The people who can own customers and leads, with their role and supervisor
create or replace function public.bd_people() returns table (id uuid, full_name text, role text, supervisor_id uuid, unit text)
language sql stable security definer set search_path = '' as $$
  select e.id, e.full_name, coalesce(a.role, case when app.has_access_for(e.id, 'admin') then 'head' end), e.supervisor_id, u.name
  from people.employees e left join people.access a on a.employee_id = e.id and a.platform = 'bizdev'
  left join people.units u on u.id = e.unit_id
  where e.status <> 'left' and app.bd_role() is not null and (a.role is not null or app.has_access_for(e.id, 'admin'))
  order by e.full_name;
$$;

/** Whether I may change a record owned by p_owner. */
create or replace function app.bd_can_edit(p_owner uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.bd_all() or p_owner is null or p_owner = app.me()
    or exists (select 1 from people.employees e where e.id = p_owner and e.supervisor_id = app.me());
$$;
/** Owner I may hand a record to: anyone for the head/Sales Administration, else myself or my team. */
create or replace function app.bd_owner_ok(p_owner uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_owner is null or app.bd_all() or p_owner = app.me()
    or exists (select 1 from people.employees e where e.id = p_owner and e.supervisor_id = app.me());
$$;

create or replace function public.bd_customer_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); c bd.customers; cid uuid := nullif(p->>'id', '')::uuid;
  own uuid := coalesce(nullif(p->>'owner_id', '')::uuid, case when cid is null then me end); dup text;
begin
  if coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the company a name.'; end if;
  select code into dup from bd.customers where lower(trim(name)) = lower(trim(p->>'name')) and id is distinct from cid;
  if dup is not null then raise exception 'This company is already a customer: %. Open it instead of adding it again.', dup; end if;
  if not app.bd_owner_ok(own) then raise exception 'You can give a customer only to yourself or your team.'; end if;
  if cid is null then
    insert into bd.customers (name, name_th, status, industry, size, company_no, website, phone, email, address, province, source, owner_id, notes, created_by)
    values (trim(p->>'name'), nullif(trim(p->>'name_th'), ''), coalesce(nullif(p->>'status', ''), 'prospect'), nullif(trim(p->>'industry'), ''),
      nullif(p->>'size', ''), nullif(trim(p->>'company_no'), ''), nullif(trim(p->>'website'), ''), nullif(trim(p->>'phone'), ''),
      nullif(trim(p->>'email'), ''), nullif(trim(p->>'address'), ''), nullif(trim(p->>'province'), ''), nullif(p->>'source', ''), own,
      nullif(trim(p->>'notes'), ''), me) returning * into c;
  else
    select * into c from bd.customers where id = cid;
    if c.id is null then raise exception 'Customer not found.'; end if;
    if not app.bd_can_edit(c.owner_id) then raise exception 'Only the owner, their manager or Sales Administration can change this customer.'; end if;
    update bd.customers set name = trim(p->>'name'), name_th = nullif(trim(p->>'name_th'), ''), status = coalesce(nullif(p->>'status', ''), status),
      industry = nullif(trim(p->>'industry'), ''), size = nullif(p->>'size', ''), company_no = nullif(trim(p->>'company_no'), ''),
      website = nullif(trim(p->>'website'), ''), phone = nullif(trim(p->>'phone'), ''), email = nullif(trim(p->>'email'), ''),
      address = nullif(trim(p->>'address'), ''), province = nullif(trim(p->>'province'), ''), source = nullif(p->>'source', ''),
      owner_id = own, notes = nullif(trim(p->>'notes'), '') where id = cid returning * into c;
  end if;
  return to_jsonb(c);
end $$;

create or replace function public.bd_contact_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); x bd.contacts; xid uuid := nullif(p->>'id', '')::uuid; cust uuid := (p->>'customer_id')::uuid;
begin
  if coalesce(trim(p->>'full_name'), '') = '' then raise exception 'Give the contact a name.'; end if;
  if not exists (select 1 from bd.customers where id = cust) then raise exception 'Customer not found.'; end if;
  if coalesce((p->>'is_primary')::boolean, false) then update bd.contacts set is_primary = false where customer_id = cust and id is distinct from xid; end if;
  if xid is null then
    insert into bd.contacts (customer_id, full_name, position, email, phone, line_id, is_primary, notes)
    values (cust, trim(p->>'full_name'), nullif(trim(p->>'position'), ''), nullif(trim(p->>'email'), ''), nullif(trim(p->>'phone'), ''),
      nullif(trim(p->>'line_id'), ''), coalesce((p->>'is_primary')::boolean, false), nullif(trim(p->>'notes'), '')) returning * into x;
  else
    update bd.contacts set full_name = trim(p->>'full_name'), position = nullif(trim(p->>'position'), ''), email = nullif(trim(p->>'email'), ''),
      phone = nullif(trim(p->>'phone'), ''), line_id = nullif(trim(p->>'line_id'), ''), is_primary = coalesce((p->>'is_primary')::boolean, false),
      notes = nullif(trim(p->>'notes'), ''), active = coalesce((p->>'active')::boolean, true) where id = xid and customer_id = cust returning * into x;
    if x.id is null then raise exception 'Contact not found.'; end if;
  end if;
  return to_jsonb(x);
end $$;

create or replace function public.bd_lead_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); l bd.leads; lid uuid := nullif(p->>'id', '')::uuid;
  own uuid := coalesce(nullif(p->>'owner_id', '')::uuid, case when lid is null then me end); cust uuid := (p->>'customer_id')::uuid;
  st text := coalesce(nullif(p->>'stage', ''), 'new');
begin
  if coalesce(trim(p->>'title'), '') = '' then raise exception 'Say what the lead is about.'; end if;
  if not exists (select 1 from bd.customers where id = cust) then raise exception 'Choose the customer.'; end if;
  if nullif(p->>'contact_id', '') is not null and not exists (select 1 from bd.contacts where id = (p->>'contact_id')::uuid and customer_id = cust) then
    raise exception 'Choose a contact at this customer.'; end if;
  if not app.bd_owner_ok(own) then raise exception 'You can give a lead only to yourself or your team.'; end if;
  if st = 'lost' and coalesce(trim(p->>'lost_reason'), '') = '' then raise exception 'Say why the lead was lost.'; end if;
  if lid is null then
    insert into bd.leads (customer_id, contact_id, title, products, source, stage, value, probability, expected_close, owner_id, next_action, next_on, lost_reason, notes, closed_at, created_by)
    values (cust, nullif(p->>'contact_id', '')::uuid, trim(p->>'title'), nullif(trim(p->>'products'), ''), nullif(p->>'source', ''), st,
      nullif(p->>'value', '')::numeric, nullif(p->>'probability', '')::int, nullif(p->>'expected_close', '')::date, own,
      nullif(trim(p->>'next_action'), ''), nullif(p->>'next_on', '')::date, nullif(trim(p->>'lost_reason'), ''), nullif(trim(p->>'notes'), ''),
      case when st in ('won', 'lost') then now() end, me) returning * into l;
  else
    select * into l from bd.leads where id = lid;
    if l.id is null then raise exception 'Lead not found.'; end if;
    if not app.bd_can_edit(l.owner_id) then raise exception 'Only the owner, their manager or Sales Administration can change this lead.'; end if;
    update bd.leads set customer_id = cust, contact_id = nullif(p->>'contact_id', '')::uuid, title = trim(p->>'title'), products = nullif(trim(p->>'products'), ''),
      source = nullif(p->>'source', ''), stage = st, value = nullif(p->>'value', '')::numeric, probability = nullif(p->>'probability', '')::int,
      expected_close = nullif(p->>'expected_close', '')::date, owner_id = own, next_action = nullif(trim(p->>'next_action'), ''),
      next_on = nullif(p->>'next_on', '')::date, lost_reason = case when st = 'lost' then nullif(trim(p->>'lost_reason'), '') end,
      notes = nullif(trim(p->>'notes'), ''), closed_at = case when st in ('won', 'lost') then coalesce(closed_at, now()) end
    where id = lid returning * into l;
  end if;
  -- a won lead makes the company a customer
  if st = 'won' then update bd.customers set status = 'customer' where id = cust and status = 'prospect'; end if;
  return to_jsonb(l);
end $$;

create or replace function public.bd_lead_stage(p_id uuid, p_stage text, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); l bd.leads;
begin
  select * into l from bd.leads where id = p_id;
  if l.id is null then raise exception 'Lead not found.'; end if;
  if not app.bd_can_edit(l.owner_id) then raise exception 'Only the owner, their manager or Sales Administration can change this lead.'; end if;
  if p_stage not in ('new', 'contacted', 'qualified', 'proposal', 'negotiation', 'won', 'lost') then raise exception 'Unknown stage.'; end if;
  if p_stage = 'lost' and coalesce(trim(p_reason), '') = '' then raise exception 'Say why the lead was lost.'; end if;
  update bd.leads set stage = p_stage, lost_reason = case when p_stage = 'lost' then trim(p_reason) end,
    closed_at = case when p_stage in ('won', 'lost') then coalesce(closed_at, now()) end where id = p_id returning * into l;
  if p_stage = 'won' then update bd.customers set status = 'customer' where id = l.customer_id and status = 'prospect'; end if;
  return to_jsonb(l);
end $$;

create or replace function public.bd_activity_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(array['sales', 'salesadmin', 'head', 'implementation']); a bd.activities; aid uuid := nullif(p->>'id', '')::uuid;
  cust uuid := (p->>'customer_id')::uuid; lid uuid := nullif(p->>'lead_id', '')::uuid; ld bd.leads;
begin
  if coalesce(trim(p->>'summary'), '') = '' then raise exception 'Write what happened.'; end if;
  if lid is not null then
    select * into ld from bd.leads where id = lid;
    if ld.id is null or not app.bd_sees(ld.owner_id) and ld.created_by is distinct from me then raise exception 'Lead not found.'; end if;
    cust := ld.customer_id;
  end if;
  if not exists (select 1 from bd.customers where id = cust) then raise exception 'Choose the customer.'; end if;
  if aid is null then
    insert into bd.activities (customer_id, lead_id, contact_id, kind, happened_at, summary, next_step, next_on, by_id)
    values (cust, lid, nullif(p->>'contact_id', '')::uuid, coalesce(nullif(p->>'kind', ''), 'call'), coalesce(nullif(p->>'happened_at', '')::timestamptz, now()),
      trim(p->>'summary'), nullif(trim(p->>'next_step'), ''), nullif(p->>'next_on', '')::date, me) returning * into a;
  else
    update bd.activities set contact_id = nullif(p->>'contact_id', '')::uuid, kind = coalesce(nullif(p->>'kind', ''), kind),
      happened_at = coalesce(nullif(p->>'happened_at', '')::timestamptz, happened_at), summary = trim(p->>'summary'),
      next_step = nullif(trim(p->>'next_step'), ''), next_on = nullif(p->>'next_on', '')::date
    where id = aid and (by_id = me or app.bd_all()) returning * into a;
    if a.id is null then raise exception 'Only the person who wrote it can change this activity.'; end if;
  end if;
  -- the lead's next follow-up follows the newest activity that sets one
  if lid is not null and a.next_on is not null then
    update bd.leads set next_action = coalesce(a.next_step, next_action), next_on = a.next_on,
      stage = case when stage = 'new' then 'contacted' else stage end where id = lid;
  elsif lid is not null then
    update bd.leads set stage = 'contacted' where id = lid and stage = 'new';
  end if;
  return to_jsonb(a);
end $$;

create or replace function public.bd_activity_delete(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(array['sales', 'salesadmin', 'head', 'implementation']);
begin
  delete from bd.activities where id = p_id and (by_id = me or app.bd_all());
  if not found then raise exception 'Only the person who wrote it can remove this activity.'; end if;
end $$;

revoke execute on function app.bd_role(), app.bd_all(), app.bd_sees(uuid), app.need_bd(text[]), app.has_access_for(uuid, text), app.bd_can_edit(uuid), app.bd_owner_ok(uuid) from public, anon;
grant execute on function app.bd_role(), app.bd_all(), app.bd_sees(uuid), app.need_bd(text[]), app.has_access_for(uuid, text), app.bd_can_edit(uuid), app.bd_owner_ok(uuid) to authenticated;
revoke execute on function public.bd_people(), public.bd_customer_save(jsonb), public.bd_contact_save(jsonb), public.bd_lead_save(jsonb),
  public.bd_lead_stage(uuid, text, text), public.bd_activity_save(jsonb), public.bd_activity_delete(uuid) from public, anon;
grant execute on function public.bd_people(), public.bd_customer_save(jsonb), public.bd_contact_save(jsonb), public.bd_lead_save(jsonb),
  public.bd_lead_stage(uuid, text, text), public.bd_activity_save(jsonb), public.bd_activity_delete(uuid) to authenticated;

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
  ('bizdev', 'Business development', 'Customers, contacts, leads and activities', 'ลูกค้า ผู้ติดต่อ โอกาสการขาย และกิจกรรม', array['bd.activities', 'bd.leads', 'bd.contacts', 'bd.customers'], '{}', false, 17),
  ('stock_items', 'Master data', 'Stock items (polo shirts, stationery and others)', 'รายการพัสดุ (เสื้อโปโล เครื่องเขียน และอื่นๆ)', array['ops.stock_items'], array['stock'], true, 18),
  ('assets', 'Master data', 'Asset register (equipment and systems)', 'ทะเบียนทรัพย์สิน (อุปกรณ์และระบบ)', array['ops.assets'], array['asset_moves', 'it_access', 'plans'], true, 19),
  ('asset_groups', 'Master data', 'Asset groups and their teams', 'กลุ่มทรัพย์สินและทีม', array['ops.asset_group_members', 'ops.asset_groups'], array['assets', 'asset_moves', 'it_access', 'plans'], true, 20)
$$;

create or replace function app.clear_order()
returns text[] language sql immutable set search_path = '' as $$
  select array['ops.punches', 'people.leave_requests', 'people.change_requests', 'people.lifecycle_tasks',
    'ops.photos', 'ops.log_entries', 'ops.incidents', 'ops.work_orders', 'ops.pm_plans', 'ops.checklists',
    'ops.asset_count_lines', 'ops.asset_counts', 'ops.asset_handovers',
    'ops.access_review_items', 'ops.access_reviews', 'ops.system_access', 'ops.access_requests', 'ops.changes',
    'ops.visitors', 'ops.key_issues', 'ops.keys', 'ops.patrol_scans', 'ops.patrol_routes', 'ops.checkpoints',
    'ops.stock_moves', 'ops.stock_request_lines', 'ops.stock_requests', 'ops.stock_items',
    'ops.archive_loans', 'ops.archive_destroy', 'ops.archive_boxes', 'ops.floor_pins', 'ops.floor_plans', 'bd.activities', 'bd.leads', 'bd.contacts', 'bd.customers',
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
  if not exists (select 1 from bd.customers) then perform setval('bd.customer_no', 1, false); end if;
  if not exists (select 1 from bd.leads) then perform setval('bd.lead_no', 1, false); end if;
  perform audit.write('app.clear_data', 'clear', 'clear', null, jsonb_build_object('groups', gs, 'rows', done, 'total', total));
  return jsonb_build_object('groups', gs, 'rows', done, 'total', total);
end $$;
