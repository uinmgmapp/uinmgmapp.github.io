-- Project Management, part 1: customer project profile and the open / change / cancel / reinstate request (paper form FM-BDD-01).
-- Sales admin prepares the profile (usually from a Business Development contract handover) and the security questions,
-- then submits a request. The eight departments review at the same time, each with its own checklist and comments;
-- then the project staff, the BD manager and the Managing Director approve in turn. Implementation then confirms the start.
create schema if not exists pm;
grant usage on schema pm to authenticated;

-- Access: Admin > Employees > Access, platform 'projects': admin (settings), salesadmin (prepares and submits), member (sees projects).
create or replace function app.pm_role() returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_admin() then 'admin' else (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'projects') end;
$$;
create or replace function app.need_pm(p_roles text[] default array['admin', 'salesadmin']) returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  if me is null or coalesce(app.pm_role(), '') <> all (p_roles) then raise exception 'You do not have access to do this in Project Management.' using errcode = '42501'; end if;
  perform app.need_mfa();
  return me;
end $$;

-- Departments that review, with who reviews (normally the head) and a backup, and each one's own checklist.
create table pm.departments (
  key         text primary key check (key ~ '^[a-z_]{2,30}$'),
  name        text not null,
  name_th     text,
  stage       int not null default 1 check (stage between 1 and 9),   -- 1 = reviews at the same time; 2, 3, 4 = sign in turn after that
  sort        int not null default 0,
  reviewer_id uuid references people.employees(id) on delete set null,
  backup_id   uuid references people.employees(id) on delete set null,
  checklist   jsonb not null default '[]' check (jsonb_typeof(checklist) = 'array'),   -- [{key, q, q_th}]
  active      boolean not null default true,
  updated_at  timestamptz not null default now()
);
create trigger touch before update on pm.departments for each row execute function app.touch();
create trigger track after insert or update or delete on pm.departments for each row execute function audit.track();

-- Security questions answered while setting up the project profile.
create table pm.questions (
  id       uuid primary key default gen_random_uuid(),
  key      text not null unique check (key ~ '^[a-z0-9_]{2,40}$'),
  q        text not null,
  q_th     text,
  help     text,
  kind     text not null default 'yesno' check (kind in ('yesno', 'text')),
  risk_if_yes text check (risk_if_yes in ('medium', 'high')),        -- a yes raises the risk level to this
  risk_if_no  text check (risk_if_no in ('medium', 'high')),         -- a no raises it (for safeguards that should be there)
  dept_key text references pm.departments(key) on delete set null,   -- the department that checks this answer
  sort     int not null default 0,
  active   boolean not null default true,
  updated_at timestamptz not null default now()
);
create trigger touch before update on pm.questions for each row execute function app.touch();
create trigger track after insert or update or delete on pm.questions for each row execute function audit.track();

create table pm.projects (
  id               uuid primary key default gen_random_uuid(),
  code             text not null,
  name             text not null,
  customer_id      uuid references bd.customers(id) on delete set null,
  contract_id      uuid references bd.contracts(id) on delete set null,
  customer_name    text not null,
  customer_address text,
  contact_name     text,
  contact_email    text,
  contact_phone    text,
  employment_type  text,
  headcount        int check (headcount is null or headcount between 0 and 100000),
  contract_start   date,
  contract_end     date,
  start_on         date,
  start_note       text,
  unit_ids         uuid[] not null default '{}',
  responsible_note text,
  details          text,
  security         jsonb not null default '{}',     -- {question key: {a: 'yes'|'no'|text, note}}
  risk_level       text check (risk_level in ('low', 'medium', 'high')),
  status           text not null default 'draft' check (status in ('draft', 'in_review', 'approved', 'commenced', 'cancelled')),
  commenced_on     date,
  commenced_by     uuid references people.employees(id) on delete set null,
  commenced_at     timestamptz,
  created_by       uuid not null references people.employees(id),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  check (contract_end is null or contract_start is null or contract_end >= contract_start)
);
create unique index projects_code_unique on pm.projects (lower(trim(code)));
create trigger touch before update on pm.projects for each row execute function app.touch();
create trigger track after insert or update or delete on pm.projects for each row execute function audit.track();

create table pm.doc_days (day date primary key, n int not null default 0);

create table pm.requests (
  id           uuid primary key default gen_random_uuid(),
  doc_no       text not null unique,
  project_id   uuid not null references pm.projects(id) on delete cascade,
  kind         text not null check (kind in ('open', 'change', 'cancel', 'reinstate')),
  note         text,
  snapshot     jsonb not null,           -- the profile as submitted
  stage        int not null default 1,
  status       text not null default 'in_review' check (status in ('in_review', 'sent_back', 'approved', 'withdrawn')),
  submitted_by uuid not null references people.employees(id),
  submitted_at timestamptz not null default now(),
  decided_at   timestamptz,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create index on pm.requests (project_id, submitted_at desc);
create trigger touch before update on pm.requests for each row execute function app.touch();
create trigger track after insert or update or delete on pm.requests for each row execute function audit.track();

create table pm.reviews (
  id          uuid primary key default gen_random_uuid(),
  request_id  uuid not null references pm.requests(id) on delete cascade,
  dept_key    text not null references pm.departments(key),
  stage       int not null,
  sort        int not null default 0,
  checklist   jsonb not null default '[]',   -- the department's checklist when the request was sent
  answers     jsonb not null default '{}',   -- {item key: true|false}
  details     text,
  status      text not null default 'pending' check (status in ('pending', 'approved', 'sent_back')),
  decided_by  uuid references people.employees(id),
  decided_at  timestamptz,
  unique (request_id, dept_key)
);
create trigger track after insert or update or delete on pm.reviews for each row execute function audit.track();

create table pm.comments (
  id         uuid primary key default gen_random_uuid(),
  request_id uuid not null references pm.requests(id) on delete cascade,
  dept_key   text references pm.departments(key) on delete set null,
  body       text not null check (length(body) between 1 and 4000),
  created_by uuid not null references people.employees(id),
  created_at timestamptz not null default now()
);
create trigger track after insert or update or delete on pm.comments for each row execute function audit.track();

-- Who may see projects: the Project Management team, Business Development's head, sales admin and implementation,
-- and anyone who reviews for a department.
create or replace function app.pm_sees() returns boolean
language sql stable security definer set search_path = '' as $$
  select app.pm_role() is not null or coalesce(app.bd_role() in ('head', 'salesadmin', 'implementation'), false)
      or exists (select 1 from pm.departments d where app.me() in (d.reviewer_id, d.backup_id));
$$;
create or replace function app.pm_reviews_for(p_dept text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from pm.departments d where d.key = p_dept and app.me() is not null and app.me() in (d.reviewer_id, d.backup_id));
$$;

alter table pm.departments enable row level security;
alter table pm.questions enable row level security;
alter table pm.projects enable row level security;
alter table pm.requests enable row level security;
alter table pm.reviews enable row level security;
alter table pm.comments enable row level security;
alter table pm.doc_days enable row level security;
create policy read_depts on pm.departments for select to authenticated using ((select app.pm_sees()));
create policy read_questions on pm.questions for select to authenticated using ((select app.pm_sees()));
create policy read_projects on pm.projects for select to authenticated using ((select app.pm_sees()));
create policy read_requests on pm.requests for select to authenticated using ((select app.pm_sees()));
create policy read_reviews on pm.reviews for select to authenticated using ((select app.pm_sees()));
create policy read_comments on pm.comments for select to authenticated using ((select app.pm_sees()));
grant select on pm.departments, pm.questions, pm.projects, pm.requests, pm.reviews, pm.comments to authenticated;

create view public.pm_departments with (security_invoker = true) as
  select d.*, app.person_name(d.reviewer_id) reviewer_name, app.person_name(d.backup_id) backup_name from pm.departments d;
create view public.pm_questions with (security_invoker = true) as select * from pm.questions;
create view public.pm_projects with (security_invoker = true) as
  select p.*, c.code customer_code, k.ref contract_ref, app.person_name(p.created_by) created_by_name, app.person_name(p.commenced_by) commenced_by_name,
    (select coalesce(jsonb_agg(u.name order by u.code), '[]') from people.units u where u.id = any (p.unit_ids)) unit_names,
    (select r.id from pm.requests r where r.project_id = p.id order by r.submitted_at desc limit 1) last_request_id
  from pm.projects p left join bd.customers c on c.id = p.customer_id left join bd.contracts k on k.id = p.contract_id;
create view public.pm_requests with (security_invoker = true) as
  select r.*, p.code project_code, p.name project_name, p.customer_name, app.person_name(r.submitted_by) submitted_by_name from pm.requests r join pm.projects p on p.id = r.project_id;
create view public.pm_reviews with (security_invoker = true) as
  select v.*, d.name dept_name, d.name_th dept_name_th, app.person_name(v.decided_by) decided_by_name,
    app.me() in (d.reviewer_id, d.backup_id) mine, r.stage = v.stage and r.status = 'in_review' and v.status = 'pending' open_now
  from pm.reviews v join pm.departments d on d.key = v.dept_key join pm.requests r on r.id = v.request_id;
create view public.pm_comments with (security_invoker = true) as
  select c.*, app.person_name(c.created_by) created_by_name, d.name dept_name from pm.comments c left join pm.departments d on d.key = c.dept_key;
grant select on public.pm_departments, public.pm_questions, public.pm_projects, public.pm_requests, public.pm_reviews, public.pm_comments to authenticated;

-- ---------- defaults (editable in Settings) ----------
insert into pm.departments (key, name, name_th, stage, sort, checklist) values
 ('acc_fin', 'Accounting and Finance', 'บัญชีและการเงิน', 1, 1, '[{"key":"rate","q":"Billing rate and payment terms match the contract","q_th":"อัตราค่าบริการและเงื่อนไขการชำระเงินตรงกับสัญญา"},{"key":"credit","q":"Customer credit or deposit has been checked","q_th":"ตรวจสอบเครดิตหรือเงินประกันของลูกค้าแล้ว"},{"key":"code","q":"Project code and cost centre are set up in accounting","q_th":"ตั้งรหัสโครงการและศูนย์ต้นทุนในระบบบัญชีแล้ว"}]'),
 ('hr', 'Human Resources', 'ทรัพยากรบุคคล', 1, 2, '[{"key":"hire","q":"The headcount and positions can be filled by the start date","q_th":"สรรหาพนักงานตามจำนวนและตำแหน่งได้ทันวันเริ่มงาน"},{"key":"pay","q":"Employment type, pay and benefits are agreed","q_th":"ตกลงประเภทการจ้าง ค่าจ้าง และสวัสดิการแล้ว"},{"key":"checks","q":"Background checks are arranged if the customer needs them","q_th":"จัดการตรวจสอบประวัติแล้วหากลูกค้ากำหนด"}]'),
 ('delivery', 'Delivery', 'Delivery', 1, 3, '[{"key":"plan","q":"There is a plan to fill every position by the start date","q_th":"มีแผนจัดหาพนักงานครบทุกตำแหน่งทันวันเริ่มงาน"},{"key":"cover","q":"There is cover for absence and staff who leave","q_th":"มีแผนทดแทนเมื่อพนักงานขาดหรือลาออก"}]'),
 ('operation', 'Operation', 'Operation', 1, 4, '[{"key":"sup","q":"A supervisor is assigned to the project","q_th":"มอบหมายหัวหน้างานดูแลโครงการแล้ว"},{"key":"site","q":"Work site, shifts and how staff clock in are agreed","q_th":"ตกลงสถานที่ทำงาน กะ และวิธีลงเวลาแล้ว"},{"key":"kit","q":"Uniforms and equipment are ready","q_th":"เตรียมเครื่องแบบและอุปกรณ์พร้อมแล้ว"}]'),
 ('cx', 'Customer Experience', 'Customer Experience', 1, 5, '[{"key":"contact","q":"Customer contact and reporting schedule are agreed","q_th":"ตกลงผู้ติดต่อและรอบการรายงานกับลูกค้าแล้ว"},{"key":"sla","q":"Service levels and the complaint process are agreed","q_th":"ตกลงระดับการให้บริการและขั้นตอนการรับเรื่องร้องเรียนแล้ว"}]'),
 ('it_ops', 'IT Operation', 'IT Operation', 1, 6, '[{"key":"devices","q":"Accounts, devices and access the staff need are listed and ready","q_th":"ระบุและเตรียมบัญชีผู้ใช้ อุปกรณ์ และสิทธิ์ที่พนักงานต้องใช้แล้ว"},{"key":"custsys","q":"Access to the customer''s systems is approved, if needed","q_th":"ได้รับอนุมัติสิทธิ์เข้าระบบของลูกค้าแล้ว (ถ้ามี)"}]'),
 ('app_support', 'Application Support', 'Application Support', 1, 7, '[{"key":"apps","q":"Apps the project needs (field app, timekeeping) are set up","q_th":"ตั้งค่าแอปที่โครงการต้องใช้ (แอปภาคสนาม การลงเวลา) แล้ว"},{"key":"train","q":"Staff training on the apps is planned","q_th":"วางแผนอบรมการใช้แอปให้พนักงานแล้ว"}]'),
 ('gov_comp', 'Governance and Compliance', 'Governance and Compliance', 1, 8, '[{"key":"risk","q":"Security answers are reviewed and the risk level is agreed","q_th":"ทบทวนคำตอบด้านความปลอดภัยและยืนยันระดับความเสี่ยงแล้ว"},{"key":"nda","q":"Confidentiality and data protection terms are in the contract","q_th":"สัญญามีข้อตกลงการรักษาความลับและการคุ้มครองข้อมูลแล้ว"},{"key":"pdpa","q":"Personal data handling meets PDPA (notices, consent, retention)","q_th":"การจัดการข้อมูลส่วนบุคคลเป็นไปตาม PDPA (การแจ้ง ความยินยอม ระยะเวลาเก็บ)"}]'),
 ('project_staff', 'Marketing and project staff', 'เจ้าหน้าที่ฝ่ายการขายและการตลาดผู้ดูแลโครงการ', 2, 9, '[{"key":"match","q":"The profile matches the signed contract","q_th":"ข้อมูลโครงการตรงกับสัญญาที่ลงนาม"}]'),
 ('bd_manager', 'Business Development manager', 'ผู้จัดการฝ่ายพัฒนาธุรกิจและการตลาด', 3, 10, '[{"key":"terms","q":"Commercial terms are approved","q_th":"อนุมัติเงื่อนไขทางการค้าแล้ว"}]'),
 ('md', 'Managing Director', 'กรรมการผู้จัดการ', 4, 11, '[{"key":"go","q":"Approved to start","q_th":"อนุมัติให้เริ่มโครงการ"}]');

insert into pm.questions (key, q, q_th, help, kind, risk_if_yes, risk_if_no, dept_key, sort) values
 ('pd', 'Will our staff see or handle personal data of the customer''s staff or customers?', 'พนักงานของเราจะเห็นหรือจัดการข้อมูลส่วนบุคคลของพนักงานหรือลูกค้าของลูกค้าหรือไม่', 'For example names, phone numbers, addresses, ID card copies.', 'yesno', 'medium', null, 'gov_comp', 1),
 ('spd', 'Will they handle sensitive personal data (health, criminal records, ID numbers, bank details, biometrics)?', 'จะจัดการข้อมูลส่วนบุคคลที่อ่อนไหว (สุขภาพ ประวัติอาชญากรรม เลขบัตร บัญชีธนาคาร ข้อมูลชีวภาพ) หรือไม่', null, 'yesno', 'high', null, 'gov_comp', 2),
 ('custsys', 'Will our staff use the customer''s computers, systems or accounts?', 'พนักงานของเราจะใช้คอมพิวเตอร์ ระบบ หรือบัญชีผู้ใช้ของลูกค้าหรือไม่', null, 'yesno', 'medium', null, 'it_ops', 3),
 ('ourkit', 'Will we give staff laptops, phones or accounts for this project?', 'เราจะจัดโน้ตบุ๊ก โทรศัพท์ หรือบัญชีผู้ใช้ให้พนักงานในโครงการนี้หรือไม่', null, 'yesno', null, null, 'it_ops', 4),
 ('datastore', 'Will the customer''s data be taken off their premises or kept on our systems?', 'ข้อมูลของลูกค้าจะถูกนำออกนอกสถานที่ของลูกค้าหรือเก็บในระบบของเราหรือไม่', null, 'yesno', 'high', null, 'gov_comp', 5),
 ('onsite', 'Will our staff work at the customer''s site?', 'พนักงานของเราจะทำงานที่สถานที่ของลูกค้าหรือไม่', null, 'yesno', null, null, 'operation', 6),
 ('valuables', 'Will staff handle cash, valuables or the customer''s goods?', 'พนักงานจะดูแลเงินสด ของมีค่า หรือสินค้าของลูกค้าหรือไม่', null, 'yesno', 'medium', null, 'operation', 7),
 ('nda', 'Does the contract have confidentiality and data protection terms?', 'สัญญามีข้อตกลงการรักษาความลับและการคุ้มครองข้อมูลหรือไม่', null, 'yesno', null, 'medium', 'gov_comp', 8),
 ('screening', 'Does the customer require background checks or security training for staff?', 'ลูกค้ากำหนดให้ตรวจสอบประวัติหรืออบรมด้านความปลอดภัยให้พนักงานหรือไม่', null, 'yesno', null, null, 'hr', 9),
 ('special', 'Any other security or compliance requirements from the customer (ISO, PDPA, audits)?', 'ข้อกำหนดด้านความปลอดภัยหรือการปฏิบัติตามกฎเกณฑ์อื่นจากลูกค้า (ISO, PDPA, การตรวจสอบ)', null, 'text', null, null, 'gov_comp', 10);

-- ---------- functions ----------
create or replace function app.pm_risk(p_answers jsonb) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce(max(case
      when q.kind = 'yesno' and p_answers -> q.key ->> 'a' = 'yes' and q.risk_if_yes = 'high' then 3
      when q.kind = 'yesno' and p_answers -> q.key ->> 'a' = 'no' and q.risk_if_no = 'high' then 3
      when q.kind = 'yesno' and p_answers -> q.key ->> 'a' = 'yes' and q.risk_if_yes = 'medium' then 2
      when q.kind = 'yesno' and p_answers -> q.key ->> 'a' = 'no' and q.risk_if_no = 'medium' then 2
      else 1 end), 1)
    ::text from pm.questions q where q.active;
$$;

create or replace function public.pm_people() returns table (id uuid, full_name text, employee_no text, unit_name text, "position" text)
language sql stable security definer set search_path = '' as $$
  select e.id, e.full_name, e.employee_no, u.name, e.position from people.employees e left join people.units u on u.id = e.unit_id
   where e.status = 'active' and app.pm_sees() order by e.full_name;
$$;

-- The profile. Sales admin fills it, from a contract handover or by hand. It can change only while no request is waiting.
create or replace function public.pm_project_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pm(); pid uuid := nullif(p->>'id', '')::uuid; x pm.projects; k bd.contracts; c bd.customers; units uuid[];
begin
  if coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the project a name.'; end if;
  if coalesce(trim(p->>'code'), '') = '' then raise exception 'Give the project a code.'; end if;
  if exists (select 1 from pm.projects y where lower(trim(y.code)) = lower(trim(p->>'code')) and y.id is distinct from pid) then raise exception 'Another project already uses this code.'; end if;
  if nullif(p->>'contract_id', '') is not null then select * into k from bd.contracts where id = (p->>'contract_id')::uuid; end if;
  if nullif(p->>'customer_id', '') is not null then select * into c from bd.customers where id = (p->>'customer_id')::uuid;
  elsif k.id is not null then select * into c from bd.customers where id = k.customer_id; end if;
  if coalesce(trim(p->>'customer_name'), c.name, '') = '' then raise exception 'Give the customer''s name.'; end if;
  if nullif(trim(p->>'contact_email'), '') is not null and trim(p->>'contact_email') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Check the coordinator''s email.'; end if;
  select coalesce(array_agg(u::uuid), '{}') into units from jsonb_array_elements_text(coalesce(p->'unit_ids', '[]')) u;
  if pid is not null then
    select * into x from pm.projects where id = pid for update;
    if x.id is null then raise exception 'Project not found.'; end if;
    if exists (select 1 from pm.requests r where r.project_id = pid and r.status = 'in_review') then raise exception 'A request for this project is being reviewed. Wait for it, or withdraw it first.'; end if;
  end if;
  insert into pm.projects (id, code, name, customer_id, contract_id, customer_name, customer_address, contact_name, contact_email, contact_phone,
    employment_type, headcount, contract_start, contract_end, start_on, start_note, unit_ids, responsible_note, details, created_by)
  values (coalesce(pid, gen_random_uuid()), trim(p->>'code'), trim(p->>'name'), c.id, k.id, coalesce(nullif(trim(p->>'customer_name'), ''), c.name),
    coalesce(nullif(trim(p->>'customer_address'), ''), c.address), nullif(trim(p->>'contact_name'), ''), nullif(trim(p->>'contact_email'), ''), nullif(trim(p->>'contact_phone'), ''),
    nullif(trim(p->>'employment_type'), ''), nullif(p->>'headcount', '')::int, coalesce(nullif(p->>'contract_start', '')::date, k.start_on), coalesce(nullif(p->>'contract_end', '')::date, k.end_on),
    nullif(p->>'start_on', '')::date, nullif(trim(p->>'start_note'), ''), units, nullif(trim(p->>'responsible_note'), ''), nullif(trim(p->>'details'), ''), me)
  on conflict (id) do update set code = excluded.code, name = excluded.name, customer_id = excluded.customer_id, contract_id = excluded.contract_id,
    customer_name = excluded.customer_name, customer_address = excluded.customer_address, contact_name = excluded.contact_name, contact_email = excluded.contact_email,
    contact_phone = excluded.contact_phone, employment_type = excluded.employment_type, headcount = excluded.headcount, contract_start = excluded.contract_start,
    contract_end = excluded.contract_end, start_on = excluded.start_on, start_note = excluded.start_note, unit_ids = excluded.unit_ids,
    responsible_note = excluded.responsible_note, details = excluded.details
  returning * into x;
  return to_jsonb(x);
end $$;

create or replace function public.pm_security_save(p_project uuid, p_answers jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pm(); x pm.projects; lvl int;
begin
  if jsonb_typeof(p_answers) <> 'object' then raise exception 'Answers are missing.'; end if;
  if exists (select 1 from pm.requests r where r.project_id = p_project and r.status = 'in_review') then raise exception 'A request for this project is being reviewed. Wait for it, or withdraw it first.'; end if;
  lvl := app.pm_risk(p_answers)::int;
  update pm.projects set security = p_answers, risk_level = case lvl when 3 then 'high' when 2 then 'medium' else 'low' end where id = p_project returning * into x;
  if x.id is null then raise exception 'Project not found.'; end if;
  return to_jsonb(x);
end $$;

-- Governance and Compliance can set the risk level after review.
create or replace function public.pm_risk_set(p_project uuid, p_level text, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); x pm.projects;
begin
  perform app.need_mfa();
  if not (app.pm_reviews_for('gov_comp') or app.pm_role() = 'admin') then raise exception 'Only Governance and Compliance can change the risk level.' using errcode = '42501'; end if;
  if p_level not in ('low', 'medium', 'high') then raise exception 'Choose low, medium or high.'; end if;
  update pm.projects set risk_level = p_level where id = p_project returning * into x;
  if x.id is null then raise exception 'Project not found.'; end if;
  if nullif(trim(p_note), '') is not null then
    insert into pm.comments (request_id, dept_key, body, created_by)
    select r.id, 'gov_comp', 'Risk level set to ' || p_level || ': ' || trim(p_note), me from pm.requests r where r.project_id = p_project order by r.submitted_at desc limit 1;
  end if;
  return to_jsonb(x);
end $$;

create or replace function app.pm_next_doc() returns text
language plpgsql security definer set search_path = '' as $$
declare dday date := (now() at time zone 'Asia/Bangkok')::date; n int;
begin
  insert into pm.doc_days (day, n) values (dday, 1) on conflict (day) do update set n = pm.doc_days.n + 1 returning pm.doc_days.n into n;
  return to_char(dday, 'YYYYMMDD') || '-' || lpad(n::text, 3, '0');
end $$;

-- Submit a request: open new, change details, cancel or reinstate. Every active department gets a review row with its checklist.
create or replace function public.pm_request_submit(p_project uuid, p_kind text, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pm(); x pm.projects; r pm.requests; missing text;
begin
  select * into x from pm.projects where id = p_project for update;
  if x.id is null then raise exception 'Project not found.'; end if;
  if exists (select 1 from pm.requests y where y.project_id = x.id and y.status = 'in_review') then raise exception 'A request for this project is already being reviewed.'; end if;
  if p_kind = 'open' and x.status not in ('draft') then raise exception 'This project was already opened. Send a change request instead.'; end if;
  if p_kind = 'change' and x.status not in ('approved', 'commenced') then raise exception 'Only an approved or running project can be changed.'; end if;
  if p_kind = 'cancel' and x.status not in ('approved', 'commenced') then raise exception 'Only an approved or running project can be cancelled.'; end if;
  if p_kind = 'reinstate' and x.status <> 'cancelled' then raise exception 'Only a cancelled project can be reinstated.'; end if;
  if p_kind not in ('open', 'change', 'cancel', 'reinstate') then raise exception 'Unknown request type.'; end if;
  if p_kind in ('change', 'cancel', 'reinstate') and nullif(trim(p_note), '') is null then raise exception 'Say what is changing and why.'; end if;
  if p_kind in ('open', 'change', 'reinstate') then
    select string_agg(q.q, '; ') into missing from pm.questions q where q.active and q.kind = 'yesno' and coalesce(x.security -> q.key ->> 'a', '') not in ('yes', 'no');
    if missing is not null then raise exception 'Answer every security question first.'; end if;
  end if;
  if not exists (select 1 from pm.departments d where d.active) then raise exception 'Set up the reviewing departments in Settings first.'; end if;
  if exists (select 1 from pm.departments d where d.active and d.reviewer_id is null and d.backup_id is null) then raise exception 'Every department needs a reviewer or backup in Settings first.'; end if;
  insert into pm.requests (doc_no, project_id, kind, note, snapshot, stage, submitted_by)
  values (app.pm_next_doc(), x.id, p_kind, nullif(trim(p_note), ''), to_jsonb(x) - 'created_at' - 'updated_at', (select min(stage) from pm.departments where active), me)
  returning * into r;
  insert into pm.reviews (request_id, dept_key, stage, sort, checklist)
  select r.id, d.key, d.stage, d.sort, d.checklist from pm.departments d where d.active;
  if x.status = 'draft' then update pm.projects set status = 'in_review' where id = x.id; end if;
  return to_jsonb(r);
end $$;

-- After a send-back, sales admin fixes the profile and sends the same request again; every review starts over.
create or replace function public.pm_request_resubmit(p_request uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pm(); r pm.requests; x pm.projects;
begin
  select * into r from pm.requests where id = p_request for update;
  if r.id is null or r.status <> 'sent_back' then raise exception 'Only a request that was sent back can be sent again.'; end if;
  select * into x from pm.projects where id = r.project_id;
  update pm.reviews set status = 'pending', answers = '{}', decided_by = null, decided_at = null where request_id = r.id;
  update pm.requests set status = 'in_review', stage = (select min(stage) from pm.reviews where request_id = r.id), snapshot = to_jsonb(x) - 'created_at' - 'updated_at',
    note = coalesce(nullif(trim(p_note), ''), note), submitted_at = now() where id = r.id returning * into r;
  insert into pm.comments (request_id, body, created_by) values (r.id, 'Sent again for review' || coalesce(': ' || nullif(trim(p_note), ''), ''), me);
  return to_jsonb(r);
end $$;

create or replace function public.pm_request_withdraw(p_request uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pm(); r pm.requests;
begin
  update pm.requests set status = 'withdrawn', decided_at = now() where id = p_request and status in ('in_review', 'sent_back') returning * into r;
  if r.id is null then raise exception 'Only a request that is waiting can be withdrawn.'; end if;
  insert into pm.comments (request_id, body, created_by) values (r.id, 'Withdrawn' || coalesce(': ' || nullif(trim(p_note), ''), ''), me);
  update pm.projects set status = 'draft' where id = r.project_id and status = 'in_review';
  return to_jsonb(r);
end $$;

-- Any reviewer (or backup) of any department, and the team, can comment at any time.
create or replace function public.pm_comment(p_request uuid, p_dept text, p_body text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); c pm.comments;
begin
  if me is null or not app.pm_sees() then raise exception 'You cannot comment on this project.' using errcode = '42501'; end if;
  if nullif(p_dept, '') is not null and not (app.pm_reviews_for(p_dept) or app.pm_role() = 'admin') then raise exception 'You do not review for this department.' using errcode = '42501'; end if;
  insert into pm.comments (request_id, dept_key, body, created_by) values (p_request, nullif(p_dept, ''), trim(p_body), me) returning * into c;
  return to_jsonb(c);
end $$;

-- A department's reviewer or backup approves (with every checklist item ticked) or sends it back with a reason.
create or replace function public.pm_review_decide(p_request uuid, p_dept text, p_decision text, p_answers jsonb, p_details text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r pm.requests; v pm.reviews; x pm.projects; nxt int; unticked int;
begin
  perform app.need_mfa();
  if not app.pm_reviews_for(p_dept) then raise exception 'You do not review for this department.' using errcode = '42501'; end if;
  select * into r from pm.requests where id = p_request for update;
  if r.id is null or r.status <> 'in_review' then raise exception 'This request is not waiting for review.'; end if;
  select * into v from pm.reviews where request_id = r.id and dept_key = p_dept for update;
  if v.id is null then raise exception 'This department is not part of this request.'; end if;
  if v.stage <> r.stage then raise exception 'It is not this department''s turn yet.'; end if;
  if v.status <> 'pending' then raise exception 'This department has already decided.'; end if;
  if r.submitted_by = me then raise exception 'Someone other than the person who sent the request must review it.'; end if;
  if p_decision = 'approve' then
    select count(*) into unticked from jsonb_array_elements(v.checklist) i where coalesce((p_answers ->> (i ->> 'key'))::boolean, false) is not true;
    if unticked > 0 then raise exception 'Tick every item on your checklist before approving, or send it back.'; end if;
    update pm.reviews set status = 'approved', answers = coalesce(p_answers, '{}'), details = nullif(trim(p_details), ''), decided_by = me, decided_at = now() where id = v.id;
    if not exists (select 1 from pm.reviews where request_id = r.id and stage = r.stage and status <> 'approved') then
      select min(stage) into nxt from pm.reviews where request_id = r.id and stage > r.stage;
      if nxt is not null then
        update pm.requests set stage = nxt where id = r.id;
      else
        update pm.requests set status = 'approved', decided_at = now() where id = r.id returning * into r;
        select * into x from pm.projects where id = r.project_id for update;
        update pm.projects set status = case r.kind when 'cancel' then 'cancelled' when 'open' then 'approved' when 'reinstate' then 'approved'
          else case when x.status = 'commenced' then 'commenced' else 'approved' end end where id = x.id;
      end if;
    end if;
  elsif p_decision = 'send_back' then
    if nullif(trim(p_details), '') is null then raise exception 'Say what needs to change.'; end if;
    update pm.reviews set status = 'sent_back', answers = coalesce(p_answers, '{}'), details = trim(p_details), decided_by = me, decided_at = now() where id = v.id;
    update pm.requests set status = 'sent_back' where id = r.id;
    insert into pm.comments (request_id, dept_key, body, created_by) values (r.id, p_dept, 'Sent back: ' || trim(p_details), me);
  else
    raise exception 'Choose approve or send back.';
  end if;
  select * into r from pm.requests where id = r.id;
  return to_jsonb(r);
end $$;

-- Implementation confirms the project has started. The contract in Business Development is marked accepted,
-- and eGRC gets the project with its security answers and risk level.
create or replace function public.pm_commence(p_project uuid, p_on date, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); x pm.projects; doc text;
begin
  perform app.need_mfa();
  if not (app.pm_role() in ('admin', 'salesadmin') or coalesce(app.bd_role() in ('implementation', 'head'), false)) then
    raise exception 'Only Implementation or sales admin can confirm the start.' using errcode = '42501'; end if;
  select * into x from pm.projects where id = p_project for update;
  if x.id is null then raise exception 'Project not found.'; end if;
  if x.status <> 'approved' then raise exception 'The project needs every approval before it can start.'; end if;
  if p_on is null or p_on > (now() at time zone 'Asia/Bangkok')::date + 1 then raise exception 'Give the date the project actually started.'; end if;
  update pm.projects set status = 'commenced', commenced_on = p_on, commenced_by = me, commenced_at = now() where id = x.id returning * into x;
  select r.doc_no into doc from pm.requests r where r.project_id = x.id and r.status = 'approved' order by r.decided_at desc limit 1;
  if x.contract_id is not null then
    update bd.contracts set accepted_at = coalesce(accepted_at, now()),
      accepted_note = coalesce(accepted_note, 'Project ' || x.code || ' started on ' || to_char(p_on, 'YYYY-MM-DD') || ' (document ' || coalesce(doc, '-') || ')')
     where id = x.contract_id;
  end if;
  insert into outbox.events (type, source, subject, data) values ('projects.project.commenced', 'projects',
    jsonb_build_object('project_id', x.id, 'code', x.code),
    jsonb_build_object('code', x.code, 'name', x.name, 'customer', x.customer_name, 'doc_no', doc, 'commenced_on', p_on,
      'contract_start', x.contract_start, 'contract_end', x.contract_end, 'headcount', x.headcount, 'employment_type', x.employment_type,
      'risk_level', x.risk_level,
      'security', (select coalesce(jsonb_agg(jsonb_build_object('q', q.q, 'a', coalesce(x.security -> q.key ->> 'a', ''), 'note', x.security -> q.key ->> 'note',
          'checked_by', d.name) order by q.sort), '[]') from pm.questions q left join pm.departments d on d.key = q.dept_key where q.active),
      'confirmed_by', app.person_name(me), 'note', nullif(trim(p_note), '')));
  return to_jsonb(x);
end $$;

-- Settings: departments (reviewer, backup, checklist) and security questions.
create or replace function public.pm_department_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pm(array['admin']); d pm.departments; k text := lower(trim(p->>'key'));
begin
  if k !~ '^[a-z_]{2,30}$' then raise exception 'The department key uses letters and _ only.'; end if;
  if coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the department a name.'; end if;
  if nullif(p->>'reviewer_id', '') is not null and nullif(p->>'reviewer_id', '') = nullif(p->>'backup_id', '') then raise exception 'The backup must be someone other than the reviewer.'; end if;
  if jsonb_typeof(coalesce(p->'checklist', '[]')) <> 'array' or exists (select 1 from jsonb_array_elements(coalesce(p->'checklist', '[]')) i where coalesce(trim(i->>'q'), '') = '' or coalesce(i->>'key', '') = '') then
    raise exception 'Each checklist item needs a question.'; end if;
  insert into pm.departments (key, name, name_th, stage, sort, reviewer_id, backup_id, checklist, active)
  values (k, trim(p->>'name'), nullif(trim(p->>'name_th'), ''), coalesce(nullif(p->>'stage', '')::int, 1), coalesce(nullif(p->>'sort', '')::int, 0),
    nullif(p->>'reviewer_id', '')::uuid, nullif(p->>'backup_id', '')::uuid, coalesce(p->'checklist', '[]'), coalesce((p->>'active')::boolean, true))
  on conflict (key) do update set name = excluded.name, name_th = excluded.name_th, stage = excluded.stage, sort = excluded.sort,
    reviewer_id = excluded.reviewer_id, backup_id = excluded.backup_id, checklist = excluded.checklist, active = excluded.active
  returning * into d;
  return to_jsonb(d);
end $$;

create or replace function public.pm_question_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_pm(array['admin']); q pm.questions; qid uuid := nullif(p->>'id', '')::uuid;
begin
  if coalesce(trim(p->>'q'), '') = '' then raise exception 'Type the question.'; end if;
  insert into pm.questions (id, key, q, q_th, help, kind, risk_if_yes, risk_if_no, dept_key, sort, active)
  values (coalesce(qid, gen_random_uuid()), coalesce(nullif(lower(trim(p->>'key')), ''), 'q' || substr(md5(random()::text), 1, 8)), trim(p->>'q'), nullif(trim(p->>'q_th'), ''),
    nullif(trim(p->>'help'), ''), coalesce(nullif(p->>'kind', ''), 'yesno'), nullif(p->>'risk_if_yes', ''), nullif(p->>'risk_if_no', ''), nullif(p->>'dept_key', ''),
    coalesce(nullif(p->>'sort', '')::int, 0), coalesce((p->>'active')::boolean, true))
  on conflict (id) do update set q = excluded.q, q_th = excluded.q_th, help = excluded.help, kind = excluded.kind, risk_if_yes = excluded.risk_if_yes,
    risk_if_no = excluded.risk_if_no, dept_key = excluded.dept_key, sort = excluded.sort, active = excluded.active
  returning * into q;
  return to_jsonb(q);
end $$;

revoke all on function app.pm_role(), app.need_pm(text[]), app.pm_sees(), app.pm_reviews_for(text), app.pm_risk(jsonb), app.pm_next_doc() from public, anon;
grant execute on function app.pm_role(), app.pm_sees(), app.pm_reviews_for(text) to authenticated;
revoke all on function public.pm_people(), public.pm_project_save(jsonb), public.pm_security_save(uuid, jsonb), public.pm_risk_set(uuid, text, text),
  public.pm_request_submit(uuid, text, text), public.pm_request_resubmit(uuid, text), public.pm_request_withdraw(uuid, text), public.pm_comment(uuid, text, text),
  public.pm_review_decide(uuid, text, text, jsonb, text), public.pm_commence(uuid, date, text), public.pm_department_save(jsonb), public.pm_question_save(jsonb) from public, anon;
grant execute on function public.pm_people(), public.pm_project_save(jsonb), public.pm_security_save(uuid, jsonb), public.pm_risk_set(uuid, text, text),
  public.pm_request_submit(uuid, text, text), public.pm_request_resubmit(uuid, text), public.pm_request_withdraw(uuid, text), public.pm_comment(uuid, text, text),
  public.pm_review_decide(uuid, text, text, jsonb, text), public.pm_commence(uuid, date, text), public.pm_department_save(jsonb), public.pm_question_save(jsonb) to authenticated;

-- Clear data: projects and their requests go together; departments and questions are settings and stay.
do $p$
declare g text := pg_get_functiondef('app.clear_groups()'::regprocedure); o text := pg_get_functiondef('app.clear_order()'::regprocedure);
begin
  if position('pm.projects' in g) = 0 then
    if position(E'  (''licences'', ' in g) = 0 then raise exception 'clear_groups changed'; end if;
    execute replace(g, E'  (''licences'', ', E'  (''projects'', ''Projects'', ''Project profiles, open and change requests, department reviews and comments'', ''ข้อมูลโครงการ คำขอเปิดและเปลี่ยนแปลง การพิจารณาของแต่ละฝ่าย และความคิดเห็น'', array[''pm.comments'', ''pm.reviews'', ''pm.requests'', ''pm.projects'', ''pm.doc_days''], ''{}'', false, 25),\n  (''licences'', ');
  end if;
  if position('pm.projects' in o) = 0 then
    if position('select array[''ops.punches''' in o) = 0 then raise exception 'clear_order changed'; end if;
    execute replace(o, 'select array[''ops.punches''', 'select array[''pm.comments'', ''pm.reviews'', ''pm.requests'', ''pm.projects'', ''pm.doc_days'', ''ops.punches''');
  end if;
end $p$;
