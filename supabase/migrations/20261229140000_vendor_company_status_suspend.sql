-- App Backend phase 2: company status, suspend for non-payment, payment records.
-- The company's own status lives in app.settings 'tenant.status' (its own system); App Backend sets it.
create table if not exists vendor.payments (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references vendor.companies (id) on delete cascade,
  paid_on date not null,
  amount numeric check (amount is null or amount >= 0),
  note text,
  created_at timestamptz not null default now(),
  created_by uuid
);
alter table vendor.payments enable row level security;
revoke all on vendor.payments from public, anon, authenticated;
alter table vendor.companies add column if not exists status_reason text, add column if not exists status_at timestamptz;

-- is this company's system blocked for its staff? (suspended now; deletion later)
create or replace function app.tenant_blocked() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select value ->> 'status' from app.settings where key = 'tenant.status'), 'active') <> 'active';
$$;
revoke all on function app.tenant_blocked() from public, anon, authenticated;

-- every server rule goes through app.me(): a blocked company gets nothing done
create or replace function app.me() returns uuid
language sql stable security definer set search_path to '' as $function$
  select app.me_session()
  where not (select app.tenant_blocked())
    and exists (
    select 1 from app.devices d
    where d.session_id = (select app.session_id())
      and d.activated and d.ended_at is null
      and (d.kind = 'field' or (select app.aal2())));
$function$;

-- what the sign-in page shows a blocked company (any signed-in login may ask; it says nothing else)
create or replace function public.tenant_state() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when auth.uid() is null then null else
    coalesce((select jsonb_build_object('status', value ->> 'status', 'since', value ->> 'at') from app.settings where key = 'tenant.status'),
      jsonb_build_object('status', 'active')) end;
$$;
revoke all on function public.tenant_state() from public, anon;
grant execute on function public.tenant_state() to authenticated;

create or replace function public.vb_company_status(p_company uuid, p_status text, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(true); c vendor.companies;
begin
  if p_status not in ('active', 'suspended') then raise exception 'Unknown status.'; end if;
  select * into c from vendor.companies where id = p_company for update;
  if c.id is null then raise exception 'Company not found.'; end if;
  if c.status = 'setup_pending' then raise exception 'This company hasn''t been set up yet.'; end if;
  if p_status = 'suspended' and nullif(trim(p_reason), '') is null then raise exception 'Say why, for example the unpaid invoice.'; end if;
  update vendor.companies set status = p_status, status_reason = nullif(trim(p_reason), ''), status_at = now(), updated_at = now() where id = p_company;
  if c.system = 'this' then
    insert into app.settings (key, value) values ('tenant.status', jsonb_build_object('status', p_status, 'at', now()))
    on conflict (key) do update set value = excluded.value;
  end if;
  perform vendor.note(case when p_status = 'suspended' then 'company.suspend' else 'company.resume' end,
    jsonb_build_object('company', p_company, 'name', c.name, 'reason', nullif(trim(p_reason), '')));
end $$;

create or replace function public.vb_payment_add(p_company uuid, p_paid_on date, p_amount numeric, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(true);
begin
  if not exists (select 1 from vendor.companies where id = p_company) then raise exception 'Company not found.'; end if;
  if p_paid_on is null then raise exception 'Enter the payment date.'; end if;
  if p_amount is not null and p_amount < 0 then raise exception 'The amount can''t be below 0.'; end if;
  insert into vendor.payments (company_id, paid_on, amount, note, created_by) values (p_company, p_paid_on, p_amount, nullif(trim(p_note), ''), me.user_id);
  perform vendor.note('payment.add', jsonb_build_object('company', p_company, 'paid_on', p_paid_on, 'amount', p_amount));
end $$;

create or replace function public.vb_companies() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform vendor.me();
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'admin_name', c.admin_name, 'admin_email', c.admin_email,
      'system', c.system, 'status', c.status, 'status_reason', c.status_reason, 'status_at', c.status_at, 'note', c.note, 'created_at', c.created_at,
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
  foreach f in array array['vb_company_status(uuid,text,text)', 'vb_payment_add(uuid,date,numeric,text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
