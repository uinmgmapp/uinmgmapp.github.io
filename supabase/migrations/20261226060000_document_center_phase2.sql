-- Document Center phase 2 (user "Go", 26 Dec 2026; choices 1 to 3 "as suggested"):
-- * Word templates: Form documents whose editable file has {{PLACEHOLDERS}}; the app fills the Document Control block
--   from the register (done in the browser, nothing stored here).
-- * File check: when a Word file is attached to a request the browser checks it (typed fonts, other fonts, headings,
--   empty table cells, leftover placeholders, number and version) and the result is kept with the request.
-- * Fill-in forms: a form (fields) belongs to a Form document; staff fill it and the app prints it in the standard layout.
-- * Reports: a required report (form or file) from chosen units, how often and by when. Document Center admins and the
--   document controllers of the asking unit set them; the people named on it (by default each unit's head and
--   controllers) submit; the asking unit accepts or sends back.

-- allowed fonts for the Word check (Cordia New is the company default, as in the sample BCP)
update dc.settings set data = data || jsonb_build_object('fonts', jsonb_build_array('Cordia New')) where not data ? 'fonts';

alter table dc.changes add column if not exists check_result jsonb;

-- re-create submit so it keeps the file check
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
  insert into dc.changes (doc_id, kind, version, note, pdf_path, source_path, source_name, status, requested_by, check_result)
  values (did, k, case when k in ('new', 'change') then ver else d.version end, nullif(trim(p ->> 'note'), ''), nullif(p ->> 'pdf_path', ''), nullif(p ->> 'source_path', ''),
    nullif(p ->> 'source_name', ''), case when d.checker_id is null or d.checker_id = me then 'approving' else 'checking' end, me,
    case when jsonb_typeof(p -> 'check') = 'object' then p -> 'check' end)
  returning * into c;
  update dc.documents set status = case k when 'new' then 'In review' when 'change' then 'Under revision' else status end where id = did;
  return to_jsonb(c);
end $$;

-- history and queue show the check
create or replace function public.dc_doc(p_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'changes', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'kind', c.kind, 'version', c.version, 'note', c.note, 'status', c.status,
        'pdf_path', c.pdf_path, 'source_path', c.source_path, 'source_name', c.source_name, 'check_result', c.check_result,
        'requested_by', app.person_name(c.requested_by), 'requested_at', c.requested_at, 'checked_by', app.person_name(c.checked_by), 'checked_at', c.checked_at, 'check_note', c.check_note,
        'decided_by', app.person_name(c.decided_by), 'decided_at', c.decided_at, 'decision_note', c.decision_note) order by c.requested_at desc), '[]')
      from dc.changes c where c.doc_id = p_id),
    'acks', (select count(*) from dc.acks k join dc.documents d on d.id = k.doc_id and k.version = d.version where k.doc_id = p_id))
  where app.dc_involved(p_id);
$$;
create or replace function public.dc_queue() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'doc_id', d.id, 'no', d.no, 'title', d.title, 'unit_name', u.name, 'kind', c.kind, 'version', c.version, 'note', c.note,
      'status', c.status, 'step', case when c.status = 'checking' then 'check' else 'approve' end, 'pdf_path', c.pdf_path, 'source_path', c.source_path, 'source_name', c.source_name,
      'check_result', c.check_result,
      'requested_by', app.person_name(c.requested_by), 'requested_at', c.requested_at, 'check_note', c.check_note, 'checked_by', app.person_name(c.checked_by),
      'current_version', d.version) order by c.requested_at), '[]')
  from dc.changes c join dc.documents d on d.id = c.doc_id join people.units u on u.id = d.unit_id
  where (c.status = 'checking' and d.checker_id = app.me())
     or (c.status = 'approving' and app.dc_can_approve(d.id) and c.requested_by is distinct from app.me());
$$;

-- Word templates: issued Form documents with an editable file, readable by everyone who can see the document.
create or replace function app.dc_file_read_ok(p_name text) returns boolean language plpgsql stable security definer set search_path = '' as $$
declare parts text[] := string_to_array(p_name, '/'); did uuid; rid uuid;
begin
  if coalesce(parts[1], '') = 'rep' then
    if coalesce(parts[2], '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
    return exists (select 1 from dc.submissions s where s.file_path = p_name and app.dc_sub_sees(s.id))
      or app.dc_req_can_submit(parts[2]::uuid);
  end if;
  if coalesce(parts[1], '') <> 'doc' or coalesce(parts[2], '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  did := parts[2]::uuid;
  if app.dc_involved(did) then return true; end if;
  return app.dc_sees(did) and exists (select 1 from dc.documents d where d.id = did
    and (d.pdf_path = p_name or (d.type_code = 'FM' and d.source_path = p_name)));
end $$;

create or replace function public.dc_templates() returns table (id uuid, no text, title text, title_th text, unit_name text, version text, source_path text, source_name text, pdf_path text)
language sql stable security definer set search_path = '' as $$
  select d.id, d.no, d.title, d.title_th, u.name, d.version, d.source_path, d.source_name, d.pdf_path
  from dc.documents d join people.units u on u.id = d.unit_id
  where d.type_code = 'FM' and d.status in ('Effective', 'Under revision') and d.source_path is not null and app.dc_sees(d.id)
  order by d.no;
$$;

-- What the Word template fills in for a document (Document Control block, change history).
create or replace function public.dc_fill_data(p_doc uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('no', d.no, 'title', d.title, 'title_th', d.title_th, 'type', app.dc_type_name(d.type_code),
    'type_th', app.dc_type(d.type_code) ->> 'name_th', 'classification', d.classification, 'unit', u.name, 'unit_th', u.name_th,
    'version', coalesce(d.version, (select s.data ->> 'first_ver' from dc.settings s)), 'effective_on', d.effective_on, 'next_review', d.next_review,
    'first_issue', (select min(c.decided_at)::date from dc.changes c where c.doc_id = d.id and c.kind = 'new' and c.status = 'done'),
    'prev_review', (select max(c.decided_at)::date from dc.changes c where c.doc_id = d.id and c.kind in ('review', 'change') and c.status = 'done'),
    'author', app.person_name(d.owner_id), 'author_position', (select e.position from people.employees e where e.id = d.owner_id),
    'reviewer', app.person_name(d.checker_id), 'reviewer_position', (select e.position from people.employees e where e.id = d.checker_id),
    'approver', app.person_name(d.approver_id), 'approver_position', (select e.position from people.employees e where e.id = d.approver_id),
    'history', (select coalesce(jsonb_agg(jsonb_build_object('version', c.version, 'date', c.decided_at::date, 'note', coalesce(c.note, case c.kind when 'new' then 'First issue' else '' end)) order by c.decided_at), '[]')
      from dc.changes c where c.doc_id = d.id and c.kind in ('new', 'change') and c.status = 'done'))
  from dc.documents d join people.units u on u.id = d.unit_id
  where d.id = p_doc and app.dc_manages(d.id);
$$;

-- ---------- fill-in forms ----------
create table dc.forms (
  id         uuid primary key default gen_random_uuid(),
  doc_id     uuid not null unique references dc.documents(id) on delete cascade,
  fields     jsonb not null default '[]',
  updated_by uuid references people.employees(id) on delete set null,
  updated_at timestamptz not null default now()
);
create trigger touch before update on dc.forms for each row execute function app.touch();
create trigger track after insert or update or delete on dc.forms for each row execute function audit.track();
alter table dc.forms enable row level security;

create or replace function public.dc_forms() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'doc_id', d.id, 'no', d.no, 'title', d.title, 'title_th', d.title_th, 'version', d.version, 'status', d.status,
      'unit_name', u.name, 'fields', f.fields, 'manages', app.dc_manages(d.id), 'updated_at', f.updated_at) order by d.no), '[]')
  from dc.forms f join dc.documents d on d.id = f.doc_id join people.units u on u.id = d.unit_id
  where app.dc_sees(d.id) and (d.status <> 'Draft' or app.dc_manages(d.id));
$$;

-- Fields: [{key, label, label_th, type: heading|text|long|number|date|choice|yesno|table, required, options[], columns[{key,label}], help}]
create or replace function public.dc_form_save(p_doc uuid, p_fields jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare f jsonb; fid uuid; d dc.documents;
begin
  select * into d from dc.documents where id = p_doc;
  if d.id is null then raise exception 'Document not found.'; end if;
  if d.type_code <> 'FM' then raise exception 'A form belongs to a Form (FM) document.'; end if;
  if not app.dc_manages(p_doc) then raise exception 'Only the form''s owner or a controller of its unit can change it.' using errcode = '42501'; end if;
  if d.status not in ('Draft', 'Effective', 'Under revision') then raise exception 'This form is retired.'; end if;
  if jsonb_typeof(p_fields) <> 'array' or jsonb_array_length(p_fields) = 0 then raise exception 'Add at least one field.'; end if;
  for f in select * from jsonb_array_elements(p_fields) loop
    if coalesce(f ->> 'type', '') not in ('heading', 'text', 'long', 'number', 'date', 'choice', 'yesno', 'table') then raise exception 'Unknown field type.'; end if;
    if coalesce(trim(f ->> 'label'), '') = '' then raise exception 'Each field needs a label.'; end if;
    if f ->> 'type' = 'choice' and jsonb_array_length(coalesce(f -> 'options', '[]')) = 0 then raise exception 'A choice field needs its options.'; end if;
    if f ->> 'type' = 'table' and jsonb_array_length(coalesce(f -> 'columns', '[]')) = 0 then raise exception 'A table needs its columns.'; end if;
  end loop;
  insert into dc.forms (doc_id, fields, updated_by) values (p_doc, p_fields, app.me())
  on conflict (doc_id) do update set fields = excluded.fields, updated_by = excluded.updated_by
  returning id into fid;
  return fid;
end $$;

-- ---------- required reports ----------
create table dc.requirements (
  id          uuid primary key default gen_random_uuid(),
  title       text not null,
  title_th    text,
  owner_unit  uuid not null references people.units(id),
  kind        text not null check (kind in ('form', 'file')),
  form_id     uuid references dc.forms(id) on delete restrict,
  frequency   text not null check (frequency in ('monthly', 'quarterly', 'yearly', 'once')),
  due_days    int not null default 5 check (due_days between 0 and 90),
  starts_on   date not null,
  ends_on     date,
  units       uuid[] not null,
  submitters  uuid[] not null default '{}',
  instructions text,
  active      boolean not null default true,
  created_by  uuid references people.employees(id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check (kind = 'file' or form_id is not null),
  check (cardinality(units) > 0)
);
create trigger touch before update on dc.requirements for each row execute function app.touch();
create trigger track after insert or update or delete on dc.requirements for each row execute function audit.track();
alter table dc.requirements enable row level security;

create table dc.submissions (
  id             uuid primary key default gen_random_uuid(),
  requirement_id uuid not null references dc.requirements(id) on delete cascade,
  unit_id        uuid not null references people.units(id),
  period_start   date not null,
  answers        jsonb,
  form_doc_version text,
  file_path      text,
  file_name      text,
  note           text,
  status         text not null default 'submitted' check (status in ('submitted', 'accepted', 'returned')),
  submitted_by   uuid references people.employees(id) on delete set null,
  submitted_at   timestamptz not null default now(),
  reviewed_by    uuid references people.employees(id) on delete set null,
  reviewed_at    timestamptz,
  review_note    text,
  unique (requirement_id, unit_id, period_start)
);
create trigger track after insert or update or delete on dc.submissions for each row execute function audit.track();
alter table dc.submissions enable row level security;

-- periods: monthly / quarterly / yearly from the start date's month; once = one period
create or replace function app.dc_period_len(p_freq text) returns interval language sql immutable set search_path = '' as $$
  select case p_freq when 'monthly' then interval '1 month' when 'quarterly' then interval '3 months' when 'yearly' then interval '12 months' else interval '100 years' end;
$$;
-- Periods of a requirement that have ended (or, for "once", the single one), newest first, up to 24.
create or replace function app.dc_periods(r dc.requirements) returns table (period_start date, period_end date, due_on date) language sql stable set search_path = '' as $$
  select ps::date, (ps + app.dc_period_len(r.frequency) - interval '1 day')::date,
    case when r.frequency = 'once' then (r.starts_on + make_interval(days => r.due_days))::date
         else (ps + app.dc_period_len(r.frequency) - interval '1 day' + make_interval(days => r.due_days))::date end
  from generate_series(date_trunc('month', r.starts_on), coalesce(least(r.ends_on, (now() at time zone 'Asia/Bangkok')::date), (now() at time zone 'Asia/Bangkok')::date),
    app.dc_period_len(r.frequency)) ps
  where r.frequency = 'once' or (ps + app.dc_period_len(r.frequency) - interval '1 day')::date <= (now() at time zone 'Asia/Bangkok')::date
     or ps::date <= (now() at time zone 'Asia/Bangkok')::date
  order by ps desc limit 24;
$$;

create or replace function app.dc_req_sets(p_req uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select app.dc_admin() or exists (select 1 from dc.requirements r where r.id = p_req and app.dc_has_role(r.owner_unit, array['controller', 'approver', 'delegate']));
$$;
-- Who submits for a unit: the people named on the requirement who belong to the unit; with nobody named,
-- the unit's head (approver or delegate) and document controllers.
create or replace function app.dc_can_submit_for(p_req uuid, p_unit uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from dc.requirements r where r.id = p_req and r.active and p_unit = any(r.units) and (
    (cardinality(r.submitters) > 0 and app.me() = any(r.submitters) and exists (select 1 from people.employees e where e.id = app.me() and e.unit_id = p_unit))
    or (cardinality(r.submitters) > 0 and app.me() = any(r.submitters) and app.dc_has_role(p_unit, array['controller', 'approver', 'delegate']))
    or (cardinality(r.submitters) = 0 and app.dc_has_role(p_unit, array['controller', 'approver', 'delegate']))));
$$;
create or replace function app.dc_req_can_submit(p_req uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from dc.requirements r, unnest(r.units) u where r.id = p_req and app.dc_can_submit_for(r.id, u));
$$;
create or replace function app.dc_sub_sees(p_sub uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from dc.submissions s where s.id = p_sub and (app.dc_req_sets(s.requirement_id) or app.dc_can_submit_for(s.requirement_id, s.unit_id)));
$$;

create or replace function public.dc_requirements() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title, 'title_th', r.title_th, 'owner_unit', r.owner_unit, 'owner_unit_name', ou.name,
      'kind', r.kind, 'form_id', r.form_id, 'form_no', fd.no, 'form_title', fd.title, 'form_version', fd.version, 'form_fields', f.fields, 'frequency', r.frequency, 'due_days', r.due_days, 'starts_on', r.starts_on, 'ends_on', r.ends_on,
      'units', to_jsonb(r.units), 'submitters', to_jsonb(r.submitters), 'instructions', r.instructions, 'active', r.active,
      'sets', app.dc_req_sets(r.id), 'my_units', (select coalesce(jsonb_agg(u), '[]') from unnest(r.units) u where app.dc_can_submit_for(r.id, u)),
      'periods', (select coalesce(jsonb_agg(jsonb_build_object('start', p.period_start, 'end', p.period_end, 'due', p.due_on) order by p.period_start desc), '[]') from app.dc_periods(r) p),
      'subs', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'unit_id', s.unit_id, 'period_start', s.period_start, 'status', s.status, 'submitted_at', s.submitted_at,
          'submitted_by', app.person_name(s.submitted_by), 'review_note', s.review_note)), '[]')
        from dc.submissions s where s.requirement_id = r.id and (app.dc_req_sets(r.id) or app.dc_can_submit_for(r.id, s.unit_id))))
    order by r.title), '[]')
  from dc.requirements r join people.units ou on ou.id = r.owner_unit
  left join dc.forms f on f.id = r.form_id left join dc.documents fd on fd.id = f.doc_id
  where app.dc_req_sets(r.id) or app.dc_req_can_submit(r.id);
$$;

create or replace function public.dc_requirement_save(p jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare rid uuid := nullif(p ->> 'id', '')::uuid; ou uuid := (p ->> 'owner_unit')::uuid; r dc.requirements;
begin
  if not (app.dc_admin() or app.dc_has_role(ou, array['controller', 'approver', 'delegate'])) then
    raise exception 'Only a Document Center admin or a document controller of the asking unit can set a required report.' using errcode = '42501'; end if;
  if rid is not null and not app.dc_req_sets(rid) then raise exception 'You cannot change this required report.' using errcode = '42501'; end if;
  if coalesce(trim(p ->> 'title'), '') = '' then raise exception 'Give the report a name.'; end if;
  if jsonb_array_length(coalesce(p -> 'units', '[]')) = 0 then raise exception 'Choose the units that send it.'; end if;
  if p ->> 'kind' = 'form' and nullif(p ->> 'form_id', '') is null then raise exception 'Choose the form.'; end if;
  if p ->> 'kind' = 'form' and not exists (select 1 from dc.forms f join dc.documents d on d.id = f.doc_id where f.id = (p ->> 'form_id')::uuid and d.status in ('Effective', 'Under revision')) then
    raise exception 'Choose a form whose document is issued.'; end if;
  insert into dc.requirements (id, title, title_th, owner_unit, kind, form_id, frequency, due_days, starts_on, ends_on, units, submitters, instructions, active, created_by)
  values (coalesce(rid, gen_random_uuid()), trim(p ->> 'title'), nullif(trim(p ->> 'title_th'), ''), ou, p ->> 'kind', case when p ->> 'kind' = 'form' then (p ->> 'form_id')::uuid end,
    p ->> 'frequency', coalesce(nullif(p ->> 'due_days', '')::int, 5), coalesce(nullif(p ->> 'starts_on', '')::date, (now() at time zone 'Asia/Bangkok')::date),
    nullif(p ->> 'ends_on', '')::date, array(select jsonb_array_elements_text(p -> 'units')::uuid), array(select jsonb_array_elements_text(coalesce(p -> 'submitters', '[]'))::uuid),
    nullif(trim(p ->> 'instructions'), ''), coalesce((p ->> 'active')::boolean, true), app.me())
  on conflict (id) do update set title = excluded.title, title_th = excluded.title_th, owner_unit = excluded.owner_unit, kind = excluded.kind, form_id = excluded.form_id,
    frequency = excluded.frequency, due_days = excluded.due_days, starts_on = excluded.starts_on, ends_on = excluded.ends_on, units = excluded.units,
    submitters = excluded.submitters, instructions = excluded.instructions, active = excluded.active
  returning * into r;
  return r.id;
end $$;

create or replace function public.dc_submission(p_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select to_jsonb(s) || jsonb_build_object('unit_name', u.name, 'submitted_by_name', app.person_name(s.submitted_by), 'reviewed_by_name', app.person_name(s.reviewed_by),
    'can_review', app.dc_req_sets(s.requirement_id), 'can_submit', app.dc_can_submit_for(s.requirement_id, s.unit_id))
  from dc.submissions s join people.units u on u.id = s.unit_id where s.id = p_id and app.dc_sub_sees(s.id);
$$;

-- Send (or send again after it was sent back) a unit's report for a period.
create or replace function public.dc_submit(p jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare r dc.requirements; s dc.submissions; u uuid := (p ->> 'unit_id')::uuid; ps date := (p ->> 'period_start')::date; f dc.forms; fld jsonb; v jsonb; dv text;
begin
  select * into r from dc.requirements where id = (p ->> 'requirement_id')::uuid;
  if r.id is null then raise exception 'Required report not found.'; end if;
  if not app.dc_can_submit_for(r.id, u) then raise exception 'You are not named to send this report for this unit.' using errcode = '42501'; end if;
  if not exists (select 1 from app.dc_periods(r) x where x.period_start = ps) then raise exception 'This period is not open.'; end if;
  select * into s from dc.submissions where requirement_id = r.id and unit_id = u and period_start = ps for update;
  if s.id is not null and s.status <> 'returned' then raise exception 'This report was already sent. It can be sent again only after it is sent back.'; end if;
  if r.kind = 'file' then
    if coalesce(p ->> 'file_path', '') = '' then raise exception 'Attach the file.'; end if;
    if left(p ->> 'file_path', 41) <> 'rep/' || r.id::text || '/' then raise exception 'The file belongs to another report.'; end if;
  else
    select * into f from dc.forms where id = r.form_id;
    select d.version into dv from dc.documents d where d.id = f.doc_id;
    for fld in select * from jsonb_array_elements(f.fields) loop
      if coalesce((fld ->> 'required')::boolean, false) and fld ->> 'type' <> 'heading' then
        v := p -> 'answers' -> (fld ->> 'key');
        if v is null or v = 'null'::jsonb or (jsonb_typeof(v) = 'string' and trim(v #>> '{}') = '') or (jsonb_typeof(v) = 'array' and jsonb_array_length(v) = 0) then
          raise exception 'Fill in "%".', fld ->> 'label'; end if;
        if fld ->> 'type' = 'table' and exists (select 1 from jsonb_array_elements(v) row, jsonb_array_elements(fld -> 'columns') col
            where coalesce((col ->> 'required')::boolean, true) and coalesce(trim(row ->> (col ->> 'key')), '') = '') then
          raise exception 'Fill every required cell in "%".', fld ->> 'label'; end if;
      end if;
    end loop;
  end if;
  insert into dc.submissions (requirement_id, unit_id, period_start, answers, form_doc_version, file_path, file_name, note, status, submitted_by, submitted_at, reviewed_by, reviewed_at, review_note)
  values (r.id, u, ps, case when r.kind = 'form' then p -> 'answers' end, dv, nullif(p ->> 'file_path', ''), nullif(p ->> 'file_name', ''), nullif(trim(p ->> 'note'), ''), 'submitted', app.me(), now(), null, null, null)
  on conflict (requirement_id, unit_id, period_start) do update set answers = excluded.answers, form_doc_version = excluded.form_doc_version, file_path = excluded.file_path,
    file_name = excluded.file_name, note = excluded.note, status = 'submitted', submitted_by = excluded.submitted_by, submitted_at = now(),
    reviewed_by = null, reviewed_at = null, review_note = null
  returning * into s;
  return s.id;
end $$;

create or replace function public.dc_submission_review(p_id uuid, p_ok boolean, p_note text) returns void language plpgsql security definer set search_path = '' as $$
declare s dc.submissions;
begin
  select * into s from dc.submissions where id = p_id for update;
  if s.id is null then raise exception 'Report not found.'; end if;
  if not app.dc_req_sets(s.requirement_id) then raise exception 'Only the unit that asked for the report can accept it.' using errcode = '42501'; end if;
  if s.submitted_by = app.me() then raise exception 'Nobody accepts their own report.' using errcode = '42501'; end if;
  if s.status <> 'submitted' then raise exception 'This report is not waiting for review.'; end if;
  if not p_ok and coalesce(trim(p_note), '') = '' then raise exception 'Say what needs to change.'; end if;
  update dc.submissions set status = case when p_ok then 'accepted' else 'returned' end, reviewed_by = app.me(), reviewed_at = now(), review_note = nullif(trim(p_note), '') where id = p_id;
end $$;

-- My work: reports I must send (open period not sent or sent back) and reports waiting for my review.
create or replace function public.dc_me() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('admin', app.dc_admin(),
    'controls', (select coalesce(jsonb_agg(distinct r.unit_id), '[]') from dc.unit_roles r where r.employee_id = app.me() and r.role = 'controller'),
    'approves', (select coalesce(jsonb_agg(distinct r.unit_id), '[]') from dc.unit_roles r where r.employee_id = app.me() and r.role in ('approver', 'delegate')),
    'to_check', (select count(*) from dc.changes c join dc.documents d on d.id = c.doc_id where c.status = 'checking' and d.checker_id = app.me()),
    'to_approve', (select count(*) from dc.changes c where c.status = 'approving' and app.dc_can_approve(c.doc_id) and c.requested_by is distinct from app.me()),
    'reviews_due', (select count(*) from dc.documents d where d.status = 'Effective' and d.next_review <= (now() at time zone 'Asia/Bangkok')::date + coalesce((select (s.data ->> 'remind_days')::int from dc.settings s), 60)
       and app.dc_manages(d.id) and not exists (select 1 from dc.changes c where c.doc_id = d.id and c.status in ('checking', 'approving'))),
    'to_ack', (select count(*) from dc.documents d where d.read_ack and d.status in ('Effective', 'Under revision') and d.version is not null and app.dc_sees(d.id)
       and not exists (select 1 from dc.acks k where k.doc_id = d.id and k.version = d.version and k.employee_id = app.me())),
    'to_send', (select count(*) from dc.requirements r cross join lateral unnest(r.units) uu(unit_id) cross join lateral app.dc_periods(r) p
       where r.active and app.dc_can_submit_for(r.id, uu.unit_id) and p.period_start = (select max(x.period_start) from app.dc_periods(r) x)
         and not exists (select 1 from dc.submissions s where s.requirement_id = r.id and s.unit_id = uu.unit_id and s.period_start = p.period_start and s.status <> 'returned')),
    'to_accept', (select count(*) from dc.submissions s where s.status = 'submitted' and app.dc_req_sets(s.requirement_id) and s.submitted_by is distinct from app.me()))
  where app.me() is not null;
$$;

-- uploads for required reports go to rep/<requirement id>/... (same bucket and policies as documents)
create or replace function app.dc_file_write_ok(p_name text) returns boolean language plpgsql stable security definer set search_path = '' as $$
declare parts text[] := string_to_array(p_name, '/');
begin
  if coalesce(parts[2], '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  if parts[1] = 'doc' then return app.dc_manages(parts[2]::uuid); end if;
  if parts[1] = 'rep' then return app.dc_req_can_submit(parts[2]::uuid); end if;
  return false;
end $$;

revoke all on function app.dc_period_len(text), app.dc_periods(dc.requirements), app.dc_req_sets(uuid), app.dc_can_submit_for(uuid, uuid), app.dc_req_can_submit(uuid), app.dc_sub_sees(uuid) from public, anon;
revoke all on function public.dc_templates(), public.dc_fill_data(uuid), public.dc_forms(), public.dc_form_save(uuid, jsonb), public.dc_requirements(), public.dc_requirement_save(jsonb),
  public.dc_submission(uuid), public.dc_submit(jsonb), public.dc_submission_review(uuid, boolean, text) from public, anon;
grant execute on function public.dc_templates(), public.dc_fill_data(uuid), public.dc_forms(), public.dc_form_save(uuid, jsonb), public.dc_requirements(), public.dc_requirement_save(jsonb),
  public.dc_submission(uuid), public.dc_submit(jsonb), public.dc_submission_review(uuid, boolean, text) to authenticated;

-- Document Center prints forms with the company name (from Business Development's company details).
create or replace function public.dc_settings() returns jsonb language sql stable security definer set search_path = '' as $$
  select s.data || jsonb_build_object('company', (select st.value ->> 'company_name' from app.settings st where st.key = 'bd.quote'),
    'company_th', (select st.value ->> 'company_name_th' from app.settings st where st.key = 'bd.quote'))
  from dc.settings s where auth.uid() is not null;
$$;
