-- Document Center (phase 1), chosen by the user on 26 Dec 2026 ("All as suggested", then "Go"):
-- * Document Center holds the register of controlled documents; eGRC gets the list read only (with review status) and
--   its one existing document is copied in here once.
-- * Files live in the app: an editable source file and a PDF for reading, each version kept.
-- * Each unit has named document controllers; the unit head (approver, with a delegate) approves. Changes go
--   author -> checker -> approver, approving needs two-step sign-in, nobody approves their own request.
-- * Documents are shared with everyone or with chosen units (a chosen unit includes its sub-units).

create schema if not exists dc;
grant usage on schema dc to authenticated;

alter table people.access drop constraint access_platform_check;
alter table people.access add constraint access_platform_check check (platform = any (array['portal', 'field', 'assets', 'it', 'procurement', 'suppliers', 'bizdev',
  'admin', 'hr', 'employee', 'facility', 'training', 'projects', 'documents']));

-- settings: document types, numbering, first version, classification levels (copied from eGRC's Document control settings)
create table dc.settings (
  id         boolean primary key default true check (id),
  data       jsonb not null,
  updated_by uuid references people.employees(id) on delete set null,
  updated_at timestamptz not null default now()
);
create trigger touch before update on dc.settings for each row execute function app.touch();
alter table dc.settings enable row level security;
insert into dc.settings (data) values (jsonb_build_object(
  'types', jsonb_build_array(
    jsonb_build_object('code', 'CP', 'name', 'Company Policy', 'name_th', 'นโยบายบริษัท', 'cycle', 12, 'cls', 'Internal', 'ack', true, 'active', true),
    jsonb_build_object('code', 'SP', 'name', 'Standard & Procedure', 'name_th', 'มาตรฐานและขั้นตอนปฏิบัติ', 'cycle', 12, 'cls', 'Internal', 'ack', false, 'active', true),
    jsonb_build_object('code', 'SD', 'name', 'Supporting Document', 'name_th', 'เอกสารสนับสนุน', 'cycle', 24, 'cls', 'Internal', 'ack', false, 'active', true),
    jsonb_build_object('code', 'STD', 'name', 'External Document', 'name_th', 'เอกสารภายนอก', 'cycle', 24, 'cls', 'Internal', 'ack', false, 'active', true),
    jsonb_build_object('code', 'WI', 'name', 'Work Instruction', 'name_th', 'วิธีปฏิบัติงาน', 'cycle', 12, 'cls', 'Internal', 'ack', false, 'active', true),
    jsonb_build_object('code', 'FM', 'name', 'Form', 'name_th', 'แบบฟอร์ม', 'cycle', 36, 'cls', 'Internal', 'ack', false, 'active', true),
    jsonb_build_object('code', 'RP', 'name', 'Report', 'name_th', 'รายงาน', 'cycle', 12, 'cls', 'Confidential', 'ack', false, 'active', true)),
  'format', '{CODE}-{DEPT}-{SEQ:2}', 'first_ver', '1.0', 'remind_days', 60,
  'class_levels', jsonb_build_array('Public', 'Internal', 'Confidential', 'Restricted')));

create table dc.unit_roles (
  unit_id     uuid not null references people.units(id) on delete cascade,
  employee_id uuid not null references people.employees(id) on delete cascade,
  role        text not null check (role in ('controller', 'approver', 'delegate')),
  primary key (unit_id, employee_id, role)
);
alter table dc.unit_roles enable row level security;

create table dc.documents (
  id             uuid primary key default gen_random_uuid(),
  no             text not null unique,
  title          text not null,
  title_th       text,
  type_code      text not null,
  unit_id        uuid not null references people.units(id),
  classification text not null default 'Internal',
  owner_id       uuid references people.employees(id) on delete set null,
  checker_id     uuid references people.employees(id) on delete set null,
  approver_id    uuid references people.employees(id) on delete set null,
  review_cycle   int not null default 12 check (review_cycle between 1 and 120),
  read_ack       boolean not null default false,
  scope          text not null default 'all' check (scope in ('all', 'units')),
  description    text,
  status         text not null default 'Draft' check (status in ('Draft', 'In review', 'Effective', 'Under revision', 'Obsolete')),
  version        text,
  effective_on   date,
  next_review    date,
  pdf_path       text,
  source_path    text,
  source_name    text,
  egrc_id        text unique,
  created_by     uuid references people.employees(id) on delete set null,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create trigger touch before update on dc.documents for each row execute function app.touch();
create trigger track after insert or update or delete on dc.documents for each row execute function audit.track();
alter table dc.documents enable row level security;
create index on dc.documents (unit_id);

create table dc.doc_units (
  doc_id  uuid not null references dc.documents(id) on delete cascade,
  unit_id uuid not null references people.units(id) on delete cascade,
  primary key (doc_id, unit_id)
);
alter table dc.doc_units enable row level security;

-- A request on a document: issue it (new), change it (new version), confirm a review with no change, or retire it.
create table dc.changes (
  id            uuid primary key default gen_random_uuid(),
  doc_id        uuid not null references dc.documents(id) on delete cascade,
  kind          text not null check (kind in ('new', 'change', 'review', 'retire')),
  version       text,
  note          text,
  pdf_path      text,
  source_path   text,
  source_name   text,
  status        text not null default 'checking' check (status in ('checking', 'approving', 'done', 'rejected', 'cancelled')),
  requested_by  uuid references people.employees(id) on delete set null,
  requested_at  timestamptz not null default now(),
  checked_by    uuid references people.employees(id) on delete set null,
  checked_at    timestamptz,
  check_note    text,
  decided_by    uuid references people.employees(id) on delete set null,
  decided_at    timestamptz,
  decision_note text
);
create trigger track after insert or update or delete on dc.changes for each row execute function audit.track();
alter table dc.changes enable row level security;
create unique index changes_one_open on dc.changes (doc_id) where status in ('checking', 'approving');

create table dc.acks (
  doc_id      uuid not null references dc.documents(id) on delete cascade,
  version     text not null,
  employee_id uuid not null references people.employees(id) on delete cascade,
  at          timestamptz not null default now(),
  primary key (doc_id, version, employee_id)
);
alter table dc.acks enable row level security;

-- ---------- who may do what ----------
create or replace function app.dc_admin() returns boolean language sql stable security definer set search_path = '' as $$
  select app.is_admin() or exists (select 1 from people.access a where a.employee_id = app.me() and a.platform = 'documents' and a.role = 'admin');
$$;
create or replace function app.dc_has_role(p_unit uuid, p_roles text[]) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from dc.unit_roles r where r.unit_id = p_unit and r.employee_id = app.me() and r.role = any(p_roles));
$$;
create or replace function app.dc_manages(p_doc uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select app.dc_admin() or exists (select 1 from dc.documents d where d.id = p_doc and (d.owner_id = app.me() or app.dc_has_role(d.unit_id, array['controller'])));
$$;
create or replace function app.dc_can_approve(p_doc uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from dc.documents d where d.id = p_doc and (d.approver_id = app.me() or app.dc_has_role(d.unit_id, array['approver', 'delegate'])));
$$;
create or replace function app.dc_involved(p_doc uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select app.dc_manages(p_doc) or app.dc_can_approve(p_doc) or exists (select 1 from dc.documents d where d.id = p_doc and d.checker_id = app.me());
$$;
-- my unit and the units above it: sharing a document with a unit includes its sub-units
create or replace function app.dc_my_units() returns uuid[] language sql stable security definer set search_path = '' as $$
  with recursive up as (
    select u.id, u.parent_id, 0 n from people.units u join people.employees e on e.unit_id = u.id where e.id = app.me()
    union all select u.id, u.parent_id, up.n + 1 from people.units u join up on u.id = up.parent_id where up.n < 20)
  select coalesce(array_agg(id), '{}') from up;
$$;
create or replace function app.dc_sees(p_doc uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select app.dc_involved(p_doc) or exists (select 1 from dc.documents d where d.id = p_doc and d.status in ('Effective', 'Under revision') and d.version is not null
    and (d.scope = 'all' or exists (select 1 from dc.doc_units du where du.doc_id = d.id and du.unit_id = any(app.dc_my_units()))));
$$;
-- files: doc/<doc id>/<change id>/<name>. People who manage, check or approve the document read every file;
-- everyone else who can see it reads only the current PDF.
create or replace function app.dc_file_read_ok(p_name text) returns boolean language plpgsql stable security definer set search_path = '' as $$
declare parts text[] := string_to_array(p_name, '/'); did uuid;
begin
  if coalesce(parts[1], '') <> 'doc' or coalesce(parts[2], '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  did := parts[2]::uuid;
  if app.dc_involved(did) then return true; end if;
  return app.dc_sees(did) and exists (select 1 from dc.documents d where d.id = did and d.pdf_path = p_name);
end $$;
create or replace function app.dc_file_write_ok(p_name text) returns boolean language plpgsql stable security definer set search_path = '' as $$
declare parts text[] := string_to_array(p_name, '/');
begin
  if coalesce(parts[1], '') <> 'doc' or coalesce(parts[2], '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  return app.dc_manages(parts[2]::uuid);
end $$;

insert into storage.buckets (id, name, public, file_size_limit) values ('dc-files', 'dc-files', false, 26214400) on conflict (id) do nothing;
create policy dc_files_read on storage.objects for select to authenticated using (bucket_id = 'dc-files' and app.dc_file_read_ok(name));
create policy dc_files_write on storage.objects for insert to authenticated with check (bucket_id = 'dc-files' and app.dc_file_write_ok(name));

-- ---------- helpers ----------
create or replace function app.dc_type(p_code text) returns jsonb language sql stable security definer set search_path = '' as $$
  select t from dc.settings s, jsonb_array_elements(s.data -> 'types') t where t ->> 'code' = p_code limit 1;
$$;
create or replace function app.dc_type_name(p_code text) returns text language sql stable security definer set search_path = '' as $$
  select coalesce(app.dc_type(p_code) ->> 'name', p_code);
$$;
-- next number from the format, e.g. {CODE}-{DEPT}-{SEQ:2} -> CP-MAD-02
create or replace function app.dc_next_no(p_type text, p_unit uuid) returns text language plpgsql volatile security definer set search_path = '' as $$
declare fmt text; dept text; base text; m text[]; w int; pre text; post text; n int;
begin
  select coalesce(data ->> 'format', '{CODE}-{DEPT}-{SEQ:2}') into fmt from dc.settings;
  select coalesce(nullif(u.doc_code, ''), u.code) into dept from people.units u where u.id = p_unit;
  base := replace(replace(fmt, '{CODE}', p_type), '{DEPT}', coalesce(dept, 'GEN'));
  m := regexp_match(base, '\{SEQ(?::(\d+))?\}');
  if m is null then base := base || '-{SEQ:2}'; m := regexp_match(base, '\{SEQ(?::(\d+))?\}'); end if;
  w := coalesce(m[1]::int, 2);
  pre := split_part(regexp_replace(base, '\{SEQ(?::\d+)?\}', E'\x01'), E'\x01', 1);
  post := split_part(regexp_replace(base, '\{SEQ(?::\d+)?\}', E'\x01'), E'\x01', 2);
  perform pg_advisory_xact_lock(hashtext('dc_no:' || pre));
  select coalesce(max(substring(d.no from length(pre) + 1 for length(d.no) - length(pre) - length(post))::int), 0) into n
    from dc.documents d where left(d.no, length(pre)) = pre and right(d.no, length(post)) = post
      and substring(d.no from length(pre) + 1 for length(d.no) - length(pre) - length(post)) ~ '^\d+$';
  return pre || lpad((n + 1)::text, w, '0') || post;
end $$;

-- eGRC gets each document once it has been issued (Document control register, read only there).
create or replace function app.dc_emit(p_doc uuid) returns void language sql security definer set search_path = '' as $$
  insert into outbox.events (type, source, subject, data)
  select 'documents.document.saved', 'documents', jsonb_build_object('document_id', d.id, 'no', d.no),
    jsonb_build_object('no', d.no, 'title', d.title, 'title_th', d.title_th, 'type', app.dc_type_name(d.type_code), 'type_code', d.type_code,
      'classification', d.classification, 'unit', u.name, 'unit_egrc_id', u.egrc_id,
      'owner_email', o.email, 'owner_name', o.full_name, 'checker_email', c.email, 'checker_name', c.full_name, 'approver_email', a.email, 'approver_name', a.full_name,
      'review_cycle', d.review_cycle, 'read_ack', d.read_ack, 'status', d.status, 'version', d.version, 'effective_on', d.effective_on, 'next_review', d.next_review,
      'scope', case when d.scope = 'all' then 'All staff' else (select string_agg(x.name, ', ' order by x.name) from dc.doc_units du join people.units x on x.id = du.unit_id where du.doc_id = d.id) end,
      'egrc_id', d.egrc_id)
  from dc.documents d join people.units u on u.id = d.unit_id
  left join people.employees o on o.id = d.owner_id left join people.employees c on c.id = d.checker_id left join people.employees a on a.id = d.approver_id
  where d.id = p_doc and d.version is not null;
$$;

-- ---------- reads ----------
create or replace function public.dc_settings() returns jsonb language sql stable security definer set search_path = '' as $$
  select s.data from dc.settings s where auth.uid() is not null;
$$;

create or replace function public.dc_me() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('admin', app.dc_admin(),
    'controls', (select coalesce(jsonb_agg(distinct r.unit_id), '[]') from dc.unit_roles r where r.employee_id = app.me() and r.role = 'controller'),
    'approves', (select coalesce(jsonb_agg(distinct r.unit_id), '[]') from dc.unit_roles r where r.employee_id = app.me() and r.role in ('approver', 'delegate')),
    'to_check', (select count(*) from dc.changes c join dc.documents d on d.id = c.doc_id where c.status = 'checking' and d.checker_id = app.me()),
    'to_approve', (select count(*) from dc.changes c where c.status = 'approving' and app.dc_can_approve(c.doc_id) and c.requested_by is distinct from app.me()),
    'reviews_due', (select count(*) from dc.documents d where d.status = 'Effective' and d.next_review <= (now() at time zone 'Asia/Bangkok')::date + coalesce((select (s.data ->> 'remind_days')::int from dc.settings s), 60)
       and app.dc_manages(d.id) and not exists (select 1 from dc.changes c where c.doc_id = d.id and c.status in ('checking', 'approving'))),
    'to_ack', (select count(*) from dc.documents d where d.read_ack and d.status in ('Effective', 'Under revision') and d.version is not null and app.dc_sees(d.id)
       and not exists (select 1 from dc.acks k where k.doc_id = d.id and k.version = d.version and k.employee_id = app.me())))
  where app.me() is not null;
$$;

-- What a member of staff reads: issued documents shared with them.
create or replace function public.dc_library() returns table (id uuid, no text, title text, title_th text, type_code text, type_name text, unit_name text,
  classification text, version text, effective_on date, next_review date, status text, read_ack boolean, acked boolean, pdf_path text)
language sql stable security definer set search_path = '' as $$
  select d.id, d.no, d.title, d.title_th, d.type_code, app.dc_type_name(d.type_code), u.name, d.classification, d.version, d.effective_on, d.next_review, d.status, d.read_ack,
    exists (select 1 from dc.acks k where k.doc_id = d.id and k.version = d.version and k.employee_id = app.me()), d.pdf_path
  from dc.documents d join people.units u on u.id = d.unit_id
  where d.status in ('Effective', 'Under revision') and d.version is not null and app.dc_sees(d.id)
  order by d.no;
$$;

-- The register: every document the person manages, checks or approves (all of them for a Document Center admin).
create or replace function public.dc_register() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'no', d.no, 'title', d.title, 'title_th', d.title_th, 'type_code', d.type_code, 'type_name', app.dc_type_name(d.type_code),
      'unit_id', d.unit_id, 'unit_name', u.name, 'classification', d.classification, 'owner_id', d.owner_id, 'owner_name', app.person_name(d.owner_id),
      'checker_id', d.checker_id, 'checker_name', app.person_name(d.checker_id), 'approver_id', d.approver_id, 'approver_name', app.person_name(d.approver_id),
      'review_cycle', d.review_cycle, 'read_ack', d.read_ack, 'scope', d.scope, 'units', (select coalesce(jsonb_agg(du.unit_id), '[]') from dc.doc_units du where du.doc_id = d.id),
      'description', d.description, 'status', d.status, 'version', d.version, 'effective_on', d.effective_on, 'next_review', d.next_review,
      'pdf_path', d.pdf_path, 'source_path', d.source_path, 'source_name', d.source_name, 'manages', app.dc_manages(d.id),
      'open_change', (select jsonb_build_object('id', c.id, 'kind', c.kind, 'status', c.status) from dc.changes c where c.doc_id = d.id and c.status in ('checking', 'approving')))
    order by d.no), '[]')
  from dc.documents d join people.units u on u.id = d.unit_id
  where app.dc_involved(d.id);
$$;

create or replace function public.dc_doc(p_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'changes', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'kind', c.kind, 'version', c.version, 'note', c.note, 'status', c.status,
        'pdf_path', c.pdf_path, 'source_path', c.source_path, 'source_name', c.source_name,
        'requested_by', app.person_name(c.requested_by), 'requested_at', c.requested_at, 'checked_by', app.person_name(c.checked_by), 'checked_at', c.checked_at, 'check_note', c.check_note,
        'decided_by', app.person_name(c.decided_by), 'decided_at', c.decided_at, 'decision_note', c.decision_note) order by c.requested_at desc), '[]')
      from dc.changes c where c.doc_id = p_id),
    'acks', (select count(*) from dc.acks k join dc.documents d on d.id = k.doc_id and k.version = d.version where k.doc_id = p_id))
  where app.dc_involved(p_id);
$$;

-- Requests waiting on me to check or approve.
create or replace function public.dc_queue() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'doc_id', d.id, 'no', d.no, 'title', d.title, 'unit_name', u.name, 'kind', c.kind, 'version', c.version, 'note', c.note,
      'status', c.status, 'step', case when c.status = 'checking' then 'check' else 'approve' end, 'pdf_path', c.pdf_path, 'source_path', c.source_path, 'source_name', c.source_name,
      'requested_by', app.person_name(c.requested_by), 'requested_at', c.requested_at, 'check_note', c.check_note, 'checked_by', app.person_name(c.checked_by),
      'current_version', d.version) order by c.requested_at), '[]')
  from dc.changes c join dc.documents d on d.id = c.doc_id join people.units u on u.id = d.unit_id
  where (c.status = 'checking' and d.checker_id = app.me())
     or (c.status = 'approving' and app.dc_can_approve(d.id) and c.requested_by is distinct from app.me());
$$;

create or replace function public.dc_roles() returns table (unit_id uuid, employee_id uuid, role text, name text)
language sql stable security definer set search_path = '' as $$
  select r.unit_id, r.employee_id, r.role, app.person_name(r.employee_id) from dc.unit_roles r where app.me() is not null;
$$;

create or replace function public.dc_people() returns table (id uuid, full_name text, unit_id uuid, email text)
language sql stable security definer set search_path = '' as $$
  select e.id, e.full_name, e.unit_id, e.email from people.employees e where e.status = 'active' and app.me() is not null order by e.full_name;
$$;

-- ---------- writes ----------
create or replace function public.dc_settings_save(p jsonb) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); t jsonb;
begin
  if not app.dc_admin() then raise exception 'Only a Document Center admin can change settings.' using errcode = '42501'; end if;
  perform app.need_mfa();
  if jsonb_typeof(p -> 'types') <> 'array' or jsonb_array_length(p -> 'types') = 0 then raise exception 'Keep at least one document type.'; end if;
  for t in select * from jsonb_array_elements(p -> 'types') loop
    if coalesce(trim(t ->> 'code'), '') !~ '^[A-Z0-9]{1,6}$' then raise exception 'Each type needs a short code in capital letters or numbers.'; end if;
    if coalesce(trim(t ->> 'name'), '') = '' then raise exception 'Each type needs a name.'; end if;
  end loop;
  if coalesce(p ->> 'format', '') !~ '\{CODE\}' then raise exception 'The number format needs {CODE}.'; end if;
  update dc.settings set data = jsonb_build_object('types', p -> 'types', 'format', p ->> 'format', 'first_ver', coalesce(nullif(p ->> 'first_ver', ''), '1.0'),
    'remind_days', coalesce(nullif(p ->> 'remind_days', '')::int, 60), 'class_levels', coalesce(p -> 'class_levels', data -> 'class_levels')), updated_by = me;
end $$;

create or replace function public.dc_role_set(p_unit uuid, p_employee uuid, p_role text, p_on boolean) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not app.dc_admin() then raise exception 'Only a Document Center admin can name controllers and approvers.' using errcode = '42501'; end if;
  perform app.need_mfa();
  if p_role not in ('controller', 'approver', 'delegate') then raise exception 'Unknown role.'; end if;
  if p_on then
    insert into dc.unit_roles (unit_id, employee_id, role) values (p_unit, p_employee, p_role) on conflict do nothing;
    insert into people.access (employee_id, platform, role) select p_employee, 'documents', 'member'
      where not exists (select 1 from people.access a where a.employee_id = p_employee and a.platform = 'documents');
  else
    delete from dc.unit_roles where unit_id = p_unit and employee_id = p_employee and role = p_role;
  end if;
  perform audit.write('dc.unit_roles', p_unit::text, case when p_on then 'role given' else 'role removed' end, null,
    jsonb_build_object('employee_id', p_employee, 'role', p_role));
end $$;

-- Create a document (a controller of its unit) or change its details (whoever manages it).
create or replace function public.dc_doc_save(p jsonb) returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); did uuid := nullif(p ->> 'id', '')::uuid; d dc.documents; old dc.documents; t jsonb; u uuid := nullif(p ->> 'unit_id', '')::uuid; x text;
begin
  if me is null then raise exception 'Sign in first.' using errcode = '42501'; end if;
  if coalesce(trim(p ->> 'title'), '') = '' then raise exception 'Give the document a title.'; end if;
  if u is null then raise exception 'Choose the unit that owns the document.'; end if;
  t := app.dc_type(p ->> 'type_code');
  if t is null then raise exception 'Choose a document type.'; end if;
  if coalesce(p ->> 'scope', 'all') = 'units' and jsonb_array_length(coalesce(p -> 'units', '[]')) = 0 then raise exception 'Choose the units it is shared with.'; end if;
  if did is null then
    if not (app.dc_admin() or app.dc_has_role(u, array['controller'])) then raise exception 'Only a document controller of this unit can add its documents.' using errcode = '42501'; end if;
    insert into dc.documents (no, title, title_th, type_code, unit_id, classification, owner_id, checker_id, approver_id, review_cycle, read_ack, scope, description, created_by)
    values (app.dc_next_no(p ->> 'type_code', u), trim(p ->> 'title'), nullif(trim(p ->> 'title_th'), ''), p ->> 'type_code', u,
      coalesce(nullif(p ->> 'classification', ''), t ->> 'cls', 'Internal'), coalesce(nullif(p ->> 'owner_id', '')::uuid, me), nullif(p ->> 'checker_id', '')::uuid,
      nullif(p ->> 'approver_id', '')::uuid, coalesce(nullif(p ->> 'review_cycle', '')::int, (t ->> 'cycle')::int, 12),
      coalesce((p ->> 'read_ack')::boolean, (t ->> 'ack')::boolean, false), coalesce(nullif(p ->> 'scope', ''), 'all'), nullif(trim(p ->> 'description'), ''), me)
    returning * into d;
  else
    select * into old from dc.documents where id = did for update;
    if old.id is null then raise exception 'Document not found.'; end if;
    if not app.dc_manages(did) then raise exception 'Only the document''s owner or a controller of its unit can change it.' using errcode = '42501'; end if;
    if old.status = 'Obsolete' then raise exception 'This document is retired.'; end if;
    update dc.documents set title = trim(p ->> 'title'), title_th = nullif(trim(p ->> 'title_th'), ''),
      type_code = case when old.status = 'Draft' then p ->> 'type_code' else type_code end,
      unit_id = case when old.status = 'Draft' then u else unit_id end,
      classification = coalesce(nullif(p ->> 'classification', ''), classification), owner_id = coalesce(nullif(p ->> 'owner_id', '')::uuid, owner_id),
      checker_id = nullif(p ->> 'checker_id', '')::uuid, approver_id = nullif(p ->> 'approver_id', '')::uuid,
      review_cycle = coalesce(nullif(p ->> 'review_cycle', '')::int, review_cycle),
      next_review = case when effective_on is not null and coalesce(nullif(p ->> 'review_cycle', '')::int, review_cycle) <> review_cycle
        then (effective_on + make_interval(months => coalesce(nullif(p ->> 'review_cycle', '')::int, review_cycle)))::date else next_review end,
      read_ack = coalesce((p ->> 'read_ack')::boolean, read_ack), scope = coalesce(nullif(p ->> 'scope', ''), scope), description = nullif(trim(p ->> 'description'), '')
    where id = did returning * into d;
  end if;
  delete from dc.doc_units where doc_id = d.id;
  if d.scope = 'units' then
    insert into dc.doc_units (doc_id, unit_id) select d.id, v::uuid from jsonb_array_elements_text(coalesce(p -> 'units', '[]')) v on conflict do nothing;
  end if;
  perform app.dc_emit(d.id);
  return to_jsonb(d);
end $$;

-- Ask for a step: issue (new), new version (change), review with no change, or retire.
create or replace function public.dc_change_submit(p jsonb) returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); d dc.documents; c dc.changes; k text := p ->> 'kind'; did uuid := (p ->> 'doc_id')::uuid; ver text := nullif(trim(p ->> 'version'), '');
begin
  select * into d from dc.documents where id = did for update;
  if d.id is null then raise exception 'Document not found.'; end if;
  if not app.dc_manages(did) then raise exception 'Only the document''s owner or a controller of its unit can ask for this.' using errcode = '42501'; end if;
  if exists (select 1 from dc.changes x where x.doc_id = did and x.status in ('checking', 'approving')) then raise exception 'This document already has a request in progress.'; end if;
  if k = 'new' and d.status <> 'Draft' then raise exception 'Only a draft can be issued.'; end if;
  if k in ('change', 'review', 'retire') and d.status <> 'Effective' then raise exception 'Only an issued (effective) document can be changed, reviewed or retired.'; end if;
  if k not in ('new', 'change', 'review', 'retire') then raise exception 'Unknown request.'; end if;
  if k in ('new', 'change') then
    if coalesce(p ->> 'pdf_path', '') = '' then raise exception 'Attach the PDF copy for reading.'; end if;
    if left(p ->> 'pdf_path', 41) <> 'doc/' || did::text || '/' then raise exception 'The file belongs to another document.'; end if;
    if coalesce(p ->> 'source_path', '') <> '' and left(p ->> 'source_path', 41) <> 'doc/' || did::text || '/' then raise exception 'The file belongs to another document.'; end if;
    if ver is null then raise exception 'Give the version number.'; end if;
    if k = 'change' and ver = d.version then raise exception 'The new version needs a new number.'; end if;
  end if;
  if k in ('change', 'retire') and coalesce(trim(p ->> 'note'), '') = '' then raise exception 'Say what changes and why.'; end if;
  if d.approver_id is null and not exists (select 1 from dc.unit_roles r where r.unit_id = d.unit_id and r.role in ('approver', 'delegate')) then
    raise exception 'Name an approver on the document, or for its unit in Settings, first.'; end if;
  insert into dc.changes (doc_id, kind, version, note, pdf_path, source_path, source_name, status, requested_by)
  values (did, k, case when k in ('new', 'change') then ver else d.version end, nullif(trim(p ->> 'note'), ''), nullif(p ->> 'pdf_path', ''), nullif(p ->> 'source_path', ''),
    nullif(p ->> 'source_name', ''), case when d.checker_id is null or d.checker_id = me then 'approving' else 'checking' end, me)
  returning * into c;
  update dc.documents set status = case k when 'new' then 'In review' when 'change' then 'Under revision' else status end where id = did;
  return to_jsonb(c);
end $$;

create or replace function public.dc_change_check(p_id uuid, p_ok boolean, p_note text) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); c dc.changes; d dc.documents;
begin
  perform app.need_mfa();
  select * into c from dc.changes where id = p_id for update;
  if c.id is null or c.status <> 'checking' then raise exception 'This request is not waiting for a check.'; end if;
  select * into d from dc.documents where id = c.doc_id for update;
  if d.checker_id is distinct from me then raise exception 'Only the document''s checker can check it.' using errcode = '42501'; end if;
  if not p_ok and coalesce(trim(p_note), '') = '' then raise exception 'Say what needs to change.'; end if;
  update dc.changes set status = case when p_ok then 'approving' else 'rejected' end, checked_by = me, checked_at = now(), check_note = nullif(trim(p_note), '') where id = p_id;
  if not p_ok then update dc.documents set status = case status when 'In review' then 'Draft' when 'Under revision' then 'Effective' else status end where id = d.id; end if;
end $$;

create or replace function public.dc_change_decide(p_id uuid, p_ok boolean, p_note text) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); c dc.changes; d dc.documents; today date := (now() at time zone 'Asia/Bangkok')::date;
begin
  perform app.need_mfa();
  select * into c from dc.changes where id = p_id for update;
  if c.id is null or c.status <> 'approving' then raise exception 'This request is not waiting for approval.'; end if;
  if not app.dc_can_approve(c.doc_id) then raise exception 'Only the document''s approver can approve it.' using errcode = '42501'; end if;
  if c.requested_by = me then raise exception 'Nobody approves their own request.' using errcode = '42501'; end if;
  if not p_ok and coalesce(trim(p_note), '') = '' then raise exception 'Say why it is turned down.'; end if;
  select * into d from dc.documents where id = c.doc_id for update;
  update dc.changes set status = case when p_ok then 'done' else 'rejected' end, decided_by = me, decided_at = now(), decision_note = nullif(trim(p_note), '') where id = p_id;
  if not p_ok then
    update dc.documents set status = case status when 'In review' then 'Draft' when 'Under revision' then 'Effective' else status end where id = d.id;
    return;
  end if;
  if c.kind in ('new', 'change') then
    update dc.documents set status = 'Effective', version = c.version, effective_on = today, next_review = (today + make_interval(months => review_cycle))::date,
      pdf_path = c.pdf_path, source_path = c.source_path, source_name = c.source_name where id = d.id;
  elsif c.kind = 'review' then
    update dc.documents set next_review = (today + make_interval(months => review_cycle))::date where id = d.id;
  else
    update dc.documents set status = 'Obsolete' where id = d.id;
  end if;
  perform app.dc_emit(d.id);
end $$;

create or replace function public.dc_change_cancel(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare c dc.changes;
begin
  select * into c from dc.changes where id = p_id for update;
  if c.id is null or c.status not in ('checking', 'approving') then raise exception 'This request is already closed.'; end if;
  if not (c.requested_by = app.me() or app.dc_manages(c.doc_id)) then raise exception 'Only the person who asked can cancel this.' using errcode = '42501'; end if;
  update dc.changes set status = 'cancelled' where id = p_id;
  update dc.documents set status = case status when 'In review' then 'Draft' when 'Under revision' then 'Effective' else status end where id = c.doc_id;
end $$;

-- A draft that was never issued can be deleted by whoever manages it (nothing reached eGRC or staff).
create or replace function public.dc_draft_delete(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare d dc.documents;
begin
  select * into d from dc.documents where id = p_id for update;
  if d.id is null then raise exception 'Document not found.'; end if;
  if not app.dc_manages(p_id) then raise exception 'Only the document''s owner or a controller of its unit can delete it.' using errcode = '42501'; end if;
  if d.status <> 'Draft' or d.version is not null then raise exception 'Only a draft that was never issued can be deleted. Retire an issued document instead.'; end if;
  delete from dc.documents where id = p_id;
end $$;

create or replace function public.dc_ack(p_doc uuid) returns void language plpgsql security definer set search_path = '' as $$
declare d dc.documents;
begin
  select * into d from dc.documents where id = p_doc;
  if d.id is null or not app.dc_sees(p_doc) or d.version is null then raise exception 'Document not found.'; end if;
  insert into dc.acks (doc_id, version, employee_id) values (p_doc, d.version, app.me()) on conflict do nothing;
end $$;

-- ---------- the one document eGRC already had, copied in once (CP-MAD-01 Code of Conduct) ----------
insert into dc.documents (no, title, title_th, type_code, unit_id, classification, owner_id, review_cycle, read_ack, scope, status, version, effective_on, next_review, egrc_id)
select 'CP-MAD-01', 'Code of Conduct', 'จรรยาบรรณธุรกิจ', 'CP', u.id, 'Internal', (select e.id from people.employees e where lower(e.email) = 'chayanin_cha@uinfo.co.th'),
  12, true, 'all', 'Effective', '1.0', '2026-01-13', '2027-01-13', 'mxznl2b9obo8nf'
from people.units u where u.egrc_id = 'mxy26tedouc54k'
on conflict do nothing;

-- ---------- licence, clear data ----------
alter table app.licences drop constraint licences_app_check;
alter table app.licences add constraint licences_app_check check (app in ('egrc', 'hr', 'facility', 'assets', 'it', 'training', 'procurement', 'suppliers', 'bizdev', 'projects',
  'counter', 'mailroom', 'delivery', 'documents'));
insert into app.licences (app, plan, licence_key, ends_on)
values ('documents', 'standard', app.licence_key(), ((now() at time zone 'Asia/Bangkok')::date + interval '1 year')::date) on conflict (app) do nothing;

revoke all on function app.dc_admin(), app.dc_has_role(uuid, text[]), app.dc_manages(uuid), app.dc_can_approve(uuid), app.dc_involved(uuid), app.dc_my_units(),
  app.dc_sees(uuid), app.dc_type(text), app.dc_type_name(text), app.dc_next_no(text, uuid), app.dc_emit(uuid) from public, anon;
grant execute on function app.dc_file_read_ok(text), app.dc_file_write_ok(text) to authenticated;
revoke all on function public.dc_settings(), public.dc_me(), public.dc_library(), public.dc_register(), public.dc_doc(uuid), public.dc_queue(), public.dc_roles(), public.dc_people(),
  public.dc_settings_save(jsonb), public.dc_role_set(uuid, uuid, text, boolean), public.dc_doc_save(jsonb), public.dc_change_submit(jsonb), public.dc_change_check(uuid, boolean, text),
  public.dc_change_decide(uuid, boolean, text), public.dc_change_cancel(uuid), public.dc_draft_delete(uuid), public.dc_ack(uuid) from public, anon;
grant execute on function public.dc_settings(), public.dc_me(), public.dc_library(), public.dc_register(), public.dc_doc(uuid), public.dc_queue(), public.dc_roles(), public.dc_people(),
  public.dc_settings_save(jsonb), public.dc_role_set(uuid, uuid, text, boolean), public.dc_doc_save(jsonb), public.dc_change_submit(jsonb), public.dc_change_check(uuid, boolean, text),
  public.dc_change_decide(uuid, boolean, text), public.dc_change_cancel(uuid), public.dc_draft_delete(uuid), public.dc_ack(uuid) to authenticated;
