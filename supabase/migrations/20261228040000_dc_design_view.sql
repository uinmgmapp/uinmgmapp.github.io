-- Everything needed to show one design-based document on a phone: its fields, page layout and style, company, logo and the document control data.
create or replace function public.dc_design_view(p_doc uuid)
 returns jsonb language sql stable security definer set search_path to ''
as $function$
  select jsonb_build_object(
      'fields', case when jsonb_array_length(f.fields) > 0 then f.fields else coalesce(case when app.dc_involved(p_doc) then f.draft_fields end, '[]'::jsonb) end,
      'layout', coalesce(f.layout, case when app.dc_involved(p_doc) then f.draft_layout end),
      'style', (select x from dc.settings st, jsonb_array_elements(coalesce(st.data -> 'page_styles', '[]')) x
                where x ->> 'key' = coalesce(f.layout, f.draft_layout) ->> 'style' limit 1),
      'company', (select st.value ->> 'company_name' from app.settings st where st.key = 'bd.quote'),
      'company_th', (select st.value ->> 'company_name_th' from app.settings st where st.key = 'bd.quote'),
      'logo_path', (select st.data ->> 'logo_path' from dc.settings st limit 1),
      'info', app.dc_fill(p_doc))
  from dc.forms f where f.doc_id = p_doc and (app.dc_sees(p_doc) or app.dc_involved(p_doc));
$function$;
revoke all on function public.dc_design_view(uuid) from public, anon;
grant execute on function public.dc_design_view(uuid) to authenticated, service_role;
