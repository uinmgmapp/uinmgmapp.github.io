-- Document Center: page styles (header and footer) managed in Settings, and per-form layout switches
-- (style, cover page, table of contents, change history). Layout follows the same draft rule as the fields.
alter table dc.forms add column if not exists layout jsonb not null default '{}', add column if not exists draft_layout jsonb;

update dc.settings set data = data || jsonb_build_object('page_styles', '[
  {"key":"standard","name":"Standard","name_th":"มาตรฐาน","header":["logo","company","title"],"footer":["no","version","class","page"]},
  {"key":"simple","name":"Simple","name_th":"แบบเรียบ","header":["title"],"footer":["page"]}]'::jsonb) where not data ? 'page_styles';

-- settings save kept the other keys (fonts, page styles, logo) instead of replacing the whole record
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
  update dc.settings set data = data || jsonb_build_object('types', p -> 'types', 'format', p ->> 'format', 'first_ver', coalesce(nullif(p ->> 'first_ver', ''), '1.0'),
    'remind_days', coalesce(nullif(p ->> 'remind_days', '')::int, 60), 'class_levels', coalesce(p -> 'class_levels', data -> 'class_levels')), updated_by = me where true;
end $$;

create or replace function public.dc_page_styles_save(p_styles jsonb, p_logo text) returns void language plpgsql security definer set search_path = '' as $$
declare s jsonb; allowed text[] := array['logo', 'company', 'title', 'no', 'version', 'class', 'page'];
begin
  if not app.dc_admin() then raise exception 'Only a Document Center admin can change page styles.' using errcode = '42501'; end if;
  perform app.need_mfa();
  if jsonb_typeof(p_styles) <> 'array' or jsonb_array_length(p_styles) = 0 then raise exception 'Keep at least one page style.'; end if;
  for s in select * from jsonb_array_elements(p_styles) loop
    if coalesce(s ->> 'key', '') !~ '^[a-z0-9_-]{1,30}$' then raise exception 'Each style needs a short key.'; end if;
    if coalesce(trim(s ->> 'name'), '') = '' then raise exception 'Each style needs a name.'; end if;
    if exists (select 1 from jsonb_array_elements_text(coalesce(s -> 'header', '[]') || coalesce(s -> 'footer', '[]')) x where x <> all(allowed)) then raise exception 'Unknown header or footer item.'; end if;
  end loop;
  if (select count(distinct x ->> 'key') from jsonb_array_elements(p_styles) x) <> jsonb_array_length(p_styles) then raise exception 'Two styles share a key.'; end if;
  if nullif(p_logo, '') is not null and p_logo !~ '^set/[0-9a-f-]{36}/[^/]+$' then raise exception 'The logo must be uploaded here.'; end if;
  update dc.settings set data = data || jsonb_build_object('page_styles', p_styles, 'logo_path', nullif(p_logo, '')), updated_by = app.me() where true;
end $$;
revoke all on function public.dc_page_styles_save(jsonb, text) from public, anon;
grant execute on function public.dc_page_styles_save(jsonb, text) to authenticated;

-- settings files (the logo): admins upload, every signed-in person can read
create or replace function app.dc_file_write_ok(p_name text) returns boolean language plpgsql stable security definer set search_path = '' as $$
declare parts text[] := string_to_array(p_name, '/');
begin
  if coalesce(parts[2], '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  if parts[1] = 'doc' then return app.dc_manages(parts[2]::uuid); end if;
  if parts[1] = 'rep' then return app.dc_req_can_submit(parts[2]::uuid); end if;
  if parts[1] = 'set' then return app.dc_admin(); end if;
  return false;
end $$;
create or replace function app.dc_file_read_ok(p_name text) returns boolean language plpgsql stable security definer set search_path = '' as $$
declare parts text[] := string_to_array(p_name, '/'); did uuid;
begin
  if coalesce(parts[1], '') = 'set' then return app.me() is not null; end if;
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

-- Document Control details of a document (no access check; callers check)
create or replace function app.dc_fill(p_doc uuid) returns jsonb language sql stable security definer set search_path = '' as $$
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
  from dc.documents d join people.units u on u.id = d.unit_id where d.id = p_doc;
$$;
revoke all on function app.dc_fill(uuid) from public, anon, authenticated;
create or replace function public.dc_fill_data(p_doc uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select app.dc_fill(p_doc) where app.dc_manages(p_doc);
$$;
-- what a form's printout needs: Document Control details and the form's layout, for anyone who can see the form or uses it in a report
create or replace function public.dc_form_print(p_doc uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select app.dc_fill(p_doc) || jsonb_build_object('layout', f.layout, 'draft_layout', case when app.dc_manages(p_doc) then f.draft_layout end)
  from dc.forms f where f.doc_id = p_doc and (app.dc_sees(p_doc) or exists (select 1 from dc.requirements r where r.form_id = f.id and (app.dc_req_sets(r.id) or app.dc_req_can_submit(r.id))));
$$;
revoke all on function public.dc_form_print(uuid) from public, anon;
grant execute on function public.dc_form_print(uuid) to authenticated;

create or replace function app.dc_form_publish() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.version is not null and new.version is distinct from old.version then
    update dc.forms set fields = coalesce(draft_fields, fields), layout = coalesce(draft_layout, layout), draft_fields = null, draft_layout = null,
      fields_version = case when draft_fields is not null or draft_layout is not null then new.version else fields_version end
    where doc_id = new.id and (draft_fields is not null or draft_layout is not null);
  end if;
  return null;
end $$;

create or replace function public.dc_forms() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'doc_id', d.id, 'no', d.no, 'title', d.title, 'title_th', d.title_th, 'version', d.version, 'status', d.status,
      'unit_name', u.name, 'fields', f.fields, 'layout', f.layout, 'draft_fields', case when app.dc_manages(d.id) then f.draft_fields end,
      'draft_layout', case when app.dc_manages(d.id) then f.draft_layout end, 'fields_version', f.fields_version, 'manages', app.dc_manages(d.id), 'updated_at', f.updated_at) order by d.no), '[]')
  from dc.forms f join dc.documents d on d.id = f.doc_id join people.units u on u.id = d.unit_id
  where app.dc_sees(d.id) and (d.status <> 'Draft' or app.dc_manages(d.id));
$$;

create or replace function public.dc_form_save(p_doc uuid, p_fields jsonb, p_layout jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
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
  if p_layout is not null then
    if jsonb_typeof(p_layout) <> 'object' then raise exception 'Bad layout.'; end if;
    if nullif(p_layout ->> 'style', '') is not null and not exists (select 1 from dc.settings st, jsonb_array_elements(st.data -> 'page_styles') x where x ->> 'key' = p_layout ->> 'style') then
      raise exception 'Choose a page style from Settings.'; end if;
    p_layout := jsonb_build_object('style', nullif(p_layout ->> 'style', ''), 'cover', coalesce((p_layout ->> 'cover')::boolean, false),
      'toc', coalesce((p_layout ->> 'toc')::boolean, false), 'history', coalesce((p_layout ->> 'history')::boolean, false));
  end if;
  insert into dc.forms (doc_id, fields, draft_fields, draft_layout, updated_by) values (p_doc, '[]', p_fields, p_layout, app.me())
  on conflict (doc_id) do update set draft_fields = excluded.draft_fields, draft_layout = coalesce(excluded.draft_layout, dc.forms.draft_layout), updated_by = excluded.updated_by
  returning id into fid;
  return fid;
end $$;
revoke all on function public.dc_form_save(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.dc_form_save(uuid, jsonb, jsonb) to authenticated;
-- the two-argument form saves fields and keeps the layout
create or replace function public.dc_form_save(p_doc uuid, p_fields jsonb) returns uuid language sql security definer set search_path = '' as $$
  select public.dc_form_save(p_doc, p_fields, null::jsonb);
$$;

-- required reports name the form's document, so a printout can show its cover and history
create or replace function public.dc_requirements() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title, 'title_th', r.title_th, 'owner_unit', r.owner_unit, 'owner_unit_name', ou.name,
      'kind', r.kind, 'form_id', r.form_id, 'form_doc_id', fd.id, 'form_no', fd.no, 'form_title', fd.title, 'form_version', fd.version, 'form_fields', f.fields, 'frequency', r.frequency, 'due_days', r.due_days, 'starts_on', r.starts_on, 'ends_on', r.ends_on,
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
