-- The API blocks UPDATE statements with no WHERE clause (pg_safeupdate). Three settings saves updated their single
-- settings row without one, so they failed when called from the apps: Document Center settings, page styles (logo), Admin billing settings.
do $m$
declare f text; d text;
begin
  foreach f in array array['public.dc_settings_save(jsonb)', 'public.dc_page_styles_save(jsonb, text)'] loop
    d := pg_get_functiondef(f::regprocedure);
    d := regexp_replace(d, '(update dc\.settings set .*?), updated_by = (me|app\.me\(\));', '\1, updated_by = \2 where true;', 's');
    if d !~ 'where true;' then raise exception 'patch failed for %', f; end if;
    execute d;
  end loop;
  d := pg_get_functiondef('public.admin_billing_save(jsonb)'::regprocedure);
  d := replace(d, 'updated_by = me;', 'updated_by = me where true;');
  if d !~ 'where true;' then raise exception 'patch failed for billing'; end if;
  execute d;
end $m$;
