-- Document Center form builder: more block types, photo and file answers, and form edits kept as a draft
-- until the form's document is issued in a new version.
alter table dc.forms add column if not exists draft_fields jsonb, add column if not exists fields_version text;
-- a sent report keeps the form it was filled on
alter table dc.submissions add column if not exists form_fields jsonb;

create or replace function app.dc_form_publish() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.version is not null and new.version is distinct from old.version then
    update dc.forms set fields = draft_fields, draft_fields = null, fields_version = new.version where doc_id = new.id and draft_fields is not null;
  end if;
  return null;
end $$;
revoke all on function app.dc_form_publish() from public, anon, authenticated;
drop trigger if exists form_publish on dc.documents;
create trigger form_publish after update of version on dc.documents for each row execute function app.dc_form_publish();

create or replace function public.dc_forms() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'doc_id', d.id, 'no', d.no, 'title', d.title, 'title_th', d.title_th, 'version', d.version, 'status', d.status,
      'unit_name', u.name, 'fields', f.fields, 'draft_fields', case when app.dc_manages(d.id) then f.draft_fields end, 'fields_version', f.fields_version, 'manages', app.dc_manages(d.id), 'updated_at', f.updated_at) order by d.no), '[]')
  from dc.forms f join dc.documents d on d.id = f.doc_id join people.units u on u.id = d.unit_id
  where app.dc_sees(d.id) and (d.status <> 'Draft' or app.dc_manages(d.id));
$$;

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
    if coalesce(f ->> 'type', '') not in ('heading', 'info', 'text', 'long', 'number', 'date', 'choice', 'checks', 'yesno', 'rating', 'table', 'photo', 'file', 'signature', 'auto') then raise exception 'Unknown field type.'; end if;
    if coalesce(trim(f ->> 'label'), '') = '' then raise exception 'Each field needs a label.'; end if;
    if f ->> 'type' in ('choice', 'checks') and jsonb_array_length(coalesce(f -> 'options', '[]')) = 0 then raise exception 'A choice field needs its options.'; end if;
    if f ->> 'type' = 'table' and jsonb_array_length(coalesce(f -> 'columns', '[]')) = 0 then raise exception 'A table needs its columns.'; end if;
    if f ->> 'type' = 'auto' and coalesce(f ->> 'source', '') not in ('unit', 'period', 'name', 'date') then raise exception 'Choose what the filled-in field shows.'; end if;
    if coalesce(f ->> 'key', '') = '' then raise exception 'Each field needs a key.'; end if;
  end loop;
  if (select count(distinct x ->> 'key') from jsonb_array_elements(p_fields) x) <> jsonb_array_length(p_fields) then raise exception 'Two fields share a key.'; end if;
  -- edits are a draft; they go live when the form's document is issued in a new version (trigger on dc.documents)
  insert into dc.forms (doc_id, fields, draft_fields, updated_by) values (p_doc, '[]', p_fields, app.me())
  on conflict (doc_id) do update set draft_fields = excluded.draft_fields, updated_by = excluded.updated_by
  returning id into fid;
  return fid;
end $$;

create or replace function public.dc_requirement_save(p jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare rid uuid := nullif(p ->> 'id', '')::uuid; ou uuid := (p ->> 'owner_unit')::uuid; r dc.requirements;
begin
  if not (app.dc_admin() or app.dc_has_role(ou, array['controller', 'approver', 'delegate'])) then
    raise exception 'Only a Document Center admin or a document controller of the asking unit can set a required report.' using errcode = '42501'; end if;
  if rid is not null and not app.dc_req_sets(rid) then raise exception 'You cannot change this required report.' using errcode = '42501'; end if;
  if coalesce(trim(p ->> 'title'), '') = '' then raise exception 'Give the report a name.'; end if;
  if jsonb_array_length(coalesce(p -> 'units', '[]')) = 0 then raise exception 'Choose the units that send it.'; end if;
  if p ->> 'kind' = 'form' and nullif(p ->> 'form_id', '') is null then raise exception 'Choose the form.'; end if;
  if p ->> 'kind' = 'form' and not exists (select 1 from dc.forms f join dc.documents d on d.id = f.doc_id where f.id = (p ->> 'form_id')::uuid and d.status in ('Effective', 'Under revision') and jsonb_array_length(f.fields) > 0) then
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
    select coalesce(f.fields_version, d.version) into dv from dc.documents d where d.id = f.doc_id;
    for fld in select * from jsonb_array_elements(f.fields) loop
      v := p -> 'answers' -> (fld ->> 'key');
      if fld ->> 'type' in ('photo', 'file') and v is not null and v <> 'null'::jsonb
         and (jsonb_typeof(v) <> 'object' or left(coalesce(v ->> 'path', ''), 41) <> 'rep/' || r.id::text || '/') then
        raise exception 'The attachment in "%" belongs to another report.', fld ->> 'label'; end if;
      if coalesce((fld ->> 'required')::boolean, false) and fld ->> 'type' not in ('heading', 'info', 'signature', 'auto') then
        v := p -> 'answers' -> (fld ->> 'key');
        if v is null or v = 'null'::jsonb or (jsonb_typeof(v) = 'string' and trim(v #>> '{}') = '') or (jsonb_typeof(v) = 'array' and jsonb_array_length(v) = 0) then
          raise exception 'Fill in "%".', fld ->> 'label'; end if;
        if fld ->> 'type' = 'table' and exists (select 1 from jsonb_array_elements(v) row, jsonb_array_elements(fld -> 'columns') col
            where coalesce((col ->> 'required')::boolean, true) and coalesce(trim(row ->> (col ->> 'key')), '') = '') then
          raise exception 'Fill every required cell in "%".', fld ->> 'label'; end if;
      end if;
    end loop;
  end if;
  insert into dc.submissions (requirement_id, unit_id, period_start, answers, form_fields, form_doc_version, file_path, file_name, note, status, submitted_by, submitted_at, reviewed_by, reviewed_at, review_note)
  values (r.id, u, ps, case when r.kind = 'form' then p -> 'answers' end, case when r.kind = 'form' then f.fields end, dv, nullif(p ->> 'file_path', ''), nullif(p ->> 'file_name', ''), nullif(trim(p ->> 'note'), ''), 'submitted', app.me(), now(), null, null, null)
  on conflict (requirement_id, unit_id, period_start) do update set answers = excluded.answers, form_fields = excluded.form_fields, form_doc_version = excluded.form_doc_version, file_path = excluded.file_path,
    file_name = excluded.file_name, note = excluded.note, status = 'submitted', submitted_by = excluded.submitted_by, submitted_at = now(),
    reviewed_by = null, reviewed_at = null, review_note = null
  returning * into s;
  return s.id;
end $$;

-- files in rep/: readable by whoever uploaded them, or anyone who can see a report that holds them (as its file or in an answer)
create or replace function app.dc_file_read_ok(p_name text) returns boolean language plpgsql stable security definer set search_path = '' as $$
declare parts text[] := string_to_array(p_name, '/'); did uuid;
begin
  if coalesce(parts[1], '') = 'rep' then
    if coalesce(parts[2], '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
    return exists (select 1 from storage.objects o where o.bucket_id = 'dc-files' and o.name = p_name and o.owner_id = (select auth.uid())::text)
      or exists (select 1 from dc.submissions s where s.requirement_id = parts[2]::uuid and app.dc_sub_sees(s.id)
        and (s.file_path = p_name or exists (select 1 from jsonb_each(coalesce(s.answers, '{}')) e where jsonb_typeof(e.value) = 'object' and e.value ->> 'path' = p_name)));
  end if;
  if coalesce(parts[1], '') <> 'doc' or coalesce(parts[2], '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  did := parts[2]::uuid;
  if app.dc_involved(did) then return true; end if;
  return app.dc_sees(did) and exists (select 1 from dc.documents d where d.id = did
    and (d.pdf_path = p_name or (d.type_code = 'FM' and d.source_path = p_name)));
end $$;
