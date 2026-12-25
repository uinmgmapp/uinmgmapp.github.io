-- Fix: a missing role came out as null and slipped past three checks. Treat no role as no access.
do $p$
declare f text; d text;
begin
  foreach f in array array['public.pm_commence(uuid,date,text)', 'public.pm_risk_set(uuid,text,text)', 'public.pm_comment(uuid,text,text)'] loop
    d := pg_get_functiondef(f::regprocedure);
    d := replace(d, 'if not (app.pm_role() in (''admin'', ''salesadmin'') or coalesce(app.bd_role() in (''implementation'', ''head''), false)) then',
                    'if not (coalesce(app.pm_role() in (''admin'', ''salesadmin''), false) or coalesce(app.bd_role() in (''implementation'', ''head''), false)) then');
    d := replace(d, 'if not (app.pm_reviews_for(''gov_comp'') or app.pm_role() = ''admin'') then', 'if not (app.pm_reviews_for(''gov_comp'') or coalesce(app.pm_role() = ''admin'', false)) then');
    d := replace(d, 'and not (app.pm_reviews_for(p_dept) or app.pm_role() = ''admin'') then', 'and not (app.pm_reviews_for(p_dept) or coalesce(app.pm_role() = ''admin'', false)) then');
    if d !~ 'coalesce\(app\.pm_role\(\)' then raise exception '% not patched', f; end if;
    execute d;
  end loop;
end $p$;

-- Same slip in the older job check: someone with no field role could pass it at their own site. Tighten it.
do $p$
declare d text := pg_get_functiondef('public.verify_work(uuid,boolean,text)'::regprocedure);
begin
  if position('coalesce(app.field_role() = ''supervisor'', false)' in d) > 0 then return; end if;
  if position('(app.field_role() = ''supervisor'' and app.on_site(w.site_id))' in d) = 0 then raise exception 'verify_work changed'; end if;
  execute replace(d, '(app.field_role() = ''supervisor'' and app.on_site(w.site_id))', '(coalesce(app.field_role() = ''supervisor'', false) and coalesce(app.on_site(w.site_id), false))');
end $p$;
