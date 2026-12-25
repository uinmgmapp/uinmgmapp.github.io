-- Suppliers (a Functional App) and Procurement (Purchase Requisition as a Self App, Accounting's back office).
-- The user's choices on 25 Dec 2026:
--  * Staff send a Purchase Requisition (PR) to Accounting; Accounting groups approved lines by supplier into purchase orders (PO).
--  * Approval: the requester's supervisor, then an amount ladder; limits, the quote rule and the supplier-review rule are settings.
--  * A PO is blocked (or only warned, by setting) when the supplier's eGRC review failed or is overdue.
--  * It stops at goods receipt (GR), which the requester confirms. No invoices.
--  * Suppliers live in core; suppliers that handle personal data or a critical service go to eGRC's third parties for review,
--    and the review result comes back (a signed pull from core, because eGRC cannot make web calls).
create schema if not exists srm;
create schema if not exists pc;
grant usage on schema srm, pc to authenticated;

-- Admin > Employees > Access gets two platforms: suppliers (admin, manager, viewer) and procurement (admin, accounting, viewer).
alter table people.access drop constraint if exists access_platform_check;
alter table people.access add constraint access_platform_check check (platform = any (array['portal', 'field', 'assets', 'it', 'procurement', 'suppliers',
  'bizdev', 'admin', 'hr', 'employee', 'facility', 'training', 'projects']));

create or replace function app.pc_role() returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_admin() then 'admin' else (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'procurement') end;
$$;
create or replace function app.srm_role() returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_admin() then 'admin'
              when (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'suppliers') is not null
                then (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'suppliers')
              when app.pc_role() in ('admin', 'accounting') then 'manager'
              when app.pc_role() = 'viewer' or app.is_it() or app.is_fac() then 'viewer' end;
$$;
create or replace function app.need_pc(p_roles text[] default array['admin', 'accounting']) returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  if me is null or coalesce(app.pc_role(), '') <> all (p_roles) then raise exception 'You do not have access to do this in Procurement.' using errcode = '42501'; end if;
  perform app.need_mfa();
  return me;
end $$;
create or replace function app.need_srm(p_roles text[] default array['admin', 'manager']) returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  if me is null or coalesce(app.srm_role(), '') <> all (p_roles) then raise exception 'You do not have access to change suppliers.' using errcode = '42501'; end if;
  perform app.need_mfa();
  return me;
end $$;

-- Running numbers per kind and year (SUP-0001, PR-2026-0001, PO-2026-0001, GR-2026-0001).
create table pc.counters (key text primary key, n int not null default 0);
alter table pc.counters enable row level security;
create or replace function app.pc_next(p_kind text, p_yearly boolean default true) returns text
language plpgsql security definer set search_path = '' as $$
declare y text := to_char(now() at time zone 'Asia/Bangkok', 'YYYY'); k text; n int;
begin
  k := p_kind || case when p_yearly then '-' || y else '' end;
  insert into pc.counters (key, n) values (k, 1) on conflict (key) do update set n = pc.counters.n + 1 returning pc.counters.n into n;
  return k || '-' || lpad(n::text, 4, '0');
end $$;

-- ---------- Suppliers ----------
create table srm.suppliers (
  id            uuid primary key default gen_random_uuid(),
  code          text not null unique,
  name          text not null check (length(trim(name)) between 1 and 200),
  name_th       text,
  reg_no        text,                     -- company registration / tax number (a company's, never a person's ID)
  address       text,
  website       text,
  email         text,
  phone         text,
  categories    text[] not null default '{}',
  supplies      text,                     -- what they supply
  contacts      jsonb not null default '[]' check (jsonb_typeof(contacts) = 'array'),   -- [{name, role, email, phone}]
  payment_terms text,
  handles_pd    boolean not null default false,   -- sees or keeps personal data for us
  critical      boolean not null default false,   -- we could not run a service without them
  site_access   boolean not null default false,   -- their people work at our sites unescorted
  system_access boolean not null default false,   -- they get accounts on our systems
  needs_review  boolean generated always as (handles_pd or critical or site_access or system_access) stored,
  status        text not null default 'active' check (status in ('active', 'on_hold', 'blocked')),
  status_note   text,
  note          text,
  -- from eGRC (third parties): tier and the latest completed assessment
  egrc_party_id     text,
  tier              text,
  review_rating     text,       -- Satisfactory | Needs improvement | Unsatisfactory
  review_completed  date,
  review_valid_until date,
  review_in_progress boolean not null default false,
  review_synced_at  timestamptz,
  created_by    uuid references people.employees(id) on delete set null,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create unique index suppliers_name_unique on srm.suppliers (lower(trim(name)));
create trigger touch before update on srm.suppliers for each row execute function app.touch();
create trigger track after insert or update or delete on srm.suppliers for each row execute function audit.track();

-- not_needed | pending (sent, no completed review) | ok | failed | overdue
create or replace function app.srm_review_state(s srm.suppliers) returns text
language sql stable set search_path = '' as $$
  select case when not s.needs_review then 'not_needed'
              when s.review_rating ilike 'unsatisf%' then 'failed'
              when s.review_valid_until is not null and s.review_valid_until < (now() at time zone 'Asia/Bangkok')::date then 'overdue'
              when s.review_rating is null then 'pending'
              else 'ok' end;
$$;

-- ---------- Procurement ----------
create table pc.settings (id int primary key default 1 check (id = 1), data jsonb not null default '{}', updated_at timestamptz not null default now());
insert into pc.settings (id, data) values (1, '{}') on conflict (id) do nothing;
create or replace function public.pc_settings() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'ladder', jsonb_build_array(jsonb_build_object('above', 50000, 'label', 'Managing Director', 'label_th', 'กรรมการผู้จัดการ', 'approver_id', null, 'backup_id', null)),
    'quotes_above', 100000, 'quotes_min', 3, 'single_source', true,
    'review_rule', 'block', 'it_check', true, 'ga_check', true, 'vat_pct', 7,
    'po_terms', 'Please quote our PO number on the delivery note. Goods are checked on arrival.',
    'po_terms_th', 'กรุณาระบุเลขที่ใบสั่งซื้อในใบส่งของ สินค้าจะได้รับการตรวจสอบเมื่อส่งถึง',
    'categories', jsonb_build_array(
      jsonb_build_object('key', 'stock', 'en', 'Supplies (Facility stock)', 'th', 'วัสดุสิ้นเปลือง (สต็อก)'),
      jsonb_build_object('key', 'it', 'en', 'IT equipment and software', 'th', 'อุปกรณ์และซอฟต์แวร์ไอที'),
      jsonb_build_object('key', 'facility', 'en', 'Furniture and building equipment', 'th', 'เฟอร์นิเจอร์และอุปกรณ์อาคาร'),
      jsonb_build_object('key', 'service', 'en', 'Services', 'th', 'บริการ'),
      jsonb_build_object('key', 'other', 'en', 'Other', 'th', 'อื่นๆ')))
    || coalesce((select s.data from pc.settings s where s.id = 1), '{}') where app.me() is not null;
$$;

create table pc.requisitions (
  id          uuid primary key default gen_random_uuid(),
  ref         text not null unique,
  employee_id uuid not null references people.employees(id),
  unit_id     uuid references people.units(id) on delete set null,
  site_id     uuid references ops.sites(id) on delete set null,     -- where it should be delivered
  needed_by   date,
  reason      text not null check (length(trim(reason)) between 1 and 2000),
  supplier_hint text,
  files       text[] not null default '{}',
  total       numeric(14, 2) not null default 0,
  status      text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled', 'ordered', 'received')),
  decided_at  timestamptz,
  note        text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index on pc.requisitions (employee_id, created_at desc);
create trigger touch before update on pc.requisitions for each row execute function app.touch();
create trigger track after insert or update or delete on pc.requisitions for each row execute function audit.track();

create table pc.req_lines (
  id          uuid primary key default gen_random_uuid(),
  req_id      uuid not null references pc.requisitions(id) on delete cascade,
  line_no     int not null,
  description text not null check (length(trim(description)) between 1 and 500),
  category    text not null default 'other',
  stock_item_id uuid references ops.stock_items(id) on delete set null,
  is_asset    boolean not null default false,
  qty         numeric(12, 2) not null check (qty > 0),
  unit        text not null default 'pcs',
  est_price   numeric(14, 2) not null default 0 check (est_price >= 0),
  order_line_id uuid,
  unique (req_id, line_no)
);
create trigger track after insert or update or delete on pc.req_lines for each row execute function audit.track();

create table pc.approvals (
  id          uuid primary key default gen_random_uuid(),
  req_id      uuid not null references pc.requisitions(id) on delete cascade,
  step        int not null,
  kind        text not null check (kind in ('supervisor', 'it', 'facility', 'ladder')),
  label       text not null,
  label_th    text,
  approver_id uuid references people.employees(id) on delete set null,
  backup_id   uuid references people.employees(id) on delete set null,
  status      text not null default 'waiting' check (status in ('waiting', 'pending', 'approved', 'rejected', 'skipped')),
  decided_by  uuid references people.employees(id),
  decided_at  timestamptz,
  note        text
);
create index on pc.approvals (req_id, step);
create trigger track after insert or update or delete on pc.approvals for each row execute function audit.track();

create table pc.orders (
  id            uuid primary key default gen_random_uuid(),
  ref           text unique,                    -- given when issued
  supplier_id   uuid not null references srm.suppliers(id),
  site_id       uuid references ops.sites(id) on delete set null,
  deliver_to    text,
  deliver_by    date,
  payment_terms text,
  note          text,
  vat_pct       numeric(5, 2) not null default 7,
  single_source text,                           -- why fewer quotes than the rule asks for
  review_note   text,                           -- warnings shown when issued (supplier review)
  status        text not null default 'draft' check (status in ('draft', 'issued', 'partly_received', 'received', 'cancelled')),
  issued_by     uuid references people.employees(id),
  issued_at     timestamptz,
  cancelled_note text,
  created_by    uuid not null references people.employees(id),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create trigger touch before update on pc.orders for each row execute function app.touch();
create trigger track after insert or update or delete on pc.orders for each row execute function audit.track();

create table pc.order_lines (
  id          uuid primary key default gen_random_uuid(),
  order_id    uuid not null references pc.orders(id) on delete cascade,
  req_line_id uuid references pc.req_lines(id) on delete set null,
  line_no     int not null,
  description text not null,
  qty         numeric(12, 2) not null check (qty > 0),
  unit        text not null default 'pcs',
  unit_price  numeric(14, 2) not null default 0 check (unit_price >= 0),
  received_qty numeric(12, 2) not null default 0 check (received_qty >= 0)
);
alter table pc.req_lines add constraint req_lines_order_line_fk foreign key (order_line_id) references pc.order_lines(id) on delete set null;
create trigger track after insert or update or delete on pc.order_lines for each row execute function audit.track();

create table pc.quotes (
  id          uuid primary key default gen_random_uuid(),
  order_id    uuid not null references pc.orders(id) on delete cascade,
  supplier_id uuid references srm.suppliers(id) on delete set null,
  supplier_name text not null,
  amount      numeric(14, 2) check (amount is null or amount >= 0),
  file_path   text,
  chosen      boolean not null default false,
  note        text,
  created_by  uuid not null references people.employees(id),
  created_at  timestamptz not null default now()
);
create trigger track after insert or update or delete on pc.quotes for each row execute function audit.track();

create table pc.receipts (
  id          uuid primary key default gen_random_uuid(),
  ref         text not null unique,
  order_id    uuid not null references pc.orders(id) on delete cascade,
  received_by uuid not null references people.employees(id),
  received_on date not null,
  note        text,
  created_at  timestamptz not null default now()
);
create table pc.receipt_lines (
  receipt_id    uuid not null references pc.receipts(id) on delete cascade,
  order_line_id uuid not null references pc.order_lines(id) on delete cascade,
  qty           numeric(12, 2) not null check (qty > 0),
  primary key (receipt_id, order_line_id)
);
create trigger track after insert or update or delete on pc.receipts for each row execute function audit.track();

-- Equipment received, for IT or GA to register in Assets.
create table pc.asset_intake (
  id            uuid primary key default gen_random_uuid(),
  order_line_id uuid not null references pc.order_lines(id) on delete cascade,
  receipt_id    uuid references pc.receipts(id) on delete cascade,
  team          text not null check (team in ('it', 'facility')),
  description   text not null,
  qty           numeric(12, 2) not null,
  site_id       uuid references ops.sites(id) on delete set null,
  holder_id     uuid references people.employees(id) on delete set null,
  asset_ids     uuid[] not null default '{}',
  status        text not null default 'waiting' check (status in ('waiting', 'done')),
  done_by       uuid references people.employees(id),
  done_at       timestamptz,
  created_at    timestamptz not null default now()
);
create trigger track after insert or update or delete on pc.asset_intake for each row execute function audit.track();

-- Pulls of review results from eGRC (net request ids).
create table srm.pulls (req_id bigint primary key, sent_at timestamptz not null default now(), settled_at timestamptz, result text);
alter table srm.pulls enable row level security;

-- ---------- who sees what ----------
create or replace function app.pc_can_decide(a pc.approvals, p_requester uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.me() is not null and app.me() <> p_requester and a.status = 'pending' and (
      (a.kind = 'it' and app.is_it()) or (a.kind = 'facility' and app.is_fac())
   or (a.kind in ('supervisor', 'ladder') and app.me() in (a.approver_id, a.backup_id))
   or (a.kind in ('supervisor', 'ladder') and app.pc_role() = 'admin'
       and (a.approver_id is null or a.approver_id = p_requester) and (a.backup_id is null or a.backup_id = p_requester)));
$$;
create or replace function app.pc_sees_req(p_req uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.pc_role() is not null
      or exists (select 1 from pc.requisitions r where r.id = p_req and r.employee_id = app.me())
      or exists (select 1 from pc.approvals a join pc.requisitions r on r.id = a.req_id where a.req_id = p_req and a.status <> 'waiting'
                 and (app.me() in (a.approver_id, a.backup_id) or (a.kind = 'it' and app.is_it()) or (a.kind = 'facility' and app.is_fac())
                      or app.pc_can_decide(a, r.employee_id)));
$$;
create or replace function app.pc_sees_order(p_order uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.pc_role() is not null
      or exists (select 1 from pc.order_lines l join pc.req_lines rl on rl.id = l.req_line_id join pc.requisitions r on r.id = rl.req_id
                 join pc.orders o on o.id = l.order_id
                 where l.order_id = p_order and r.employee_id = app.me() and o.status <> 'draft');
$$;

alter table srm.suppliers enable row level security;
alter table pc.settings enable row level security;
alter table pc.requisitions enable row level security;
alter table pc.req_lines enable row level security;
alter table pc.approvals enable row level security;
alter table pc.orders enable row level security;
alter table pc.order_lines enable row level security;
alter table pc.quotes enable row level security;
alter table pc.receipts enable row level security;
alter table pc.receipt_lines enable row level security;
alter table pc.asset_intake enable row level security;
create policy read_suppliers on srm.suppliers for select to authenticated using ((select app.srm_role()) is not null);
create policy read_reqs on pc.requisitions for select to authenticated using ((select app.pc_sees_req(id)));
create policy read_req_lines on pc.req_lines for select to authenticated using ((select app.pc_sees_req(req_id)));
create policy read_approvals on pc.approvals for select to authenticated using ((select app.pc_sees_req(req_id)));
create policy read_orders on pc.orders for select to authenticated using ((select app.pc_sees_order(id)));
create policy read_order_lines on pc.order_lines for select to authenticated using ((select app.pc_sees_order(order_id)));
create policy read_quotes on pc.quotes for select to authenticated using ((select app.pc_role()) is not null);
create policy read_receipts on pc.receipts for select to authenticated using ((select app.pc_sees_order(order_id)));
create policy read_receipt_lines on pc.receipt_lines for select to authenticated using (exists (select 1 from pc.receipts r where r.id = receipt_id and (select app.pc_sees_order(r.order_id))));
create policy read_intake on pc.asset_intake for select to authenticated using ((select app.pc_role()) is not null or (team = 'it' and (select app.is_it())) or (team = 'facility' and (select app.is_fac())));
grant select on srm.suppliers, pc.requisitions, pc.req_lines, pc.approvals, pc.orders, pc.order_lines, pc.quotes, pc.receipts, pc.receipt_lines, pc.asset_intake to authenticated;

-- ---------- views ----------
create view public.srm_suppliers with (security_invoker = true) as
  select s.*, app.srm_review_state(s) review_state, app.person_name(s.created_by) created_by_name,
    (select count(*) from pc.orders o where o.supplier_id = s.id and o.status <> 'cancelled' and o.status <> 'draft')::int orders_n,
    (select count(*) from pc.receipts r join pc.orders o on o.id = r.order_id where o.supplier_id = s.id)::int receipts_n,
    (select round(100.0 * count(*) filter (where o.deliver_by is null or r.received_on <= o.deliver_by) / nullif(count(*), 0))
       from pc.receipts r join pc.orders o on o.id = r.order_id where o.supplier_id = s.id)::int on_time_pct
  from srm.suppliers s;
create view public.pc_requisitions with (security_invoker = true) as
  select r.*, app.person_name(r.employee_id) employee_name, u.name unit_name, st.code site_code, st.name site_name,
    (select count(*) from pc.req_lines l where l.req_id = r.id)::int lines_n,
    (select a.label from pc.approvals a where a.req_id = r.id and a.status = 'pending' order by a.step limit 1) waiting_on,
    exists (select 1 from pc.approvals a where a.req_id = r.id and app.pc_can_decide(a, r.employee_id)) can_decide
  from pc.requisitions r left join people.units u on u.id = r.unit_id left join ops.sites st on st.id = r.site_id;
create view public.pc_req_lines with (security_invoker = true) as
  select l.*, r.ref req_ref, r.status req_status, r.employee_id, app.person_name(r.employee_id) employee_name, r.site_id, r.needed_by,
    i.code stock_code, ol.order_id, o.ref order_ref, o.status order_status
  from pc.req_lines l join pc.requisitions r on r.id = l.req_id left join ops.stock_items i on i.id = l.stock_item_id
  left join pc.order_lines ol on ol.id = l.order_line_id left join pc.orders o on o.id = ol.order_id;
create view public.pc_approvals with (security_invoker = true) as
  select a.*, app.person_name(a.approver_id) approver_name, app.person_name(a.backup_id) backup_name, app.person_name(a.decided_by) decided_by_name,
    app.pc_can_decide(a, r.employee_id) can_decide
  from pc.approvals a join pc.requisitions r on r.id = a.req_id;
create view public.pc_orders with (security_invoker = true) as
  select o.*, s.code supplier_code, s.name supplier_name, s.name_th supplier_name_th, s.address supplier_address, s.reg_no supplier_reg_no,
    s.email supplier_email, s.phone supplier_phone, app.srm_review_state(s) supplier_review, s.status supplier_status,
    st.code site_code, st.name site_name, st.address site_address, app.person_name(o.issued_by) issued_by_name, app.person_name(o.created_by) created_by_name,
    (select coalesce(sum(l.qty * l.unit_price), 0) from pc.order_lines l where l.order_id = o.id)::numeric(14, 2) subtotal,
    (select count(*) from pc.quotes q where q.order_id = o.id)::int quotes_n
  from pc.orders o join srm.suppliers s on s.id = o.supplier_id left join ops.sites st on st.id = o.site_id;
create view public.pc_order_lines with (security_invoker = true) as
  select l.*, rl.req_id, r.ref req_ref, r.employee_id requester_id, app.person_name(r.employee_id) requester_name, rl.category, rl.is_asset, rl.stock_item_id,
    r.employee_id = app.me() mine
  from pc.order_lines l left join pc.req_lines rl on rl.id = l.req_line_id left join pc.requisitions r on r.id = rl.req_id;
create view public.pc_quotes with (security_invoker = true) as select q.*, app.person_name(q.created_by) created_by_name from pc.quotes q;
create view public.pc_receipts with (security_invoker = true) as
  select r.*, o.ref order_ref, app.person_name(r.received_by) received_by_name,
    (select coalesce(jsonb_agg(jsonb_build_object('order_line_id', x.order_line_id, 'qty', x.qty, 'description', l.description, 'unit', l.unit)), '[]')
       from pc.receipt_lines x join pc.order_lines l on l.id = x.order_line_id where x.receipt_id = r.id) lines
  from pc.receipts r join pc.orders o on o.id = r.order_id;
create view public.pc_asset_intake with (security_invoker = true) as
  select i.*, o.ref order_ref, s.name supplier_name, st.name site_name, app.person_name(i.holder_id) holder_name, app.person_name(i.done_by) done_by_name
  from pc.asset_intake i join pc.order_lines l on l.id = i.order_line_id join pc.orders o on o.id = l.order_id join srm.suppliers s on s.id = o.supplier_id
  left join ops.sites st on st.id = i.site_id;
grant select on public.srm_suppliers, public.pc_requisitions, public.pc_req_lines, public.pc_approvals, public.pc_orders, public.pc_order_lines,
  public.pc_quotes, public.pc_receipts, public.pc_asset_intake to authenticated;

-- ---------- suppliers: save, status, eGRC ----------
create or replace function app.srm_emit(s srm.suppliers) returns void
language sql security definer set search_path = '' as $$
  insert into outbox.events (type, source, subject, data) select 'suppliers.supplier.saved', 'suppliers',
    jsonb_build_object('supplier_id', s.id, 'code', s.code),
    jsonb_build_object('code', s.code, 'name', s.name, 'name_th', s.name_th, 'reg_no', s.reg_no, 'address', s.address, 'website', s.website,
      'categories', to_jsonb(s.categories), 'supplies', s.supplies, 'status', s.status,
      'contact_name', s.contacts -> 0 ->> 'name', 'contact_email', coalesce(s.contacts -> 0 ->> 'email', s.email), 'contact_phone', coalesce(s.contacts -> 0 ->> 'phone', s.phone),
      'handles_pd', s.handles_pd, 'critical', s.critical, 'site_access', s.site_access, 'system_access', s.system_access)
  where s.needs_review;
$$;

create or replace function public.srm_supplier_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_srm(); s srm.suppliers; old srm.suppliers; sid uuid := nullif(p->>'id', '')::uuid; c jsonb;
begin
  if coalesce(trim(p->>'name'), '') = '' then raise exception 'Type the supplier''s name.'; end if;
  c := coalesce(p->'contacts', '[]');
  if jsonb_typeof(c) <> 'array' or exists (select 1 from jsonb_array_elements(c) x where coalesce(trim(x->>'name'), '') = '') then raise exception 'Each contact needs a name.'; end if;
  if sid is not null then select * into old from srm.suppliers where id = sid for update; if old.id is null then raise exception 'Supplier not found.'; end if; end if;
  insert into srm.suppliers (id, code, name, name_th, reg_no, address, website, email, phone, categories, supplies, contacts, payment_terms,
    handles_pd, critical, site_access, system_access, note, created_by)
  values (coalesce(sid, gen_random_uuid()), coalesce(old.code, app.pc_next('SUP', false)), trim(p->>'name'), nullif(trim(p->>'name_th'), ''),
    nullif(trim(p->>'reg_no'), ''), nullif(trim(p->>'address'), ''), nullif(trim(p->>'website'), ''), nullif(lower(trim(p->>'email')), ''), nullif(trim(p->>'phone'), ''),
    coalesce((select array_agg(distinct trim(x)) from jsonb_array_elements_text(coalesce(p->'categories', '[]')) x where trim(x) <> ''), '{}'),
    nullif(trim(p->>'supplies'), ''), c, nullif(trim(p->>'payment_terms'), ''),
    coalesce((p->>'handles_pd')::boolean, false), coalesce((p->>'critical')::boolean, false), coalesce((p->>'site_access')::boolean, false),
    coalesce((p->>'system_access')::boolean, false), nullif(trim(p->>'note'), ''), coalesce(old.created_by, me))
  on conflict (id) do update set name = excluded.name, name_th = excluded.name_th, reg_no = excluded.reg_no, address = excluded.address, website = excluded.website,
    email = excluded.email, phone = excluded.phone, categories = excluded.categories, supplies = excluded.supplies, contacts = excluded.contacts,
    payment_terms = excluded.payment_terms, handles_pd = excluded.handles_pd, critical = excluded.critical, site_access = excluded.site_access,
    system_access = excluded.system_access, note = excluded.note
  returning * into s;
  perform app.srm_emit(s);
  return to_jsonb(s);
exception when unique_violation then raise exception 'A supplier with this name already exists.';
end $$;

create or replace function public.srm_supplier_status(p_id uuid, p_status text, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_srm(); s srm.suppliers;
begin
  if p_status not in ('active', 'on_hold', 'blocked') then raise exception 'Unknown status.'; end if;
  if p_status <> 'active' and coalesce(trim(p_note), '') = '' then raise exception 'Say why.'; end if;
  update srm.suppliers set status = p_status, status_note = nullif(trim(p_note), '') where id = p_id returning * into s;
  if s.id is null then raise exception 'Supplier not found.'; end if;
  perform app.srm_emit(s);
  return to_jsonb(s);
end $$;

-- Send every supplier that needs review to eGRC again (for the first link, or after eGRC was cleared).
create or replace function public.srm_send_all() returns int
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_srm(array['admin']); n int := 0; s srm.suppliers;
begin
  for s in select * from srm.suppliers where needs_review loop perform app.srm_emit(s); n := n + 1; end loop;
  return n;
end $$;

-- Review results from eGRC: core asks eGRC (signed), eGRC answers (signed), core checks the answer and saves it.
create or replace function srm.pull_reviews() returns text
language plpgsql security definer set search_path = '' as $$
declare secret text; body text; rid bigint; r record; resp jsonb; b text; it jsonb; n int := 0; ids jsonb;
begin
  select s.decrypted_secret into secret from vault.decrypted_secrets s where s.name = 'core_sync_secret';
  if secret is null then return 'no secret'; end if;
  -- settle answers that have come back
  for r in select p.req_id, h.status_code, h.content from srm.pulls p join net._http_response h on h.id = p.req_id where p.settled_at is null loop
    if r.status_code = 200 then
      begin
        resp := r.content::jsonb; b := resp ->> 'body';
        if b is null or encode(extensions.hmac(b, secret, 'sha256'), 'hex') <> (resp ->> 'sig') then
          update srm.pulls set settled_at = now(), result = 'bad signature' where req_id = r.req_id; continue; end if;
        for it in select * from jsonb_array_elements(coalesce(b::jsonb -> 'items', '[]')) loop
          update srm.suppliers set egrc_party_id = it ->> 'party_id', tier = nullif(it ->> 'tier', ''), review_rating = nullif(it ->> 'rating', ''),
              review_completed = nullif(it ->> 'completed_on', '')::date, review_valid_until = nullif(it ->> 'valid_until', '')::date,
              review_in_progress = coalesce((it ->> 'in_progress')::boolean, false), review_synced_at = now()
           where id = (it ->> 'core_id')::uuid;
          n := n + 1;
        end loop;
        update srm.pulls set settled_at = now(), result = n || ' updated' where req_id = r.req_id;
      exception when others then update srm.pulls set settled_at = now(), result = left(sqlerrm, 200) where req_id = r.req_id;
      end;
    else
      update srm.pulls set settled_at = now(), result = 'http ' || r.status_code where req_id = r.req_id;
    end if;
  end loop;
  delete from srm.pulls where sent_at < now() - interval '7 days';
  -- ask again for every supplier that needs review
  select jsonb_agg(s.id) into ids from srm.suppliers s where s.needs_review;
  if ids is null then return 'nothing to ask'; end if;
  body := jsonb_build_object('ts', floor(extract(epoch from now()))::bigint, 'ids', ids)::text;
  select net.http_post(
    url := 'https://zvmqgtfsictryhihveta.supabase.co/rest/v1/rpc/egrc_supplier_reviews',
    body := jsonb_build_object('p_body', body, 'p_sig', encode(extensions.hmac(body, secret, 'sha256'), 'hex')),
    headers := jsonb_build_object('Content-Type', 'application/json', 'apikey', 'sb_publishable_3dF9bBAaI1UssXK_TlQBTQ_yq1yDYcf'),
    timeout_milliseconds := 15000) into rid;
  insert into srm.pulls (req_id) values (rid);
  return 'asked for ' || jsonb_array_length(ids) || '; ' || n || ' updated';
end $$;
revoke all on function srm.pull_reviews() from public, anon, authenticated;
select cron.schedule('supplier-reviews-from-egrc', '*/30 * * * *', 'select srm.pull_reviews()');

create or replace function public.srm_refresh_reviews() returns text
language plpgsql security definer set search_path = '' as $$
begin perform app.need_srm(); return srm.pull_reviews(); end $$;

-- ---------- requisitions ----------
create or replace function public.pc_requisition_submit(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); e people.employees; r pc.requisitions; s jsonb := public.pc_settings(); ln jsonb; i int := 0; tot numeric := 0;
  cats text[]; has_it boolean := false; has_ga boolean := false; stp int := 1; lad jsonb; rid uuid := coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid());
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if coalesce(trim(p->>'reason'), '') = '' then raise exception 'Say why it is needed.'; end if;
  if jsonb_typeof(p->'lines') <> 'array' or jsonb_array_length(p->'lines') = 0 then raise exception 'Add at least one item.'; end if;
  if jsonb_array_length(p->'lines') > 50 then raise exception 'Up to 50 items per requisition.'; end if;
  if exists (select 1 from pc.requisitions x where x.id = rid) then return (select to_jsonb(x) from pc.requisitions x where x.id = rid); end if;  -- sent twice
  select * into e from people.employees where id = me;
  select array_agg(c ->> 'key') into cats from jsonb_array_elements(s -> 'categories') c;
  insert into pc.requisitions (id, ref, employee_id, unit_id, site_id, needed_by, reason, supplier_hint, files)
  values (rid, app.pc_next('PR'), me, e.unit_id, coalesce(nullif(p->>'site_id', '')::uuid, e.site_id), nullif(p->>'needed_by', '')::date, trim(p->>'reason'),
    nullif(trim(p->>'supplier_hint'), ''), coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(p->'files', '[]')) x where x like 'req/' || rid || '/%'), '{}'))
  returning * into r;
  for ln in select * from jsonb_array_elements(p->'lines') loop
    i := i + 1;
    if coalesce(trim(ln->>'description'), '') = '' then raise exception 'Item % needs a description.', i; end if;
    if coalesce((ln->>'qty')::numeric, 0) <= 0 then raise exception 'Item % needs a quantity.', i; end if;
    if coalesce(ln->>'category', 'other') <> all (cats) then raise exception 'Item % has an unknown category.', i; end if;
    insert into pc.req_lines (req_id, line_no, description, category, stock_item_id, is_asset, qty, unit, est_price)
    values (r.id, i, trim(ln->>'description'), coalesce(ln->>'category', 'other'), case when ln->>'category' = 'stock' then nullif(ln->>'stock_item_id', '')::uuid end,
      coalesce((ln->>'is_asset')::boolean, false) and ln->>'category' in ('it', 'facility'),
      (ln->>'qty')::numeric, coalesce(nullif(trim(ln->>'unit'), ''), 'pcs'), coalesce(nullif(ln->>'est_price', '')::numeric, 0));
    tot := tot + (ln->>'qty')::numeric * coalesce(nullif(ln->>'est_price', '')::numeric, 0);
    has_it := has_it or ln->>'category' = 'it';
    has_ga := has_ga or ln->>'category' in ('facility', 'stock');
  end loop;
  update pc.requisitions set total = tot where id = r.id returning * into r;
  -- approval steps: supervisor, then IT / GA checks (together), then the amount ladder
  insert into pc.approvals (req_id, step, kind, label, label_th, approver_id) values (r.id, stp, 'supervisor', 'Supervisor', 'หัวหน้างาน', e.supervisor_id);
  if (has_it and coalesce((s->>'it_check')::boolean, true)) or (has_ga and coalesce((s->>'ga_check')::boolean, true)) then
    stp := stp + 1;
    if has_it and coalesce((s->>'it_check')::boolean, true) then insert into pc.approvals (req_id, step, kind, label, label_th) values (r.id, stp, 'it', 'IT check', 'ฝ่ายไอทีตรวจสอบ'); end if;
    if has_ga and coalesce((s->>'ga_check')::boolean, true) then insert into pc.approvals (req_id, step, kind, label, label_th) values (r.id, stp, 'facility', 'GA check', 'ฝ่ายธุรการตรวจสอบ'); end if;
  end if;
  for lad in select * from jsonb_array_elements(coalesce(s->'ladder', '[]')) x order by coalesce((x->>'above')::numeric, 0) loop
    if tot > coalesce((lad->>'above')::numeric, 0) then
      stp := stp + 1;
      insert into pc.approvals (req_id, step, kind, label, label_th, approver_id, backup_id)
      values (r.id, stp, 'ladder', coalesce(nullif(lad->>'label', ''), 'Approver'), nullif(lad->>'label_th', ''), nullif(lad->>'approver_id', '')::uuid, nullif(lad->>'backup_id', '')::uuid);
    end if;
  end loop;
  -- a supervisor who is the requester, or no supervisor: the step goes to the backup or Procurement admin (pc_can_decide)
  update pc.approvals set status = 'pending' where req_id = r.id and pc.approvals.step = 1;
  return to_jsonb(r);
end $$;

-- Moves a requisition on after a decision: next step pending, or approved when every step is done.
create or replace function app.pc_advance(p_req uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare nxt int;
begin
  if exists (select 1 from pc.approvals where req_id = p_req and status = 'pending') then return; end if;
  select min(step) into nxt from pc.approvals where req_id = p_req and status = 'waiting';
  if nxt is null then
    update pc.requisitions set status = 'approved', decided_at = now() where id = p_req and status = 'pending';
  else
    update pc.approvals set status = 'pending' where req_id = p_req and step = nxt;
  end if;
end $$;

create or replace function public.pc_decide(p_approval uuid, p_approve boolean, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); a pc.approvals; r pc.requisitions;
begin
  perform app.need_mfa();
  select * into a from pc.approvals where id = p_approval for update;
  if a.id is null then raise exception 'Approval not found.'; end if;
  select * into r from pc.requisitions where id = a.req_id for update;
  if r.status <> 'pending' then raise exception 'This requisition is no longer waiting for approval.'; end if;
  if r.employee_id = me then raise exception 'You cannot approve your own requisition.' using errcode = '42501'; end if;
  if not coalesce(app.pc_can_decide(a, r.employee_id), false) then raise exception 'This step is not yours to decide.' using errcode = '42501'; end if;
  if not p_approve and coalesce(trim(p_note), '') = '' then raise exception 'Say why it is turned down.'; end if;
  update pc.approvals set status = case when p_approve then 'approved' else 'rejected' end, decided_by = me, decided_at = now(), note = nullif(trim(p_note), '') where id = a.id;
  if p_approve then perform app.pc_advance(r.id);
  else
    update pc.approvals set status = 'skipped' where req_id = r.id and status in ('waiting', 'pending');
    update pc.requisitions set status = 'rejected', decided_at = now(), note = nullif(trim(p_note), '') where id = r.id;
  end if;
  return (select to_jsonb(x) from pc.requisitions x where x.id = r.id);
end $$;

create or replace function public.pc_requisition_cancel(p_id uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r pc.requisitions;
begin
  select * into r from pc.requisitions where id = p_id for update;
  if r.id is null then raise exception 'Requisition not found.'; end if;
  if r.employee_id <> me and coalesce(app.pc_role(), '') not in ('admin', 'accounting') then raise exception 'Only the requester or Accounting can cancel it.' using errcode = '42501'; end if;
  if r.status not in ('pending', 'approved') then raise exception 'It can only be cancelled before it is ordered.'; end if;
  if exists (select 1 from pc.req_lines l join pc.order_lines ol on ol.id = l.order_line_id join pc.orders o on o.id = ol.order_id where l.req_id = r.id and o.status <> 'cancelled') then
    raise exception 'Some items are already on a purchase order. Ask Accounting to take them off first.'; end if;
  update pc.approvals set status = 'skipped' where req_id = r.id and status in ('waiting', 'pending');
  update pc.requisitions set status = 'cancelled', note = nullif(trim(p_note), '') where id = r.id returning * into r;
  return to_jsonb(r);
end $$;

-- ---------- purchase orders ----------
create or replace function public.pc_order_create(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pc(); o pc.orders; sup srm.suppliers; l record; i int := 0; ids uuid[];
begin
  select * into sup from srm.suppliers where id = nullif(p->>'supplier_id', '')::uuid;
  if sup.id is null then raise exception 'Choose the supplier.'; end if;
  if sup.status = 'blocked' then raise exception 'This supplier is blocked.'; end if;
  select array_agg(x::uuid) into ids from jsonb_array_elements_text(coalesce(p->'line_ids', '[]')) x;
  if ids is null then raise exception 'Pick the requisition items to order.'; end if;
  insert into pc.orders (supplier_id, site_id, deliver_to, deliver_by, payment_terms, note, vat_pct, created_by)
  values (sup.id, nullif(p->>'site_id', '')::uuid, nullif(trim(p->>'deliver_to'), ''), nullif(p->>'deliver_by', '')::date,
    coalesce(nullif(trim(p->>'payment_terms'), ''), sup.payment_terms), nullif(trim(p->>'note'), ''), coalesce((public.pc_settings()->>'vat_pct')::numeric, 7), me)
  returning * into o;
  for l in select rl.* from pc.req_lines rl join pc.requisitions r on r.id = rl.req_id where rl.id = any (ids) order by r.ref, rl.line_no for update of rl loop
    if l.order_line_id is not null and exists (select 1 from pc.order_lines ol join pc.orders x on x.id = ol.order_id where ol.id = l.order_line_id and x.status <> 'cancelled') then
      raise exception 'An item is already on another order.'; end if;
    if (select r.status from pc.requisitions r where r.id = l.req_id) <> 'approved' then raise exception 'Only approved requisitions can be ordered.'; end if;
    i := i + 1;
    with nl as (insert into pc.order_lines (order_id, req_line_id, line_no, description, qty, unit, unit_price)
                values (o.id, l.id, i, l.description, l.qty, l.unit, l.est_price) returning id)
    update pc.req_lines set order_line_id = (select id from nl) where id = l.id;
  end loop;
  if i = 0 then raise exception 'None of those items can be ordered.'; end if;
  return to_jsonb(o);
end $$;

create or replace function public.pc_order_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pc(); o pc.orders; ln jsonb;
begin
  select * into o from pc.orders where id = (p->>'id')::uuid for update;
  if o.id is null then raise exception 'Order not found.'; end if;
  if o.status <> 'draft' then raise exception 'An issued order cannot be changed. Cancel it and make a new one.'; end if;
  update pc.orders set site_id = nullif(p->>'site_id', '')::uuid, deliver_to = nullif(trim(p->>'deliver_to'), ''), deliver_by = nullif(p->>'deliver_by', '')::date,
    payment_terms = nullif(trim(p->>'payment_terms'), ''), note = nullif(trim(p->>'note'), ''), vat_pct = coalesce(nullif(p->>'vat_pct', '')::numeric, vat_pct),
    single_source = nullif(trim(p->>'single_source'), '')
   where id = o.id returning * into o;
  for ln in select * from jsonb_array_elements(coalesce(p->'lines', '[]')) loop
    if coalesce((ln->>'qty')::numeric, 0) <= 0 then raise exception 'Each line needs a quantity.'; end if;
    update pc.order_lines set description = coalesce(nullif(trim(ln->>'description'), ''), description), qty = (ln->>'qty')::numeric,
      unit_price = coalesce(nullif(ln->>'unit_price', '')::numeric, 0) where id = (ln->>'id')::uuid and order_id = o.id;
  end loop;
  return to_jsonb(o);
end $$;

-- Take a line off a draft order; the requisition item goes back to "to order".
create or replace function public.pc_order_line_remove(p_line uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pc(); l pc.order_lines;
begin
  select * into l from pc.order_lines where id = p_line;
  if l.id is null then raise exception 'Line not found.'; end if;
  if (select status from pc.orders where id = l.order_id) <> 'draft' then raise exception 'Only lines on a draft order can be taken off.'; end if;
  update pc.req_lines set order_line_id = null where order_line_id = l.id;
  delete from pc.order_lines where id = l.id;
end $$;

create or replace function public.pc_quote_add(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pc(); q pc.quotes; o pc.orders;
begin
  select * into o from pc.orders where id = (p->>'order_id')::uuid;
  if o.id is null then raise exception 'Order not found.'; end if;
  if o.status <> 'draft' then raise exception 'Quotes are added before the order is issued.'; end if;
  if coalesce(trim(p->>'supplier_name'), '') = '' and nullif(p->>'supplier_id', '') is null then raise exception 'Name the supplier that quoted.'; end if;
  if nullif(p->>'file_path', '') is not null and p->>'file_path' not like 'po/' || o.id || '/%' then raise exception 'File in the wrong place.'; end if;
  insert into pc.quotes (order_id, supplier_id, supplier_name, amount, file_path, chosen, note, created_by)
  values (o.id, nullif(p->>'supplier_id', '')::uuid,
    coalesce(nullif(trim(p->>'supplier_name'), ''), (select s.name from srm.suppliers s where s.id = nullif(p->>'supplier_id', '')::uuid)),
    nullif(p->>'amount', '')::numeric, nullif(p->>'file_path', ''), coalesce((p->>'chosen')::boolean, false), nullif(trim(p->>'note'), ''), me)
  returning * into q;
  return to_jsonb(q);
end $$;
create or replace function public.pc_quote_remove(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pc();
begin
  if (select o.status from pc.quotes q join pc.orders o on o.id = q.order_id where q.id = p_id) <> 'draft' then raise exception 'Quotes of an issued order stay.'; end if;
  delete from pc.quotes where id = p_id;
end $$;

-- What stops or warns an order before it is issued (the page shows these before the button).
create or replace function public.pc_order_checks(p_order uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare o pc.orders; s srm.suppliers; st jsonb := public.pc_settings(); sub numeric; nq int; blocks jsonb := '[]'; warns jsonb := '[]'; rs text; rule text;
begin
  if app.pc_role() is null then raise exception 'You do not have access to Procurement.' using errcode = '42501'; end if;
  select * into o from pc.orders where id = p_order;
  if o.id is null then raise exception 'Order not found.'; end if;
  select * into s from srm.suppliers where id = o.supplier_id;
  select coalesce(sum(qty * unit_price), 0) into sub from pc.order_lines where order_id = o.id;
  select count(*) into nq from pc.quotes where order_id = o.id;
  if not exists (select 1 from pc.order_lines where order_id = o.id) then blocks := blocks || to_jsonb('The order has no lines.'::text); end if;
  if exists (select 1 from pc.order_lines where order_id = o.id and unit_price = 0) then warns := warns || to_jsonb('Some lines have no price.'::text); end if;
  if s.status = 'blocked' then blocks := blocks || to_jsonb('The supplier is blocked.'::text);
  elsif s.status = 'on_hold' then warns := warns || to_jsonb(('The supplier is on hold: ' || coalesce(s.status_note, ''))::text); end if;
  if sub > coalesce((st->>'quotes_above')::numeric, 100000) and nq < coalesce((st->>'quotes_min')::int, 3) then
    if coalesce((st->>'single_source')::boolean, true) and coalesce(trim(o.single_source), '') <> '' then
      warns := warns || to_jsonb(('Fewer quotes than the rule (' || nq || ' of ' || coalesce(st->>'quotes_min', '3') || '); reason given: ' || o.single_source)::text);
    else
      blocks := blocks || to_jsonb(('Orders over ' || to_char(coalesce((st->>'quotes_above')::numeric, 100000), 'FM999,999,999') || ' need ' || coalesce(st->>'quotes_min', '3')
        || ' quotes (' || nq || ' added)' || case when coalesce((st->>'single_source')::boolean, true) then ', or a reason for buying from one supplier' else '' end || '.')::text);
    end if;
  end if;
  rs := app.srm_review_state(s); rule := coalesce(st->>'review_rule', 'block');
  if rs in ('failed', 'overdue') and rule <> 'off' then
    if rule = 'block' then blocks := blocks || to_jsonb(('The supplier''s eGRC review is ' || rs || '.')::text);
    else warns := warns || to_jsonb(('The supplier''s eGRC review is ' || rs || '.')::text); end if;
  elsif rs = 'pending' and rule <> 'off' then
    warns := warns || to_jsonb('The supplier''s eGRC review is not finished yet.'::text);
  end if;
  return jsonb_build_object('subtotal', sub, 'quotes', nq, 'review', rs, 'blocks', blocks, 'warnings', warns);
end $$;

create or replace function public.pc_order_issue(p_order uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pc(); o pc.orders; chk jsonb;
begin
  select * into o from pc.orders where id = p_order for update;
  if o.id is null then raise exception 'Order not found.'; end if;
  if o.status <> 'draft' then raise exception 'This order is already issued.'; end if;
  chk := public.pc_order_checks(o.id);
  if jsonb_array_length(chk->'blocks') > 0 then raise exception '%', (select string_agg(x, ' ') from jsonb_array_elements_text(chk->'blocks') x); end if;
  update pc.orders set status = 'issued', ref = app.pc_next('PO'), issued_by = me, issued_at = now(),
    review_note = nullif((select string_agg(x, ' ') from jsonb_array_elements_text(chk->'warnings') x), '')
   where id = o.id returning * into o;
  -- a requisition is ordered once every item is on an issued order
  update pc.requisitions r set status = 'ordered' where r.status = 'approved'
     and r.id in (select rl.req_id from pc.order_lines l join pc.req_lines rl on rl.id = l.req_line_id where l.order_id = o.id)
     and not exists (select 1 from pc.req_lines rl left join pc.order_lines l on l.id = rl.order_line_id left join pc.orders x on x.id = l.order_id
                     where rl.req_id = r.id and (x.id is null or x.status in ('draft', 'cancelled')));
  return to_jsonb(o);
end $$;

create or replace function public.pc_order_cancel(p_order uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pc(); o pc.orders;
begin
  select * into o from pc.orders where id = p_order for update;
  if o.id is null then raise exception 'Order not found.'; end if;
  if o.status in ('received', 'cancelled') then raise exception 'This order is finished.'; end if;
  if exists (select 1 from pc.receipts where order_id = o.id) then raise exception 'Goods have arrived on this order, so it cannot be cancelled.'; end if;
  if o.status = 'draft' then
    update pc.req_lines set order_line_id = null where order_line_id in (select id from pc.order_lines where order_id = o.id);
    delete from pc.orders where id = o.id;
    return jsonb_build_object('deleted', true);
  end if;
  if coalesce(trim(p_note), '') = '' then raise exception 'Say why it is cancelled.'; end if;
  update pc.req_lines set order_line_id = null where order_line_id in (select id from pc.order_lines where order_id = o.id);
  update pc.requisitions r set status = 'approved' where r.status = 'ordered'
     and r.id in (select rl.req_id from pc.req_lines rl join pc.order_lines l on l.req_line_id = rl.id where l.order_id = o.id);
  update pc.orders set status = 'cancelled', cancelled_note = trim(p_note) where id = o.id returning * into o;
  return to_jsonb(o);
end $$;

-- ---------- goods receipt (the requester confirms) ----------
create or replace function public.pc_receive(p_order uuid, p_lines jsonb, p_on date, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); o pc.orders; g pc.receipts; ln jsonb; l pc.order_lines; rl pc.req_lines; rq pc.requisitions; q numeric; n int := 0;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  select * into o from pc.orders where id = p_order for update;
  if o.id is null then raise exception 'Order not found.'; end if;
  if o.status not in ('issued', 'partly_received') then raise exception 'Goods can be confirmed on issued orders only.'; end if;
  if p_on is null or p_on > (now() at time zone 'Asia/Bangkok')::date then raise exception 'Give the date the goods arrived.'; end if;
  insert into pc.receipts (ref, order_id, received_by, received_on, note) values (app.pc_next('GR'), o.id, me, p_on, nullif(trim(p_note), '')) returning * into g;
  for ln in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    q := coalesce(nullif(ln->>'qty', '')::numeric, 0);
    continue when q <= 0;
    select * into l from pc.order_lines where id = (ln->>'id')::uuid and order_id = o.id for update;
    if l.id is null then raise exception 'Line not found on this order.'; end if;
    select * into rl from pc.req_lines where id = l.req_line_id;
    select * into rq from pc.requisitions where id = rl.req_id;
    if rq.employee_id is distinct from me then raise exception 'Only the person who asked for "%" can confirm it arrived.', l.description using errcode = '42501'; end if;
    if l.received_qty + q > l.qty then raise exception 'More than ordered for "%".', l.description; end if;
    update pc.order_lines set received_qty = received_qty + q where id = l.id;
    insert into pc.receipt_lines (receipt_id, order_line_id, qty) values (g.id, l.id, q);
    -- supplies go into Facility stock at the delivery site; equipment waits for IT or GA to register it
    if rl.category = 'stock' and rl.stock_item_id is not null and coalesce(o.site_id, rq.site_id) is not null and q = trunc(q) then
      insert into ops.stock_moves (item_id, site_id, qty, kind, note, created_by)
      values (rl.stock_item_id, coalesce(o.site_id, rq.site_id), q::int, 'in', 'Goods receipt ' || g.ref || ' · ' || coalesce(o.ref, ''), me);
    end if;
    if rl.is_asset then
      insert into pc.asset_intake (order_line_id, receipt_id, team, description, qty, site_id, holder_id)
      values (l.id, g.id, rl.category, l.description, q, coalesce(o.site_id, rq.site_id), rq.employee_id);
    end if;
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'Enter how many of each item arrived.'; end if;
  update pc.orders set status = case when not exists (select 1 from pc.order_lines where order_id = o.id and received_qty < qty) then 'received' else 'partly_received' end
   where id = o.id;
  update pc.requisitions r set status = 'received' where r.status = 'ordered'
     and r.id in (select rl2.req_id from pc.order_lines l2 join pc.req_lines rl2 on rl2.id = l2.req_line_id where l2.order_id = o.id)
     and not exists (select 1 from pc.req_lines rl2 join pc.order_lines l2 on l2.id = rl2.order_line_id where rl2.req_id = r.id and l2.received_qty < l2.qty);
  return to_jsonb(g);
end $$;

-- IT or GA mark received equipment as registered (with the asset records they made in Assets).
create or replace function public.pc_intake_done(p_id uuid, p_assets uuid[]) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); i pc.asset_intake;
begin
  select * into i from pc.asset_intake where id = p_id for update;
  if i.id is null then raise exception 'Not found.'; end if;
  if not ((i.team = 'it' and app.is_it()) or (i.team = 'facility' and app.is_fac()) or app.is_admin()) then raise exception 'Only the % team can register this.', upper(i.team) using errcode = '42501'; end if;
  update pc.asset_intake set status = 'done', asset_ids = coalesce(p_assets, '{}'), done_by = me, done_at = now() where id = i.id returning * into i;
  return to_jsonb(i);
end $$;

-- ---------- settings and helpers ----------
create or replace function public.pc_settings_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pc(array['admin']); lad jsonb;
begin
  if jsonb_typeof(coalesce(p->'ladder', '[]')) <> 'array' then raise exception 'The approval ladder is a list.'; end if;
  for lad in select * from jsonb_array_elements(coalesce(p->'ladder', '[]')) loop
    if coalesce((lad->>'above')::numeric, -1) < 0 then raise exception 'Each approval step needs an amount.'; end if;
    if coalesce(trim(lad->>'label'), '') = '' then raise exception 'Each approval step needs a name.'; end if;
    if nullif(lad->>'approver_id', '') is not null and lad->>'approver_id' = lad->>'backup_id' then raise exception 'The backup must be someone other than the approver.'; end if;
  end loop;
  if coalesce(p->>'review_rule', 'block') not in ('block', 'warn', 'off') then raise exception 'Unknown supplier review rule.'; end if;
  update pc.settings set data = (select jsonb_object_agg(k, v) from jsonb_each(p) as t(k, v)
     where k in ('ladder', 'quotes_above', 'quotes_min', 'single_source', 'review_rule', 'it_check', 'ga_check', 'vat_pct', 'po_terms', 'po_terms_th', 'categories')), updated_at = now()
   where id = 1;
  return public.pc_settings();
end $$;

-- People to pick as approvers, and the company details for the PO letterhead (from Business Development's settings).
create or replace function public.pc_people() returns table (id uuid, full_name text, employee_no text, "position" text)
language sql stable security definer set search_path = '' as $$
  select e.id, e.full_name, e.employee_no, e.position from people.employees e where e.status = 'active' and app.pc_role() is not null order by e.full_name;
$$;
create or replace function public.pc_company() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('name', s->>'company_name', 'name_th', s->>'company_name_th', 'address', s->>'company_address', 'address_th', s->>'company_address_th',
    'tax_no', s->>'company_tax_no', 'phone', s->>'company_phone')
  from (select coalesce((select st.value from app.settings st where st.key = 'bd.quote'), '{}'::jsonb) s) x where app.pc_role() is not null;
$$;

-- ---------- files: quotes and requisition attachments ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('pc-files', 'pc-files', false, 10485760, array['application/pdf', 'image/png', 'image/jpeg'])
on conflict (id) do nothing;
create policy pc_files_read on storage.objects for select to authenticated using (bucket_id = 'pc-files' and (
  (select app.pc_role()) is not null
  or ((storage.foldername(name))[1] = 'req'
      and case when (storage.foldername(name))[2] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
               then app.pc_sees_req(((storage.foldername(name))[2])::uuid) else false end)));
create policy pc_files_insert on storage.objects for insert to authenticated with check (bucket_id = 'pc-files' and (
  ((storage.foldername(name))[1] = 'po' and (select app.pc_role()) in ('admin', 'accounting'))
  or ((storage.foldername(name))[1] = 'req' and (select app.me()) is not null
      and (storage.foldername(name))[2] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      and not exists (select 1 from pc.requisitions r where r.id::text = (storage.foldername(name))[2]))));

revoke all on function app.pc_role(), app.srm_role(), app.need_pc(text[]), app.need_srm(text[]), app.pc_next(text, boolean), app.srm_review_state(srm.suppliers),
  app.pc_can_decide(pc.approvals, uuid), app.pc_sees_req(uuid), app.pc_sees_order(uuid), app.srm_emit(srm.suppliers), app.pc_advance(uuid) from public, anon;
grant execute on function app.pc_role(), app.srm_role(), app.srm_review_state(srm.suppliers), app.pc_can_decide(pc.approvals, uuid), app.pc_sees_req(uuid),
  app.pc_sees_order(uuid) to authenticated;
revoke all on function public.pc_settings(), public.srm_supplier_save(jsonb), public.srm_supplier_status(uuid, text, text), public.srm_send_all(), public.srm_refresh_reviews(),
  public.pc_requisition_submit(jsonb), public.pc_decide(uuid, boolean, text), public.pc_requisition_cancel(uuid, text), public.pc_order_create(jsonb), public.pc_order_save(jsonb),
  public.pc_order_line_remove(uuid), public.pc_quote_add(jsonb), public.pc_quote_remove(uuid), public.pc_order_checks(uuid), public.pc_order_issue(uuid),
  public.pc_order_cancel(uuid, text), public.pc_receive(uuid, jsonb, date, text), public.pc_intake_done(uuid, uuid[]), public.pc_settings_save(jsonb),
  public.pc_people(), public.pc_company() from public, anon;
grant execute on function public.pc_settings(), public.srm_supplier_save(jsonb), public.srm_supplier_status(uuid, text, text), public.srm_send_all(), public.srm_refresh_reviews(),
  public.pc_requisition_submit(jsonb), public.pc_decide(uuid, boolean, text), public.pc_requisition_cancel(uuid, text), public.pc_order_create(jsonb), public.pc_order_save(jsonb),
  public.pc_order_line_remove(uuid), public.pc_quote_add(jsonb), public.pc_quote_remove(uuid), public.pc_order_checks(uuid), public.pc_order_issue(uuid),
  public.pc_order_cancel(uuid, text), public.pc_receive(uuid, jsonb, date, text), public.pc_intake_done(uuid, uuid[]), public.pc_settings_save(jsonb),
  public.pc_people(), public.pc_company() to authenticated;

-- Clear data: procurement records go together; suppliers are their own group (cleared after procurement).
do $p$
declare g text := pg_get_functiondef('app.clear_groups()'::regprocedure); o text := pg_get_functiondef('app.clear_order()'::regprocedure);
begin
  if position('pc.requisitions' in g) = 0 then
    if position(E'  (''projects'', ' in g) = 0 then raise exception 'clear_groups changed'; end if;
    execute replace(g, E'  (''projects'', ', E'  (''procurement'', ''Procurement'', ''Purchase requisitions, approvals, purchase orders, quotes and goods receipts'', ''ใบขอซื้อ การอนุมัติ ใบสั่งซื้อ ใบเสนอราคา และการรับสินค้า'', array[''pc.asset_intake'', ''pc.receipt_lines'', ''pc.receipts'', ''pc.quotes'', ''pc.order_lines'', ''pc.req_lines'', ''pc.approvals'', ''pc.orders'', ''pc.requisitions''], ''{}'', false, 26),\n  (''suppliers'', ''Suppliers'', ''The supplier list (clear Procurement first)'', ''รายชื่อผู้ขาย (ล้างข้อมูลจัดซื้อก่อน)'', array[''srm.suppliers''], ''{}'', false, 27),\n  (''projects'', ');
  end if;
  if position('pc.requisitions' in o) = 0 then
    if position('select array[''pm.comments''' in o) = 0 then raise exception 'clear_order changed'; end if;
    execute replace(o, 'select array[''pm.comments''', 'select array[''pc.asset_intake'', ''pc.receipt_lines'', ''pc.receipts'', ''pc.quotes'', ''pc.order_lines'', ''pc.req_lines'', ''pc.approvals'', ''pc.orders'', ''pc.requisitions'', ''srm.suppliers'', ''pm.comments''');
  end if;
end $p$;
