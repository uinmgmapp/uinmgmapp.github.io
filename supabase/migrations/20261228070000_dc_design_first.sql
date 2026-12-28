-- Document Center: design a form first, then submit it to the register.
-- A design started this way is a Form (FM) draft that is not in the register yet: it has a temporary number,
-- shows only in Templates and My work for the people who manage it, and gets its real number when submitted.
alter table dc.documents add column if not exists registered boolean not null default true;

create or replace function public.dc_design_new(p jsonb)
 returns jsonb language plpgsql security definer set search_path to ''
as $function$
declare me uuid := app.me(); u uuid := nullif(p ->> 'unit_id', '')::uuid; d dc.documents; t jsonb := app.dc_type('FM');
begin
  if me is null then raise exception 'Sign in first.' using errcode = '42501'; end if;
  if coalesce(trim(p ->> 'title'), '') = '' then raise exception 'Give the form a title.'; end if;
  if u is null then raise exception 'Choose the unit that owns the form.'; end if;
  if t is null then raise exception 'The Form (FM) document type is not set up in Settings.'; end if;
  if not (app.dc_admin() or app.dc_has_role(u, array['controller'])) then raise exception 'Only a document controller of this unit can start its forms.' using errcode = '42501'; end if;
  insert into dc.documents (no, title, title_th, type_code, unit_id, classification, owner_id, review_cycle, read_ack, scope, created_by, registered)
  values ('DESIGN-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)), trim(p ->> 'title'), nullif(trim(p ->> 'title_th'), ''), 'FM', u,
    coalesce(t ->> 'cls', 'Internal'), me, coalesce((t ->> 'cycle')::int, 12), coalesce((t ->> 'ack')::boolean, false), 'all', me, false)
  returning * into d;
  return to_jsonb(d);
end $function$;
revoke all on function public.dc_design_new(jsonb) from public, anon;
grant execute on function public.dc_design_new(jsonb) to authenticated, service_role;

-- Submit a finished design to the register: save its register details, give it its real number.
create or replace function public.dc_design_register(p jsonb)
 returns jsonb language plpgsql security definer set search_path to ''
as $function$
declare did uuid := nullif(p ->> 'id', '')::uuid; d dc.documents;
begin
  select * into d from dc.documents where id = did for update;
  if d.id is null then raise exception 'Form not found.'; end if;
  if d.registered then raise exception 'This form is already in the register.'; end if;
  if not app.dc_manages(did) then raise exception 'Only the form''s owner or a controller of its unit can submit it.' using errcode = '42501'; end if;
  if not exists (select 1 from dc.forms f where f.doc_id = did and jsonb_array_length(coalesce(f.draft_fields, f.fields, '[]'::jsonb)) > 0) then
    raise exception 'Save the design first.'; end if;
  perform public.dc_doc_save(p || jsonb_build_object('type_code', 'FM'));
  select * into d from dc.documents where id = did;
  update dc.documents set registered = true, no = app.dc_next_no('FM', d.unit_id) where id = did returning * into d;
  perform audit.write('dc.documents', did::text, 'register_design', null, jsonb_build_object('no', d.no));
  return to_jsonb(d);
end $function$;
revoke all on function public.dc_design_register(jsonb) from public, anon;
grant execute on function public.dc_design_register(jsonb) to authenticated, service_role;

-- Not yet in the register: cannot be issued, and the register list knows it.
select app.mig_swap('public.dc_change_submit(jsonb)',
  'if d.id is null then raise exception ''Document not found.''; end if;',
  'if d.id is null then raise exception ''Document not found.''; end if;
  if not d.registered then raise exception ''Submit this form to the register first.''; end if;');
select app.mig_swap('public.dc_register()', '''manages'', app.dc_manages(d.id),', '''manages'', app.dc_manages(d.id), ''registered'', d.registered,');
