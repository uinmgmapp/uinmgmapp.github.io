-- Business Development, part 2: quotations with cost structure, versions and approval.
-- Settings (key bd.quote) hold cost categories, overhead, target margin, approval limits, VAT and the print header; the BD head changes them.
-- A quotation needs the BD head's approval when its margin is under the limit or its price is over the limit. Nobody approves their own.
create sequence bd.quote_no;

create table bd.quotes (
  id            uuid primary key default gen_random_uuid(),
  ref           text not null default 'QT-' || lpad(nextval('bd.quote_no')::text, 4, '0'),
  version       int not null default 1,
  lead_id       uuid not null references bd.leads(id) on delete cascade,
  customer_id   uuid not null references bd.customers(id) on delete cascade,
  contact_id    uuid references bd.contacts(id) on delete set null,
  owner_id      uuid references people.employees(id) on delete set null,
  title         text not null,
  status        text not null default 'draft' check (status in ('draft', 'approval', 'approved', 'rejected', 'sent', 'accepted', 'declined', 'superseded')),
  quote_date    date not null default (now() at time zone 'Asia/Bangkok')::date,
  valid_until   date,
  payment_terms text,
  delivery      text,
  terms         text,
  notes         text,
  discount      numeric(14, 2) not null default 0 check (discount >= 0),
  overhead_pct  numeric(6, 2) not null default 0,
  vat_pct       numeric(5, 2) not null default 7,
  cost_total    numeric(14, 2) not null default 0,
  price_total   numeric(14, 2) not null default 0,
  margin_pct    numeric(7, 2),
  needs_approval boolean not null default false,
  approval_why  text,
  created_by    uuid not null references people.employees(id),
  submitted_at  timestamptz,
  approved_by   uuid references people.employees(id), approved_at timestamptz, approval_note text,
  sent_at       timestamptz,
  decided_at    timestamptz, decision_note text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (ref, version)
);
create index on bd.quotes (lead_id);
create index on bd.quotes (status);

create table bd.quote_lines (
  id          uuid primary key default gen_random_uuid(),
  quote_id    uuid not null references bd.quotes(id) on delete cascade,
  sort        int not null default 0,
  category    text not null,
  description text not null,
  qty         numeric(14, 3) not null default 1 check (qty >= 0),
  unit        text,
  unit_cost   numeric(14, 2) not null default 0 check (unit_cost >= 0),
  unit_price  numeric(14, 2) not null default 0 check (unit_price >= 0),
  supplier    text,
  show_on_quote boolean not null default true
);
create index on bd.quote_lines (quote_id, sort);

create trigger touch before update on bd.quotes for each row execute function app.touch();
create trigger track after insert or update or delete on bd.quotes for each row execute function audit.track();

alter table bd.quotes enable row level security;
alter table bd.quote_lines enable row level security;
create policy read_quotes on bd.quotes for select to authenticated using (app.bd_sees(owner_id) or created_by = (select app.me()));
create policy read_quote_lines on bd.quote_lines for select to authenticated using (exists (select 1 from bd.quotes q where q.id = quote_id));
grant select on bd.quotes, bd.quote_lines to authenticated;

create view public.bd_quotes with (security_invoker = true) as
  select q.*, c.code customer_code, c.name customer_name, c.address customer_address, c.company_no customer_company_no,
    x.full_name contact_name, x.position contact_position, x.email contact_email, x.phone contact_phone, l.ref lead_ref, l.title lead_title,
    app.person_name(q.owner_id) owner_name, app.person_name(q.created_by) created_by_name, app.person_name(q.approved_by) approved_by_name,
    q.price_total - q.discount net_price, round((q.price_total - q.discount) * q.vat_pct / 100, 2) vat_amount,
    round((q.price_total - q.discount) * (1 + q.vat_pct / 100), 2) grand_total
  from bd.quotes q join bd.customers c on c.id = q.customer_id join bd.leads l on l.id = q.lead_id left join bd.contacts x on x.id = q.contact_id;
create view public.bd_quote_lines with (security_invoker = true) as select * from bd.quote_lines;
grant select on public.bd_quotes, public.bd_quote_lines to authenticated;

-- Settings
create or replace function app.bd_quote_defaults() returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_build_object(
    'categories', jsonb_build_array(
      jsonb_build_object('key', 'product', 'en', 'Products and equipment', 'th', 'สินค้าและอุปกรณ์', 'unit', 'unit'),
      jsonb_build_object('key', 'software', 'en', 'Software and licences', 'th', 'ซอฟต์แวร์และไลเซนส์', 'unit', 'licence'),
      jsonb_build_object('key', 'labour', 'en', 'Labour', 'th', 'ค่าแรง', 'unit', 'man-day', 'rate', 8000),
      jsonb_build_object('key', 'subcontract', 'en', 'Subcontract', 'th', 'ผู้รับเหมาช่วง', 'unit', 'lot'),
      jsonb_build_object('key', 'travel', 'en', 'Travel and expenses', 'th', 'ค่าเดินทางและค่าใช้จ่าย', 'unit', 'trip'),
      jsonb_build_object('key', 'other', 'en', 'Other', 'th', 'อื่นๆ', 'unit', 'lot')),
    'overhead_pct', 10, 'target_margin_pct', 25, 'approve_below_margin_pct', 15, 'approve_above_amount', 1000000,
    'vat_pct', 7, 'valid_days', 30, 'payment_terms', '30 days after invoice', 'terms', '',
    'company_name', '', 'company_address', '', 'company_tax_no', '', 'company_phone', '');
$$;

create or replace function public.bd_settings() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when app.bd_role() is null then '{}'::jsonb else
    app.bd_quote_defaults() || coalesce((select s.value from app.settings s where s.key = 'bd.quote'), '{}'::jsonb) end;
$$;

create or replace function public.bd_settings_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(array['head']); v jsonb := app.bd_quote_defaults() || coalesce(p, '{}'::jsonb); c jsonb;
begin
  perform app.need_mfa();
  if jsonb_typeof(v->'categories') <> 'array' or jsonb_array_length(v->'categories') = 0 then raise exception 'Keep at least one cost category.'; end if;
  for c in select * from jsonb_array_elements(v->'categories') loop
    if coalesce(c->>'key', '') !~ '^[a-z0-9_]+$' or coalesce(trim(c->>'en'), '') = '' then raise exception 'Each cost category needs a name.'; end if;
  end loop;
  if (v->>'overhead_pct')::numeric not between 0 and 100 or (v->>'target_margin_pct')::numeric not between 0 and 95
     or (v->>'approve_below_margin_pct')::numeric not between 0 and 100 or (v->>'vat_pct')::numeric not between 0 and 30
     or (v->>'approve_above_amount')::numeric < 0 or (v->>'valid_days')::int not between 1 and 365 then
    raise exception 'A number is outside its range.'; end if;
  insert into app.settings (key, value, updated_by) values ('bd.quote', v, me)
    on conflict (key) do update set value = excluded.value, updated_by = me, updated_at = now();
  perform audit.write('app.settings', 'bd.quote', 'update', null, v);
  return v;
end $$;

-- Totals and whether approval is needed
create or replace function app.bd_quote_totals(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare q bd.quotes; s jsonb := public.bd_settings(); cost numeric; price numeric; net numeric; full_cost numeric; m numeric; why text[] := '{}';
begin
  select * into q from bd.quotes where id = p_id;
  select coalesce(sum(qty * unit_cost), 0), coalesce(sum(qty * unit_price), 0) into cost, price from bd.quote_lines where quote_id = p_id;
  net := price - q.discount;
  full_cost := cost * (1 + q.overhead_pct / 100);
  m := case when net > 0 then round((net - full_cost) / net * 100, 2) end;
  if m is null or m < (s->>'approve_below_margin_pct')::numeric then why := why || ('margin under ' || (s->>'approve_below_margin_pct') || '%'); end if;
  if net > (s->>'approve_above_amount')::numeric then why := why || ('price over ' || to_char((s->>'approve_above_amount')::numeric, 'FM999,999,999,999') || ' THB'); end if;
  update bd.quotes set cost_total = cost, price_total = price, margin_pct = m, needs_approval = cardinality(why) > 0,
    approval_why = nullif(array_to_string(why, ', '), '') where id = p_id;
end $$;

create or replace function public.bd_quote_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); q bd.quotes; qid uuid := nullif(p->>'id', '')::uuid; ld bd.leads; s jsonb := public.bd_settings(); ln jsonb; i int := 0;
  cats text[];
begin
  select array_agg(c->>'key') into cats from jsonb_array_elements(s->'categories') c;
  if coalesce(trim(p->>'title'), '') = '' then raise exception 'Give the quotation a title.'; end if;
  if jsonb_typeof(p->'lines') <> 'array' or jsonb_array_length(p->'lines') = 0 then raise exception 'Add at least one cost line.'; end if;
  if qid is null then
    select * into ld from bd.leads where id = (p->>'lead_id')::uuid;
    if ld.id is null or not (app.bd_sees(ld.owner_id) or ld.created_by = me) then raise exception 'Choose a lead you can see.'; end if;
    if not app.bd_can_edit(ld.owner_id) then raise exception 'Only the lead''s owner, their manager or Sales Administration can quote on it.'; end if;
    insert into bd.quotes (lead_id, customer_id, contact_id, owner_id, title, valid_until, payment_terms, delivery, terms, notes, discount, overhead_pct, vat_pct, created_by)
    values (ld.id, ld.customer_id, coalesce(nullif(p->>'contact_id', '')::uuid, ld.contact_id), ld.owner_id, trim(p->>'title'),
      coalesce(nullif(p->>'valid_until', '')::date, (now() at time zone 'Asia/Bangkok')::date + (s->>'valid_days')::int),
      coalesce(nullif(trim(p->>'payment_terms'), ''), s->>'payment_terms'), nullif(trim(p->>'delivery'), ''), coalesce(nullif(trim(p->>'terms'), ''), nullif(s->>'terms', '')),
      nullif(trim(p->>'notes'), ''), coalesce(nullif(p->>'discount', '')::numeric, 0), (s->>'overhead_pct')::numeric, (s->>'vat_pct')::numeric, me)
    returning * into q;
  else
    select * into q from bd.quotes where id = qid for update;
    if q.id is null then raise exception 'Quotation not found.'; end if;
    if q.status not in ('draft', 'rejected') then raise exception 'This quotation is no longer a draft. Make a new version to change it.'; end if;
    if not (q.created_by = me or app.bd_can_edit(q.owner_id)) then raise exception 'Only the person who made it, the lead''s owner or Sales Administration can change it.'; end if;
    update bd.quotes set title = trim(p->>'title'), contact_id = nullif(p->>'contact_id', '')::uuid, valid_until = nullif(p->>'valid_until', '')::date,
      payment_terms = nullif(trim(p->>'payment_terms'), ''), delivery = nullif(trim(p->>'delivery'), ''), terms = nullif(trim(p->>'terms'), ''),
      notes = nullif(trim(p->>'notes'), ''), discount = coalesce(nullif(p->>'discount', '')::numeric, 0), status = 'draft',
      approved_by = null, approved_at = null where id = qid returning * into q;
    delete from bd.quote_lines where quote_id = qid;
  end if;
  if q.contact_id is not null and not exists (select 1 from bd.contacts where id = q.contact_id and customer_id = q.customer_id) then raise exception 'Choose a contact at this customer.'; end if;
  for ln in select * from jsonb_array_elements(p->'lines') loop
    i := i + 1;
    if coalesce(trim(ln->>'description'), '') = '' then raise exception 'Line % needs a description.', i; end if;
    if not (ln->>'category' = any (cats)) then raise exception 'Line % has an unknown cost category.', i; end if;
    insert into bd.quote_lines (quote_id, sort, category, description, qty, unit, unit_cost, unit_price, supplier, show_on_quote)
    values (q.id, i, ln->>'category', trim(ln->>'description'), coalesce(nullif(ln->>'qty', '')::numeric, 1), nullif(trim(ln->>'unit'), ''),
      coalesce(nullif(ln->>'unit_cost', '')::numeric, 0), coalesce(nullif(ln->>'unit_price', '')::numeric, 0), nullif(trim(ln->>'supplier'), ''),
      coalesce((ln->>'show_on_quote')::boolean, true));
  end loop;
  perform app.bd_quote_totals(q.id);
  select * into q from bd.quotes where id = q.id;
  return to_jsonb(q);
end $$;

create or replace function public.bd_quote_submit(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); q bd.quotes;
begin
  select * into q from bd.quotes where id = p_id for update;
  if q.id is null then raise exception 'Quotation not found.'; end if;
  if q.status not in ('draft', 'rejected') then raise exception 'Only a draft can be sent for approval.'; end if;
  if not (q.created_by = me or app.bd_can_edit(q.owner_id)) then raise exception 'Only the person who made it, the lead''s owner or Sales Administration can do this.'; end if;
  perform app.bd_quote_totals(p_id);
  update bd.quotes set status = case when needs_approval then 'approval' else 'approved' end, submitted_at = now(),
    approved_by = null, approved_at = case when needs_approval then null else now() end,
    approval_note = case when needs_approval then null else 'Within limits, no approval needed' end
  where id = p_id returning * into q;
  return to_jsonb(q);
end $$;

create or replace function public.bd_quote_decide(p_id uuid, p_approve boolean, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(array['head']); q bd.quotes;
begin
  perform app.need_mfa();
  select * into q from bd.quotes where id = p_id for update;
  if q.id is null then raise exception 'Quotation not found.'; end if;
  if q.status <> 'approval' then raise exception 'This quotation is not waiting for approval.'; end if;
  if q.created_by = me then raise exception 'Someone other than the person who made the quotation must approve it.'; end if;
  if not p_approve and coalesce(trim(p_note), '') = '' then raise exception 'Say what needs to change.'; end if;
  update bd.quotes set status = case when p_approve then 'approved' else 'rejected' end, approved_by = me, approved_at = now(),
    approval_note = nullif(trim(p_note), '') where id = p_id returning * into q;
  return to_jsonb(q);
end $$;

create or replace function public.bd_quote_mark(p_id uuid, p_status text, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); q bd.quotes;
begin
  select * into q from bd.quotes where id = p_id for update;
  if q.id is null then raise exception 'Quotation not found.'; end if;
  if not (q.created_by = me or app.bd_can_edit(q.owner_id)) then raise exception 'Only the person who made it, the lead''s owner or Sales Administration can do this.'; end if;
  if p_status = 'sent' and q.status <> 'approved' then raise exception 'Only an approved quotation can be sent.'; end if;
  if p_status in ('accepted', 'declined') and q.status <> 'sent' then raise exception 'Mark the quotation as sent first.'; end if;
  if p_status not in ('sent', 'accepted', 'declined') then raise exception 'Unknown status.'; end if;
  update bd.quotes set status = p_status, sent_at = case when p_status = 'sent' then now() else sent_at end,
    decided_at = case when p_status <> 'sent' then now() end, decision_note = case when p_status <> 'sent' then nullif(trim(p_note), '') end
  where id = p_id returning * into q;
  if p_status = 'sent' then
    update bd.leads set stage = 'proposal', value = q.price_total - q.discount where id = q.lead_id and stage in ('new', 'contacted', 'qualified');
    update bd.leads set value = q.price_total - q.discount where id = q.lead_id and stage not in ('won', 'lost');
  end if;
  return to_jsonb(q);
end $$;

create or replace function public.bd_quote_revise(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); q bd.quotes; n bd.quotes;
begin
  select * into q from bd.quotes where id = p_id for update;
  if q.id is null then raise exception 'Quotation not found.'; end if;
  if q.status in ('draft', 'superseded', 'accepted') then raise exception 'This quotation cannot get a new version.'; end if;
  if exists (select 1 from bd.quotes where ref = q.ref and version > q.version) then raise exception 'A newer version already exists.'; end if;
  if not (q.created_by = me or app.bd_can_edit(q.owner_id)) then raise exception 'Only the person who made it, the lead''s owner or Sales Administration can do this.'; end if;
  insert into bd.quotes (ref, version, lead_id, customer_id, contact_id, owner_id, title, valid_until, payment_terms, delivery, terms, notes, discount, overhead_pct, vat_pct, created_by)
  values (q.ref, q.version + 1, q.lead_id, q.customer_id, q.contact_id, q.owner_id, q.title,
    (now() at time zone 'Asia/Bangkok')::date + (public.bd_settings()->>'valid_days')::int, q.payment_terms, q.delivery, q.terms, q.notes, q.discount, q.overhead_pct, q.vat_pct, me)
  returning * into n;
  insert into bd.quote_lines (quote_id, sort, category, description, qty, unit, unit_cost, unit_price, supplier, show_on_quote)
    select n.id, sort, category, description, qty, unit, unit_cost, unit_price, supplier, show_on_quote from bd.quote_lines where quote_id = q.id;
  update bd.quotes set status = 'superseded' where id = q.id;
  perform app.bd_quote_totals(n.id);
  select * into n from bd.quotes where id = n.id;
  return to_jsonb(n);
end $$;

create or replace function public.bd_quote_delete(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); q bd.quotes;
begin
  select * into q from bd.quotes where id = p_id;
  if q.id is null or q.status <> 'draft' then raise exception 'Only a draft can be removed.'; end if;
  if not (q.created_by = me or app.bd_can_edit(q.owner_id)) then raise exception 'Only the person who made it can remove it.'; end if;
  delete from bd.quotes where id = p_id;
  -- removing a new version's draft brings the previous version back
  update bd.quotes set status = 'sent' where ref = q.ref and version = q.version - 1 and status = 'superseded' and sent_at is not null;
  update bd.quotes set status = 'approved' where ref = q.ref and version = q.version - 1 and status = 'superseded' and approved_at is not null;
end $$;

revoke execute on function app.bd_quote_totals(uuid) from public, anon, authenticated;
revoke execute on function public.bd_settings(), public.bd_settings_save(jsonb), public.bd_quote_save(jsonb), public.bd_quote_submit(uuid),
  public.bd_quote_decide(uuid, boolean, text), public.bd_quote_mark(uuid, text, text), public.bd_quote_revise(uuid), public.bd_quote_delete(uuid) from public, anon;
grant execute on function public.bd_settings(), public.bd_settings_save(jsonb), public.bd_quote_save(jsonb), public.bd_quote_submit(uuid),
  public.bd_quote_decide(uuid, boolean, text), public.bd_quote_mark(uuid, text, text), public.bd_quote_revise(uuid), public.bd_quote_delete(uuid) to authenticated;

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
  ('bizdev', 'Business development', 'Customers, contacts, leads, activities and quotations', 'ลูกค้า ผู้ติดต่อ โอกาสการขาย กิจกรรม และใบเสนอราคา', array['bd.quote_lines', 'bd.quotes', 'bd.activities', 'bd.leads', 'bd.contacts', 'bd.customers'], '{}', false, 17),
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
    'ops.archive_loans', 'ops.archive_destroy', 'ops.archive_boxes', 'ops.floor_pins', 'ops.floor_plans', 'bd.quote_lines', 'bd.quotes', 'bd.activities', 'bd.leads', 'bd.contacts', 'bd.customers',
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
  if not exists (select 1 from bd.quotes) then perform setval('bd.quote_no', 1, false); end if;
  perform audit.write('app.clear_data', 'clear', 'clear', null, jsonb_build_object('groups', gs, 'rows', done, 'total', total));
  return jsonb_build_object('groups', gs, 'rows', done, 'total', total);
end $$;
