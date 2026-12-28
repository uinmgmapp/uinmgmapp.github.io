-- Security review 2026-12-28 (L1, L2, L6): remove access that only the row rules were holding back.

-- L2: these could be called without signing in. Each checked rights inside, but sign-out access is not needed.
revoke execute on function public.admin_user_roles_set(uuid, text[]) from public, anon;
revoke execute on function public.count_detail(uuid) from public, anon;
revoke execute on function public.count_groups() from public, anon;
revoke execute on function public.field_task_people(text) from public, anon;
grant execute on function public.admin_user_roles_set(uuid, text[]) to authenticated, service_role;
grant execute on function public.count_detail(uuid) to authenticated, service_role;
grant execute on function public.count_groups() to authenticated, service_role;
grant execute on function public.field_task_people(text) to authenticated, service_role;
-- bcp_push_result is called only by the bcp-push function with the service key
revoke execute on function public.bcp_push_result(text, text) from public, anon, authenticated;
grant execute on function public.bcp_push_result(text, text) to service_role;

-- L1: signed-out callers had full default rights on every API view in public. Nothing signs out reads them.
revoke all on all tables in schema public from anon;
revoke all on all sequences in schema public from anon;
alter default privileges for role postgres in schema public revoke all on tables from anon;
alter default privileges for role postgres in schema public revoke all on sequences from anon;

-- L6: Document Center files: documents, office files, pictures, text, zip; not web pages, SVG or scripts.
update storage.buckets set allowed_mime_types = array[
  'application/pdf',
  'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.ms-excel', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'application/vnd.ms-powerpoint', 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'application/vnd.oasis.opendocument.text', 'application/vnd.oasis.opendocument.spreadsheet', 'application/vnd.oasis.opendocument.presentation',
  'image/png', 'image/jpeg', 'image/webp', 'image/gif', 'image/heic', 'image/heif',
  'text/plain', 'text/csv', 'application/zip', 'application/x-zip-compressed', 'application/octet-stream']
where id = 'dc-files';
