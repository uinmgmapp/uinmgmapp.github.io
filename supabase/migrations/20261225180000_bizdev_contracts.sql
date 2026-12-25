-- Business Development, part 3: negotiation to contract and closing.
-- A contract comes from a won lead (usually its accepted quotation), holds the signed file, dates and a renewal reminder,
-- and is handed over to Implementation, who accept it. Lost leads keep a reason category and the competitor.
create sequence bd.contract_no;

alter table bd.leads add column lost_category text check (lost_category in ('price', 'competitor', 'timing', 'budget', 'no_decision', 'scope', 'other')),
  add column lost_to text;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('bd-contracts', 'bd-contracts', false, 20971520, array['application/pdf', 'image/png', 'image/jpeg'])
on conflict (id) do nothing;
create policy bd_contracts_read on storage.objects for select to authenticated using (bucket_id = 'bd-contracts' and (select app.bd_role()) is not null);
create policy bd_contracts_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'bd-contracts' and (select app.bd_role()) in ('sales', 'salesadmin', 'head'));
create policy bd_contracts_delete on storage.objects for delete to authenticated
  using (bucket_id = 'bd-contracts' and (select app.bd_role()) in ('salesadmin', 'head'));

create table bd.contracts (
  id              uuid primary key default gen_random_uuid(),
  ref             text not null unique default 'CT-' || lpad(nextval('bd.contract_no')::text, 4, '0'),
  lead_id         uuid not null references bd.leads(id) on delete cascade,
  customer_id     uuid not null references bd.customers(id) on delete cascade,
  quote_id        uuid references bd.quotes(id) on delete set null,
  owner_id        uuid references people.employees(id) on delete set null,
  title           text not null,
  customer_ref    text,
  value           numeric(14, 2) not null default 0 check (value >= 0),
  payment_terms   text,
  signed_on       date,
  start_on        date,
  end_on          date,
  notice_days     int not null default 60 check (notice_days between 0 and 365),
  auto_renew      boolean not null default false,
  file_path       text check (file_path ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(pdf|png|jpg)$'),
  status          text not null default 'draft' check (status in ('draft', 'signed', 'ended', 'renewed', 'cancelled')),
  end_note        text,
  renewed_from    uuid references bd.contracts(id) on delete set null,
  handover_to     uuid references people.employees(id) on delete set null,
  handover_notes  text,
  handover_at     timestamptz,
  handover_by     uuid references people.employees(id) on delete set null,
  accepted_at     timestamptz,
  accepted_note   text,
  notes           text,
  created_by      uuid not null references people.employees(id),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  check (end_on is null or start_on is null or end_on >= start_on)
);
create index on bd.contracts (lead_id);
create index on bd.contracts (end_on);
create trigger touch before update on bd.contracts for each row execute function app.touch();
create trigger track after insert or update or delete on bd.contracts for each row execute function audit.track();

alter table bd.contracts enable row level security;
create policy read_contracts on bd.contracts for select to authenticated using (
  app.bd_sees(owner_id) or created_by = (select app.me())
  or ((select app.bd_role()) = 'implementation' and handover_at is not null));
grant select on bd.contracts to authenticated;

create view public.bd_contracts with (security_invoker = true) as
  select k.*, c.code customer_code, c.name customer_name, l.ref lead_ref, l.title lead_title, q.ref quote_ref, q.version quote_version,
    app.person_name(k.owner_id) owner_name, app.person_name(k.handover_to) handover_name, app.person_name(k.handover_by) handover_by_name,
    case when k.status <> 'signed' then k.status
         when k.end_on is not null and k.end_on < (now() at time zone 'Asia/Bangkok')::date then 'expired'
         when k.start_on is not null and k.start_on > (now() at time zone 'Asia/Bangkok')::date then 'upcoming'
         else 'active' end live_status,
    case when k.status = 'signed' and k.end_on is not null then k.end_on - k.notice_days end renew_by
  from bd.contracts k join bd.customers c on c.id = k.customer_id join bd.leads l on l.id = k.lead_id left join bd.quotes q on q.id = k.quote_id;
grant select on public.bd_contracts to authenticated;

-- view of leads gets the new columns
drop view public.bd_leads;
create view public.bd_leads with (security_invoker = true) as
  select l.*, c.code customer_code, c.name customer_name, x.full_name contact_name, x.phone contact_phone, x.email contact_email,
    app.person_name(l.owner_id) owner_name
  from bd.leads l join bd.customers c on c.id = l.customer_id left join bd.contacts x on x.id = l.contact_id;
grant select on public.bd_leads to authenticated;

create or replace function public.bd_lead_lost(p_id uuid, p_category text, p_reason text, p_lost_to text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); l bd.leads;
begin
  select * into l from bd.leads where id = p_id;
  if l.id is null then raise exception 'Lead not found.'; end if;
  if not app.bd_can_edit(l.owner_id) then raise exception 'Only the owner, their manager or Sales Administration can change this lead.'; end if;
  if coalesce(p_category, '') not in ('price', 'competitor', 'timing', 'budget', 'no_decision', 'scope', 'other') then raise exception 'Choose why it was lost.'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Say why the lead was lost.'; end if;
  update bd.leads set stage = 'lost', lost_category = p_category, lost_reason = trim(p_reason), lost_to = nullif(trim(p_lost_to), ''),
    closed_at = coalesce(closed_at, now()) where id = p_id returning * into l;
  update bd.quotes set status = 'declined', decided_at = now(), decision_note = coalesce(decision_note, 'Lead lost: ' || trim(p_reason))
   where lead_id = p_id and status = 'sent';
  return to_jsonb(l);
end $$;

create or replace function public.bd_contract_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); k bd.contracts; kid uuid := nullif(p->>'id', '')::uuid; ld bd.leads; q bd.quotes;
begin
  if coalesce(trim(p->>'title'), '') = '' then raise exception 'Give the contract a title.'; end if;
  if kid is null then
    select * into ld from bd.leads where id = (p->>'lead_id')::uuid;
    if ld.id is null or not (app.bd_sees(ld.owner_id) or ld.created_by = me) then raise exception 'Choose a lead you can see.'; end if;
    if not app.bd_can_edit(ld.owner_id) then raise exception 'Only the lead''s owner, their manager or Sales Administration can make its contract.'; end if;
    if ld.stage = 'lost' then raise exception 'This lead was lost.'; end if;
    if nullif(p->>'quote_id', '') is not null then
      select * into q from bd.quotes where id = (p->>'quote_id')::uuid and lead_id = ld.id;
      if q.id is null then raise exception 'Choose a quotation of this lead.'; end if;
      if q.status not in ('sent', 'accepted') then raise exception 'Use a quotation that was sent to the customer.'; end if;
      if q.status = 'sent' then update bd.quotes set status = 'accepted', decided_at = now() where id = q.id; end if;
    end if;
    insert into bd.contracts (lead_id, customer_id, quote_id, owner_id, title, customer_ref, value, payment_terms, start_on, end_on, notice_days, auto_renew, notes, created_by, renewed_from)
    values (ld.id, ld.customer_id, q.id, ld.owner_id, trim(p->>'title'), nullif(trim(p->>'customer_ref'), ''),
      coalesce(nullif(p->>'value', '')::numeric, q.price_total - q.discount, ld.value, 0), coalesce(nullif(trim(p->>'payment_terms'), ''), q.payment_terms),
      nullif(p->>'start_on', '')::date, nullif(p->>'end_on', '')::date, coalesce(nullif(p->>'notice_days', '')::int, 60), coalesce((p->>'auto_renew')::boolean, false),
      nullif(trim(p->>'notes'), ''), me, nullif(p->>'renewed_from', '')::uuid)
    returning * into k;
    update bd.leads set stage = 'negotiation' where id = ld.id and stage in ('new', 'contacted', 'qualified', 'proposal');
  else
    select * into k from bd.contracts where id = kid for update;
    if k.id is null then raise exception 'Contract not found.'; end if;
    if not (k.created_by = me or app.bd_can_edit(k.owner_id)) then raise exception 'Only the owner, their manager or Sales Administration can change this contract.'; end if;
    if k.status not in ('draft', 'signed') then raise exception 'This contract has ended.'; end if;
    update bd.contracts set title = trim(p->>'title'), customer_ref = nullif(trim(p->>'customer_ref'), ''), value = coalesce(nullif(p->>'value', '')::numeric, 0),
      payment_terms = nullif(trim(p->>'payment_terms'), ''), start_on = nullif(p->>'start_on', '')::date, end_on = nullif(p->>'end_on', '')::date,
      notice_days = coalesce(nullif(p->>'notice_days', '')::int, 60), auto_renew = coalesce((p->>'auto_renew')::boolean, false), notes = nullif(trim(p->>'notes'), '')
    where id = kid returning * into k;
  end if;
  return to_jsonb(k);
end $$;

create or replace function public.bd_contract_sign(p_id uuid, p_signed_on date, p_file text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); k bd.contracts;
begin
  select * into k from bd.contracts where id = p_id for update;
  if k.id is null then raise exception 'Contract not found.'; end if;
  if not (k.created_by = me or app.bd_can_edit(k.owner_id)) then raise exception 'Only the owner, their manager or Sales Administration can do this.'; end if;
  if k.status not in ('draft', 'signed') then raise exception 'This contract has ended.'; end if;
  if p_signed_on is null then raise exception 'Give the date it was signed.'; end if;
  if p_signed_on > (now() at time zone 'Asia/Bangkok')::date then raise exception 'The signing date is in the future.'; end if;
  if coalesce(p_file, k.file_path) is null then raise exception 'Attach the signed contract.'; end if;
  if p_file is not null and p_file !~ ('^' || k.id::text || '/[0-9a-f-]{36}\.(pdf|png|jpg)$') then raise exception 'The file could not be used.'; end if;
  update bd.contracts set status = 'signed', signed_on = p_signed_on, file_path = coalesce(p_file, file_path),
    start_on = coalesce(start_on, p_signed_on) where id = p_id returning * into k;
  update bd.leads set stage = 'won', closed_at = coalesce(closed_at, now()), value = k.value where id = k.lead_id;
  update bd.customers set status = 'customer' where id = k.customer_id and status <> 'customer';
  return to_jsonb(k);
end $$;

create or replace function public.bd_contract_handover(p_id uuid, p_to uuid, p_notes text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); k bd.contracts;
begin
  select * into k from bd.contracts where id = p_id for update;
  if k.id is null then raise exception 'Contract not found.'; end if;
  if not (k.created_by = me or app.bd_can_edit(k.owner_id)) then raise exception 'Only the owner, their manager or Sales Administration can do this.'; end if;
  if k.status <> 'signed' then raise exception 'Hand over a contract once it is signed.'; end if;
  if not exists (select 1 from people.access a where a.employee_id = p_to and a.platform = 'bizdev' and a.role in ('implementation', 'head')) then
    raise exception 'Choose someone in Implementation.'; end if;
  if coalesce(trim(p_notes), '') = '' then raise exception 'Write what Implementation needs to know.'; end if;
  update bd.contracts set handover_to = p_to, handover_notes = trim(p_notes), handover_at = now(), handover_by = me, accepted_at = null, accepted_note = null
   where id = p_id returning * into k;
  return to_jsonb(k);
end $$;

create or replace function public.bd_contract_accept(p_id uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(array['implementation', 'head']); k bd.contracts;
begin
  select * into k from bd.contracts where id = p_id for update;
  if k.id is null or k.handover_at is null then raise exception 'This contract has not been handed over.'; end if;
  if k.handover_to is distinct from me and app.bd_role() <> 'head' then raise exception 'Only the person it was handed to can accept it.'; end if;
  if k.accepted_at is not null then raise exception 'Already accepted.'; end if;
  update bd.contracts set accepted_at = now(), accepted_note = nullif(trim(p_note), '') where id = p_id returning * into k;
  return to_jsonb(k);
end $$;

create or replace function public.bd_contract_end(p_id uuid, p_how text, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); k bd.contracts; n bd.contracts; len int;
begin
  select * into k from bd.contracts where id = p_id for update;
  if k.id is null then raise exception 'Contract not found.'; end if;
  if not (k.created_by = me or app.bd_can_edit(k.owner_id)) then raise exception 'Only the owner, their manager or Sales Administration can do this.'; end if;
  if p_how = 'cancelled' and k.status = 'draft' then
    update bd.contracts set status = 'cancelled', end_note = nullif(trim(p_note), '') where id = p_id returning * into k; return to_jsonb(k);
  end if;
  if k.status <> 'signed' then raise exception 'Only a signed contract can end or renew.'; end if;
  if p_how = 'ended' then
    update bd.contracts set status = 'ended', end_note = nullif(trim(p_note), '') where id = p_id returning * into k; return to_jsonb(k);
  elsif p_how = 'renewed' then
    len := case when k.start_on is not null and k.end_on is not null then k.end_on - k.start_on end;
    insert into bd.contracts (lead_id, customer_id, quote_id, owner_id, title, customer_ref, value, payment_terms, start_on, end_on, notice_days, auto_renew, notes, created_by, renewed_from)
    values (k.lead_id, k.customer_id, k.quote_id, k.owner_id, k.title, k.customer_ref, k.value, k.payment_terms,
      case when k.end_on is not null then k.end_on + 1 end, case when len is not null then ((k.end_on + 1) + age(k.end_on + 1, k.start_on))::date - 1 end, k.notice_days, k.auto_renew, k.notes, me, k.id)
    returning * into n;
    update bd.contracts set status = 'renewed', end_note = nullif(trim(p_note), '') where id = p_id;
    return to_jsonb(n);
  end if;
  raise exception 'Unknown choice.';
end $$;

revoke execute on function public.bd_lead_lost(uuid, text, text, text), public.bd_contract_save(jsonb), public.bd_contract_sign(uuid, date, text),
  public.bd_contract_handover(uuid, uuid, text), public.bd_contract_accept(uuid, text), public.bd_contract_end(uuid, text, text) from public, anon;
grant execute on function public.bd_lead_lost(uuid, text, text, text), public.bd_contract_save(jsonb), public.bd_contract_sign(uuid, date, text),
  public.bd_contract_handover(uuid, uuid, text), public.bd_contract_accept(uuid, text), public.bd_contract_end(uuid, text, text) to authenticated;

-- Clear data: contracts go with the rest of Business Development (signed files stay in storage)
do $do$
declare d text;
begin
  d := pg_get_functiondef('app.clear_groups()'::regprocedure);
  d := replace(d, $x$'Customers, contacts, leads, activities and quotations', 'ลูกค้า ผู้ติดต่อ โอกาสการขาย กิจกรรม และใบเสนอราคา', ARRAY['bd.quote_lines'$x$,
    $x$'Customers, contacts, leads, activities, quotations and contracts (signed files stay in storage)', 'ลูกค้า ผู้ติดต่อ โอกาสการขาย กิจกรรม ใบเสนอราคา และสัญญา (ไฟล์สัญญายังอยู่ในที่เก็บ)', ARRAY['bd.contracts', 'bd.quote_lines'$x$);
  d := replace(d, $x$'Customers, contacts, leads, activities and quotations', 'ลูกค้า ผู้ติดต่อ โอกาสการขาย กิจกรรม และใบเสนอราคา', array['bd.quote_lines'$x$,
    $x$'Customers, contacts, leads, activities, quotations and contracts (signed files stay in storage)', 'ลูกค้า ผู้ติดต่อ โอกาสการขาย กิจกรรม ใบเสนอราคา และสัญญา (ไฟล์สัญญายังอยู่ในที่เก็บ)', array['bd.contracts', 'bd.quote_lines'$x$);
  if position('bd.contracts' in d) = 0 then raise exception 'clear_groups not changed'; end if;
  execute d;
  d := pg_get_functiondef('app.clear_order()'::regprocedure);
  d := replace(d, $x$'ops.floor_plans', 'bd.quote_lines'$x$, $x$'ops.floor_plans', 'bd.contracts', 'bd.quote_lines'$x$);
  if position('bd.contracts' in d) = 0 then raise exception 'clear_order not changed'; end if;
  execute d;
  d := pg_get_functiondef('public.admin_clear_data(text[],text)'::regprocedure);
  d := replace(d, $x$perform setval('bd.quote_no', 1, false); end if;$x$, $x$perform setval('bd.quote_no', 1, false); end if;
  if not exists (select 1 from bd.contracts) then perform setval('bd.contract_no', 1, false); end if;$x$);
  if position('bd.contract_no' in d) = 0 then raise exception 'admin_clear_data not changed'; end if;
  execute d;
end $do$;
