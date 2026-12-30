-- Delete now: Immediately (backup within minutes, then the deletion) or Scheduled (03:30 Thai time after the nightly backup).
drop function if exists public.vb_company_delete_now(uuid, text);
create or replace function public.vb_company_delete_now(p_company uuid, p_name text, p_when text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(true); c vendor.companies; now_ boolean := p_when = 'now';
begin
  if p_when not in ('now', 'scheduled') then raise exception 'Pick Immediately or Scheduled.'; end if;
  if not exists (select 1 from jsonb_array_elements(coalesce(auth.jwt() -> 'amr', '[]'::jsonb)) a
                 where a ->> 'method' = 'totp' and coalesce((a ->> 'timestamp')::bigint, 0) >= extract(epoch from now())::bigint - 300) then
    raise exception 'Enter your authenticator code again first.';
  end if;
  select * into c from vendor.companies where id = p_company for update;
  if c.id is null then raise exception 'Company not found.'; end if;
  if c.status <> 'deleting' then raise exception 'Only a company that asked to be deleted can be deleted now.'; end if;
  if lower(trim(coalesce(p_name, ''))) <> lower(c.name) then raise exception 'Type the company name exactly as shown.'; end if;
  update vendor.companies set delete_on = least(coalesce(delete_on, now()), now()), updated_at = now() where id = p_company;
  if c.system = 'this' then
    update app.settings set value = value || jsonb_build_object('delete_on', least(coalesce((value ->> 'delete_on')::timestamptz, now()), now()), 'immediate', now_)
    where key = 'tenant.status';
  end if;
  perform vendor.note(case when now_ then 'company.delete_immediately' else 'company.delete_now' end, jsonb_build_object('company', p_company, 'name', c.name));
  return jsonb_build_object('delete_on', now(), 'immediate', now_);
end $$;
revoke all on function public.vb_company_delete_now(uuid, text, text) from public, anon;
grant execute on function public.vb_company_delete_now(uuid, text, text) to authenticated;

-- The backup workflow checks this every 10 minutes: true when an owner picked Immediately and no backup has run since.
create or replace function app.org_delete_now_pending() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select (s.value ->> 'status') = 'deleting' and coalesce((s.value ->> 'immediate')::boolean, false)
      and (s.value ->> 'delete_on')::timestamptz <= now()
      and coalesce((select (b.value ->> 'at')::timestamptz from app.settings b where b.key = 'backup.last'), '-infinity') <= (s.value ->> 'delete_on')::timestamptz
    from app.settings s where s.key = 'tenant.status'), false);
$$;
revoke all on function app.org_delete_now_pending() from public, anon, authenticated;

create or replace function public.vb_companies() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform vendor.me();
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'admin_name', c.admin_name, 'admin_email', c.admin_email,
      'system', c.system, 'status', c.status, 'status_reason', c.status_reason, 'status_at', c.status_at, 'note', c.note, 'created_at', c.created_at,
      'delete_on', c.delete_on, 'delete_asked_by', c.delete_asked_by, 'restore_asked_at', c.restore_asked_at, 'deleted_at', c.deleted_at,
      'immediate', case when c.system = 'this' then coalesce((select (s.value ->> 'immediate')::boolean from app.settings s where s.key = 'tenant.status'), false) end,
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
