create or replace function public.org_purge_data() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  purge text[]; keep_fk record; fks jsonb := '[]'::jsonb; f jsonb; n_users int; nm text; cid uuid;
  v_code text := upper(substr(encode(extensions.gen_random_bytes(8), 'hex'), 1, 12));
begin
  if not app.org_delete_due() then raise exception 'Nothing is due for deletion.'; end if;
  select c.id, c.name into cid, nm from vendor.companies c where c.system = 'this';

  select array_agg(format('%I.%I', n.nspname, c.relname)) into purge
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where c.relkind in ('r', 'p') and (
      n.nspname in ('people', 'ops', 'bd', 'trn', 'pm', 'srm', 'pc', 'dc', 'pts', 'bcp', 'outbox', 'audit')
      or (n.nspname = 'app' and c.relname in ('activation_codes', 'devices', 'invoices', 'licence_requests', 'owner', 'phone_activations', 'phone_approvals', 'push_subs')))
    and format('%I.%I', n.nspname, c.relname) not in ('people.roles', 'pc.settings', 'dc.settings', 'pts.settings');

  -- Kept tables that point at purged ones (like updated_by): clear the pointer, drop the link, put it back after.
  for keep_fk in
    select con.conname, format('%I.%I', rn.nspname, rc.relname) tbl, pg_get_constraintdef(con.oid) def,
      (select string_agg(format('%I = null', a.attname), ', ') from pg_attribute a where a.attrelid = con.conrelid and a.attnum = any (con.conkey)) setnull
    from pg_constraint con join pg_class rc on rc.oid = con.conrelid join pg_namespace rn on rn.oid = rc.relnamespace
      join pg_class fc on fc.oid = con.confrelid join pg_namespace fn on fn.oid = fc.relnamespace
    where con.contype = 'f' and format('%I.%I', fn.nspname, fc.relname) = any (purge)
      and not (format('%I.%I', rn.nspname, rc.relname) = any (purge))
  loop
    execute format('update %s set %s where true', keep_fk.tbl, keep_fk.setnull);
    execute format('alter table %s drop constraint %I', keep_fk.tbl, keep_fk.conname);
    fks := fks || jsonb_build_object('tbl', keep_fk.tbl, 'name', keep_fk.conname, 'def', keep_fk.def);
  end loop;

  alter table audit.log disable trigger user;
  execute 'truncate table ' || array_to_string(purge, ', ') || ' restart identity';
  alter table audit.log enable trigger user;

  for f in select * from jsonb_array_elements(fks) loop
    execute format('alter table %s add constraint %I %s', f ->> 'tbl', f ->> 'name', f ->> 'def');
  end loop;

  -- Back to a fresh system.
  delete from people.roles where not builtin;
  update people.roles set rights = coalesce(defaults, rights), created_by = null, updated_by = null, updated_at = now() where builtin;
  update app.licences set active = false, added_at = null, trial_used_on = null, note = null, updated_by = null, updated_at = now() where true;
  delete from app.settings where key in ('tenant.status', 'org.profile', 'admin.access_reviews');
  update app.billing_settings set bill_to = null, updated_by = null where true;
  update dc.settings set data = data - 'logo_path', updated_by = null where true;
  update pc.settings set data = data - array['md_id', 'acct_id', 'it_mgr_id', 'md_backup_id', 'acct_backup_id', 'it_mgr_backup_id'] where true;
  update pts.settings set updated_by = null where true;

  delete from vendor.staff where dual;
  delete from auth.users u where not exists (select 1 from vendor.staff s where s.user_id = u.id);
  get diagnostics n_users = row_count;

  update app.setup set code = substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4) || '-' || substr(v_code, 9, 4), done_at = null, done_by = null, fails = 0, locked_until = null
  where id = 1;

  update vendor.companies set status = 'setup_pending', deleted_at = now(), delete_on = null, delete_asked_by = null, restore_asked_at = null,
    status_reason = 'Deleted. Send a new setup invitation to start again.', status_at = now(), updated_at = now() where id = cid;
  perform audit.write('org', 'this', 'deleted', null, jsonb_build_object('name', nm));
  insert into vendor.log (actor, action, detail) values (null, 'company.deleted', jsonb_build_object('company', cid, 'name', nm, 'logins_removed', n_users));
  return jsonb_build_object('tables', cardinality(purge), 'logins_removed', n_users);
end $$;
revoke all on function public.org_purge_data() from public, anon, authenticated;
