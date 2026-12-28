-- Document Center: issue a Form (FM) document from its design template instead of uploading a PDF.
alter table dc.changes add column if not exists from_design boolean not null default false;
alter table dc.documents add column if not exists from_design boolean not null default false;

create or replace function public.dc_change_submit(p jsonb)
 returns jsonb language plpgsql security definer set search_path to ''
as $function$
declare me uuid := app.me(); d dc.documents; c dc.changes; k text := p ->> 'kind'; did uuid := (p ->> 'doc_id')::uuid; ver text := nullif(trim(p ->> 'version'), '');
  fd boolean := coalesce((p ->> 'from_design')::boolean, false) and (p ->> 'kind') in ('new', 'change');
begin
  select * into d from dc.documents where id = did for update;
  if d.id is null then raise exception 'Document not found.'; end if;
  if not app.dc_manages(did) then raise exception 'Only the document''s owner or a controller of its unit can ask for this.' using errcode = '42501'; end if;
  if exists (select 1 from dc.changes x where x.doc_id = did and x.status in ('checking', 'approving')) then raise exception 'This document already has a request in progress.'; end if;
  if k = 'new' and d.status <> 'Draft' then raise exception 'Only a draft can be issued.'; end if;
  if k in ('change', 'review', 'retire') and d.status <> 'Effective' then raise exception 'Only an issued (effective) document can be changed, reviewed or retired.'; end if;
  if k not in ('new', 'change', 'review', 'retire') then raise exception 'Unknown request.'; end if;
  if k in ('new', 'change') then
    if fd then
      if d.type_code <> 'FM' or not exists (select 1 from dc.forms f where f.doc_id = did
          and jsonb_array_length(coalesce(f.draft_fields, f.fields, '[]'::jsonb)) > 0) then
        raise exception 'This document has no design template yet. Design it first, or attach the PDF copy.'; end if;
    else
      if coalesce(p ->> 'pdf_path', '') = '' then raise exception 'Attach the PDF copy for reading.'; end if;
      if left(p ->> 'pdf_path', 41) <> 'doc/' || did::text || '/' then raise exception 'The file belongs to another document.'; end if;
      if coalesce(p ->> 'source_path', '') <> '' and left(p ->> 'source_path', 41) <> 'doc/' || did::text || '/' then raise exception 'The file belongs to another document.'; end if;
    end if;
    if ver is null then raise exception 'Give the version number.'; end if;
    if k = 'change' and ver = d.version then raise exception 'The new version needs a new number.'; end if;
  end if;
  if k in ('change', 'retire') and coalesce(trim(p ->> 'note'), '') = '' then raise exception 'Say what changes and why.'; end if;
  if d.approver_id is null and not exists (select 1 from dc.unit_roles r where r.unit_id = d.unit_id and r.role in ('approver', 'delegate'))
     and not exists (select 1 from people.access a where a.platform = 'admin' and app.dc_active_person(a.employee_id)) then
    raise exception 'Name an approver on the document, or for its unit in Settings, first.'; end if;
  insert into dc.changes (doc_id, kind, version, note, pdf_path, source_path, source_name, status, requested_by, check_result, from_design)
  values (did, k, case when k in ('new', 'change') then ver else d.version end, nullif(trim(p ->> 'note'), ''),
    case when fd then null else nullif(p ->> 'pdf_path', '') end, case when fd then null else nullif(p ->> 'source_path', '') end,
    case when fd then null else nullif(p ->> 'source_name', '') end, case when d.checker_id is null or d.checker_id = me then 'approving' else 'checking' end, me,
    case when not fd and jsonb_typeof(p -> 'check') = 'object' then p -> 'check' end, fd)
  returning * into c;
  update dc.documents set status = case k when 'new' then 'In review' when 'change' then 'Under revision' else status end where id = did;
  return to_jsonb(c);
end $function$;

select app.mig_swap('public.dc_change_decide(uuid,boolean,text)',
  'pdf_path = c.pdf_path, source_path = c.source_path, source_name = c.source_name where id = d.id;',
  'pdf_path = c.pdf_path, source_path = c.source_path, source_name = c.source_name, from_design = c.from_design where id = d.id;');

drop function if exists public.dc_library();
create function public.dc_library()
 returns table(id uuid, no text, title text, title_th text, type_code text, type_name text, unit_name text, classification text, version text, effective_on date, next_review date, status text, read_ack boolean, acked boolean, pdf_path text, from_design boolean)
 language sql stable security definer set search_path to ''
as $function$
  select d.id, d.no, d.title, d.title_th, d.type_code, app.dc_type_name(d.type_code), u.name, d.classification, d.version, d.effective_on, d.next_review, d.status, d.read_ack,
    exists (select 1 from dc.acks k where k.doc_id = d.id and k.version = d.version and k.employee_id = app.me()), d.pdf_path, d.from_design
  from dc.documents d join people.units u on u.id = d.unit_id
  where d.status in ('Effective', 'Under revision') and d.version is not null and app.dc_sees(d.id)
  order by d.no;
$function$;
revoke all on function public.dc_library() from public, anon;
grant execute on function public.dc_library() to authenticated, service_role;

select app.mig_swap('public.dc_register()', '''pdf_path'', d.pdf_path, ''source_path''', '''pdf_path'', d.pdf_path, ''from_design'', d.from_design, ''source_path''');
select app.mig_swap('public.dc_queue()', '''pdf_path'', c.pdf_path, ''source_path''', '''pdf_path'', c.pdf_path, ''from_design'', c.from_design, ''source_path''');
select app.mig_swap('public.dc_doc(uuid)', '''pdf_path'', c.pdf_path, ''source_path''', '''pdf_path'', c.pdf_path, ''from_design'', c.from_design, ''source_path''');

-- Checkers and approvers see the design they are asked to check or approve, drafts included.
create or replace function public.dc_forms()
 returns jsonb language sql stable security definer set search_path to ''
as $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'doc_id', d.id, 'no', d.no, 'title', d.title, 'title_th', d.title_th, 'version', d.version, 'status', d.status,
      'unit_name', u.name, 'fields', f.fields, 'layout', f.layout, 'draft_fields', case when app.dc_involved(d.id) then f.draft_fields end,
      'draft_layout', case when app.dc_involved(d.id) then f.draft_layout end, 'fields_version', f.fields_version, 'manages', app.dc_manages(d.id), 'updated_at', f.updated_at) order by d.no), '[]')
  from dc.forms f join dc.documents d on d.id = f.doc_id join people.units u on u.id = d.unit_id
  where (app.dc_sees(d.id) and d.status <> 'Draft') or app.dc_involved(d.id);
$function$;

create or replace function public.dc_form_print(p_doc uuid)
 returns jsonb language sql stable security definer set search_path to ''
as $function$
  select app.dc_fill(p_doc) || jsonb_build_object('layout', f.layout, 'draft_layout', case when app.dc_involved(p_doc) then f.draft_layout end)
  from dc.forms f where f.doc_id = p_doc and (app.dc_sees(p_doc) or app.dc_involved(p_doc)
    or exists (select 1 from dc.requirements r where r.form_id = f.id and (app.dc_req_sets(r.id) or app.dc_req_can_submit(r.id))));
$function$;
