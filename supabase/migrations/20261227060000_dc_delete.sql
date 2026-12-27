-- Document Center: an Admin can delete a document (user 2026-12-27). Needs a fresh check (Face ID, fingerprint, the code
-- or a phone approval) and a reason; the whole record goes (versions, change requests, read records, form, unit list) and
-- is kept in the audit log. Its files are removed from storage by the app straight after, which only the deleting Admin
-- may do for those exact files, for 10 minutes. eGRC is told, and marks its read-only copy Obsolete (kept as history).
create table if not exists dc.trash (
  name text primary key,
  deleted_by uuid not null,
  at timestamptz not null default now()
);
alter table dc.trash enable row level security;

create or replace function app.dc_file_delete_ok(p_name text) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from dc.trash t where t.name = p_name and t.deleted_by = app.me() and t.at > now() - interval '10 minutes');
$$;
drop policy if exists dc_files_delete on storage.objects;
create policy dc_files_delete on storage.objects for delete to authenticated using (bucket_id = 'dc-files' and app.dc_file_delete_ok(name));

create or replace function public.dc_delete(p_doc uuid, p_reason text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); d dc.documents; files text[];
begin
  if not app.is_admin() then raise exception 'Only an Admin can delete a document.' using errcode = '42501'; end if;
  perform app.need_fresh_check();
  if coalesce(trim(p_reason), '') = '' then raise exception 'Say why it is deleted.'; end if;
  select * into d from dc.documents where id = p_doc for update;
  if d.id is null then raise exception 'This document was not found.'; end if;
  select coalesce(array_agg(distinct f), '{}') into files from (
    select unnest(array[d.pdf_path, d.source_path]) f
    union all select unnest(array[c.pdf_path, c.source_path]) from dc.changes c where c.doc_id = p_doc) x where f is not null and f <> '';
  insert into dc.trash (name, deleted_by) select f, me from unnest(files) f on conflict (name) do update set deleted_by = excluded.deleted_by, at = now();
  perform audit.write('dc.documents', p_doc::text, 'delete', to_jsonb(d) || jsonb_build_object(
    'changes', (select coalesce(jsonb_agg(to_jsonb(c)), '[]') from dc.changes c where c.doc_id = p_doc)), jsonb_build_object('reason', trim(p_reason)));
  -- eGRC keeps its copy as Obsolete (only for documents it had received)
  if d.version is not null then
    insert into outbox.events (type, source, subject, data) values ('documents.document.deleted', 'documents',
      jsonb_build_object('document_id', d.id, 'no', d.no), jsonb_build_object('no', d.no, 'egrc_id', d.egrc_id, 'deleted_on', current_date, 'reason', left(trim(p_reason), 200)));
  end if;
  delete from dc.documents where id = p_doc;
  return jsonb_build_object('no', d.no, 'files', to_jsonb(files));
end $$;
revoke all on function public.dc_delete(uuid, text) from public, anon;
grant execute on function public.dc_delete(uuid, text) to authenticated;
