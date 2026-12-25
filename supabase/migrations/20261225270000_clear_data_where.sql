-- Clear data: Supabase's safe-update guard refuses a DELETE with no WHERE clause, so say "where true".
do $p$
declare d text := pg_get_functiondef('public.admin_clear_data(text[],text)'::regprocedure);
begin
  if position('execute format(''delete from %s where true'', t);' in d) > 0 then return; end if;
  if position('execute format(''delete from %s'', t);' in d) = 0 then raise exception 'admin_clear_data changed; patch by hand'; end if;
  execute replace(d, 'execute format(''delete from %s'', t);', 'execute format(''delete from %s where true'', t);');
end $p$;
