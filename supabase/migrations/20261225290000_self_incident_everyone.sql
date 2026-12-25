-- ISO 27001 asks every staff member to report information security events, so any active employee can report an incident now
-- (from the Employee portal or the field app), not only people with field app access. Incidents still go to eGRC as before.
do $p$
declare d text := pg_get_functiondef('public.report_incident(uuid,text,text,text,timestamptz,text,uuid,uuid,boolean,text)'::regprocedure);
begin
  if position('app.need_field()' in d) = 0 then return; end if;
  d := replace(d, 'declare me uuid := app.need_field(); i ops.incidents; a ops.assets;', 'declare me uuid := app.me(); i ops.incidents; a ops.assets;');
  d := replace(d, E'begin\n  select * into i from ops.incidents where id = p_id;',
    E'begin\n  if me is null then raise exception ''Sign in as an active employee to report an incident.'' using errcode = ''42501''; end if;\n  select * into i from ops.incidents where id = p_id;');
  if position('app.need_field()' in d) > 0 or position('Sign in as an active employee' in d) = 0 then raise exception 'report_incident changed; patch by hand'; end if;
  execute d;
end $p$;
