-- Document Center: a Form (FM) document uploaded as files needs only its editable file (Word, Excel); a PDF copy is optional.
-- Readers get the form file from the library to fill it in.
select app.mig_swap('public.dc_change_submit(jsonb)',
  'if coalesce(p ->> ''pdf_path'', '''') = '''' then raise exception ''Attach the PDF copy for reading.''; end if;
      if left(p ->> ''pdf_path'', 41) <> ''doc/'' || did::text || ''/'' then raise exception ''The file belongs to another document.''; end if;',
  'if coalesce(p ->> ''pdf_path'', '''') = '''' and (d.type_code <> ''FM'' or coalesce(p ->> ''source_path'', '''') = '''') then
        raise exception ''%'', case when d.type_code = ''FM'' then ''Attach the form file.'' else ''Attach the PDF copy for reading.'' end; end if;
      if coalesce(p ->> ''pdf_path'', '''') <> '''' and left(p ->> ''pdf_path'', 41) <> ''doc/'' || did::text || ''/'' then raise exception ''The file belongs to another document.''; end if;');

drop function if exists public.dc_library();
create function public.dc_library()
 returns table(id uuid, no text, title text, title_th text, type_code text, type_name text, unit_name text, classification text, version text, effective_on date, next_review date, status text, read_ack boolean, acked boolean, pdf_path text, from_design boolean, form_path text, form_name text)
 language sql stable security definer set search_path to ''
as $function$
  select d.id, d.no, d.title, d.title_th, d.type_code, app.dc_type_name(d.type_code), u.name, d.classification, d.version, d.effective_on, d.next_review, d.status, d.read_ack,
    exists (select 1 from dc.acks k where k.doc_id = d.id and k.version = d.version and k.employee_id = app.me()), d.pdf_path, d.from_design,
    case when d.type_code = 'FM' then d.source_path end, case when d.type_code = 'FM' then d.source_name end
  from dc.documents d join people.units u on u.id = d.unit_id
  where d.status in ('Effective', 'Under revision') and d.version is not null and app.dc_sees(d.id)
  order by d.no;
$function$;
revoke all on function public.dc_library() from public, anon;
grant execute on function public.dc_library() to authenticated, service_role;
