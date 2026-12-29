-- Delete Organization: an Admin flags the company for deletion; 30 days later (or after App Backend's Delete now),
-- the nightly job removes the company's data, files and Workplace logins, after a backup taken after the deletion date.

alter table vendor.companies drop constraint if exists companies_status_check;
alter table vendor.companies add constraint companies_status_check check (status in ('setup_pending', 'active', 'suspended', 'deleting'));
alter table vendor.companies add column if not exists delete_on timestamptz, add column if not exists delete_asked_by text,
  add column if not exists restore_asked_at timestamptz, add column if not exists deleted_at timestamptz;

-- Who is an Admin, without app.me() (which is blocked while the company is being deleted).
create or replace function app.blocked_admin() returns uuid
language sql stable security definer set search_path = '' as $$
  select e from (select app.me_session() e) x
  where e is not null and (select app.aal2())
    and exists (select 1 from people.access a where a.employee_id = x.e and a.platform = 'admin');
$$;
revoke all on function app.blocked_admin() from public, anon, authenticated;

create or replace function public.tenant_state() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when auth.uid() is null then null else
    coalesce((select jsonb_build_object('status', value ->> 'status', 'since', value ->> 'at', 'delete_on', value ->> 'delete_on',
        'restore_asked_at', value ->> 'restore_asked_at',
        'can_restore', (value ->> 'status') = 'deleting' and exists (select 1 from people.access a where a.employee_id = (select app.me_session()) and a.platform = 'admin'))
      from app.settings where key = 'tenant.status'),
      jsonb_build_object('status', 'active')) end;
$$;

create or replace function public.org_delete_start(p_name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); nm text; who text; due timestamptz := now() + interval '30 days';
begin
  perform app.need_fresh_check();
  nm := coalesce(nullif(trim((select value ->> 'name' from app.settings where key = 'org.profile')), ''),
                 (select c.name from vendor.companies c where c.system = 'this'));
  if nm is null or lower(trim(coalesce(p_name, ''))) <> lower(nm) then raise exception 'Type the company name exactly as shown.'; end if;
  select coalesce(e.full_name, e.email) into who from people.employees e where e.id = me;
  insert into app.settings (key, value) values ('tenant.status', jsonb_build_object('status', 'deleting', 'at', now(), 'delete_on', due))
  on conflict (key) do update set value = excluded.value;
  update vendor.companies set status = 'deleting', delete_on = due, delete_asked_by = who, restore_asked_at = null,
    status_reason = 'Admin asked to delete the company', status_at = now(), updated_at = now() where system = 'this';
  perform audit.write('org', 'this', 'delete_requested', null, jsonb_build_object('delete_on', due, 'by', who));
  perform vendor.note('company.delete_asked', jsonb_build_object('name', nm, 'by', who, 'delete_on', due));
  return jsonb_build_object('delete_on', due);
end $$;

create or replace function public.org_restore_ask() returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.blocked_admin(); who text;
begin
  if me is null then raise exception 'Only an admin can ask to restore the company.'; end if;
  if coalesce((select value ->> 'status' from app.settings where key = 'tenant.status'), '') <> 'deleting' then raise exception 'The company isn''t being deleted.'; end if;
  select coalesce(e.full_name, e.email) into who from people.employees e where e.id = me;
  update app.settings set value = value || jsonb_build_object('restore_asked_at', now()) where key = 'tenant.status';
  update vendor.companies set restore_asked_at = now(), updated_at = now() where system = 'this';
  perform audit.write('org', 'this', 'restore_asked', null, jsonb_build_object('by', who));
  perform vendor.note('company.restore_asked', jsonb_build_object('by', who));
end $$;

-- App Backend: Restore (back to active) and Delete now.
create or replace function public.vb_company_status(p_company uuid, p_status text, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(true); c vendor.companies;
begin
  if p_status not in ('active', 'suspended') then raise exception 'Unknown status.'; end if;
  select * into c from vendor.companies where id = p_company for update;
  if c.id is null then raise exception 'Company not found.'; end if;
  if c.status = 'setup_pending' then raise exception 'This company hasn''t been set up yet.'; end if;
  if c.status = 'deleting' and p_status = 'suspended' then raise exception 'This company is being deleted. Restore it first.'; end if;
  if p_status = 'suspended' and nullif(trim(p_reason), '') is null then raise exception 'Say why, for example the unpaid invoice.'; end if;
  update vendor.companies set status = p_status, status_reason = nullif(trim(p_reason), ''), status_at = now(), updated_at = now(),
    delete_on = null, delete_asked_by = null, restore_asked_at = null where id = p_company;
  if c.system = 'this' then
    insert into app.settings (key, value) values ('tenant.status', jsonb_build_object('status', p_status, 'at', now()))
    on conflict (key) do update set value = excluded.value;
  end if;
  perform vendor.note(case when c.status = 'deleting' then 'company.restore' when p_status = 'suspended' then 'company.suspend' else 'company.resume' end,
    jsonb_build_object('company', p_company, 'name', c.name, 'reason', nullif(trim(p_reason), '')));
end $$;

create or replace function public.vb_company_delete_now(p_company uuid, p_name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(true); c vendor.companies;
begin
  if not exists (select 1 from jsonb_array_elements(coalesce(auth.jwt() -> 'amr', '[]'::jsonb)) a
                 where a ->> 'method' = 'totp' and coalesce((a ->> 'timestamp')::bigint, 0) >= extract(epoch from now())::bigint - 300) then
    raise exception 'Enter your authenticator code again first.';
  end if;
  select * into c from vendor.companies where id = p_company for update;
  if c.id is null then raise exception 'Company not found.'; end if;
  if c.status <> 'deleting' then raise exception 'Only a company that asked to be deleted can be deleted now.'; end if;
  if lower(trim(coalesce(p_name, ''))) <> lower(c.name) then raise exception 'Type the company name exactly as shown.'; end if;
  update vendor.companies set delete_on = now(), updated_at = now() where id = p_company;
  if c.system = 'this' then
    update app.settings set value = value || jsonb_build_object('delete_on', now()) where key = 'tenant.status';
  end if;
  perform vendor.note('company.delete_now', jsonb_build_object('company', p_company, 'name', c.name));
  return jsonb_build_object('delete_on', now());
end $$;

-- The nightly backup records itself; deletion only runs after a backup taken after the deletion date.
create or replace function app.backup_recorded() returns void
language sql security definer set search_path = '' as $$
  insert into app.settings (key, value) values ('backup.last', jsonb_build_object('at', now()))
  on conflict (key) do update set value = excluded.value;
$$;
revoke all on function app.backup_recorded() from public, anon, authenticated;

create or replace function app.org_delete_due() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select (s.value ->> 'status') = 'deleting' and (s.value ->> 'delete_on')::timestamptz <= now()
      and coalesce((select (b.value ->> 'at')::timestamptz from app.settings b where b.key = 'backup.last'), '-infinity') > (s.value ->> 'delete_on')::timestamptz
    from app.settings s where s.key = 'tenant.status'), false);
$$;
revoke all on function app.org_delete_due() from public, anon, authenticated;

-- Key that lets the purge Edge Function in; kept in Vault, never shown.
do $$ begin
  if not exists (select 1 from vault.secrets where name = 'org_purge_key') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'org_purge_key', 'Lets the nightly job call the org-purge Edge Function');
  end if;
end $$;

create or replace function public.org_purge_key_ok(p_key text) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_key is not null and p_key = (select decrypted_secret from vault.decrypted_secrets where name = 'org_purge_key');
$$;
revoke all on function public.org_purge_key_ok(text) from public, anon, authenticated;
grant execute on function public.org_purge_key_ok(text) to service_role;

create or replace function public.org_purge_files() returns table (bucket text, name text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.org_delete_due() then raise exception 'Nothing is due for deletion.'; end if;
  return query select o.bucket_id::text, o.name::text from storage.objects o;
end $$;
revoke all on function public.org_purge_files() from public, anon, authenticated;
grant execute on function public.org_purge_files() to service_role;

-- Removes the company's data and Workplace logins. Keeps the rights catalogue, built-in roles (reset to their
-- defaults), the app catalogue and prices, shared settings, and App Backend's own records.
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
    execute format('update %s set %s', keep_fk.tbl, keep_fk.setnull);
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
  update people.roles set rights = coalesce(defaults, rights), created_by = null, updated_by = null, updated_at = now();
  update app.licences set active = false, added_at = null, trial_used_on = null, note = null, updated_by = null, updated_at = now();
  delete from app.settings where key in ('tenant.status', 'org.profile', 'admin.access_reviews');
  update app.billing_settings set bill_to = null, updated_by = null;
  update dc.settings set data = data - 'logo_path', updated_by = null;
  update pc.settings set data = data - array['md_id', 'acct_id', 'it_mgr_id', 'md_backup_id', 'acct_backup_id', 'it_mgr_backup_id'];
  update pts.settings set updated_by = null;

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
grant execute on function public.org_purge_data() to service_role;

-- Nightly at 03:30 Bangkok, an hour after the 02:30 backup: start the purge if one is due.
create or replace function app.org_delete_run() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not app.org_delete_due() then return; end if;
  perform net.http_post(
    url := 'https://gsibxpqwdtjjpnlimkvn.supabase.co/functions/v1/org-purge',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-purge-key', (select decrypted_secret from vault.decrypted_secrets where name = 'org_purge_key')),
    body := '{}'::jsonb, timeout_milliseconds := 120000);
end $$;
revoke all on function app.org_delete_run() from public, anon, authenticated;
select cron.schedule('org-delete-due', '30 20 * * *', 'select app.org_delete_run()');

create or replace function public.vb_companies() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform vendor.me();
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'admin_name', c.admin_name, 'admin_email', c.admin_email,
      'system', c.system, 'status', c.status, 'status_reason', c.status_reason, 'status_at', c.status_at, 'note', c.note, 'created_at', c.created_at,
      'delete_on', c.delete_on, 'delete_asked_by', c.delete_asked_by, 'restore_asked_at', c.restore_asked_at, 'deleted_at', c.deleted_at,
      'backup_at', case when c.system = 'this' then (select s.value ->> 'at' from app.settings s where s.key = 'backup.last') end,
      'setup_done', case when c.system = 'this' then (select s.done_at from app.setup s where s.id = 1) end,
      'staff_n', case when c.system = 'this' then (select count(*) from people.employees e where e.status = 'active') end,
      'apps_on', case when c.system = 'this' then (select count(*) from app.licences l where l.added_at is not null and l.active) end,
      'payments', (select coalesce(jsonb_agg(jsonb_build_object('paid_on', p.paid_on, 'amount', p.amount, 'note', p.note,
          'by', (select x.name from vendor.staff x where x.user_id = p.created_by)) order by p.paid_on desc, p.created_at desc), '[]'::jsonb)
        from vendor.payments p where p.company_id = c.id),
      'invites', (select coalesce(jsonb_agg(jsonb_build_object('sent_at', i.sent_at, 'admin_email', i.admin_email,
          'by', (select x.name from vendor.staff x where x.user_id = i.sent_by)) order by i.sent_at desc), '[]'::jsonb)
        from vendor.invitations i where i.company_id = c.id))
    order by c.created_at) from vendor.companies c), '[]'::jsonb);
end $$;

do $$ declare f text; begin
  foreach f in array array['org_delete_start(text)', 'org_restore_ask()', 'vb_company_delete_now(uuid,text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
