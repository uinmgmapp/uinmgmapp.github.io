-- Sites move from Admin to HR (with Units). HR or an admin saves the site record, members and gate code with two-step sign-in;
-- HR can read gate codes, members and the eGRC sync status and resend to eGRC. The to_egrc and audit triggers on ops.sites are
-- unchanged. Facility keeps editing its own site details (fac_site_save).
do $m$
declare f text; def text;
begin
  foreach f in array array['public.admin_save_site(jsonb)', 'public.admin_set_site_member(uuid,uuid,boolean)', 'public.admin_new_gate_code(uuid)', 'public.admin_resend_to_egrc()'] loop
    def := pg_get_functiondef(f::regprocedure);
    if position('perform app.need_admin();' in def) = 0 then raise exception '% changed', f; end if;
    execute replace(def, 'perform app.need_admin();', 'perform app.need_hr();');
  end loop;
  foreach f in array array['public.admin_site_codes()', 'public.admin_site_members(uuid)', 'public.admin_egrc_sync_status()'] loop
    def := pg_get_functiondef(f::regprocedure);
    if position('perform app.need_admin();' in def) = 0 then raise exception '% changed', f; end if;
    execute replace(def, 'perform app.need_admin();', $r$if not app.is_hr() then raise exception 'Only HR can do this.' using errcode = '42501'; end if;$r$);
  end loop;
end $m$;
