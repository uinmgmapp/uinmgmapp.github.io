-- Business Development, part 5: Sales Administration.
-- Documents to chase or send for a customer, lead or contract (with status and an optional file),
-- follow-up reminders assigned to a person, and customer feedback recorded after a contract is handed over.
create table bd.documents (
  id          uuid primary key default gen_random_uuid(),
  customer_id uuid not null references bd.customers(id) on delete cascade,
  lead_id     uuid references bd.leads(id) on delete cascade,
  contract_id uuid references bd.contracts(id) on delete cascade,
  owner_id    uuid references people.employees(id) on delete set null,
  doc_type    text not null,
  title       text not null,
  direction   text not null default 'from_customer' check (direction in ('from_customer', 'to_customer', 'internal')),
  status      text not null default 'needed' check (status in ('needed', 'requested', 'received', 'sent', 'done', 'not_needed')),
  due_on      date,
  assigned_to uuid references people.employees(id) on delete set null,
  file_path   text check (file_path ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(pdf|png|jpg)$'),
  note        text,
  created_by  uuid not null references people.employees(id),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index on bd.documents (customer_id);
create index on bd.documents (status);

create table bd.followups (
  id          uuid primary key default gen_random_uuid(),
  customer_id uuid references bd.customers(id) on delete cascade,
  lead_id     uuid references bd.leads(id) on delete cascade,
  contract_id uuid references bd.contracts(id) on delete cascade,
  document_id uuid references bd.documents(id) on delete cascade,
  title       text not null,
  due_on      date not null,
  assigned_to uuid not null references people.employees(id),
  done_at     timestamptz,
  done_note   text,
  created_by  uuid not null references people.employees(id),
  created_at  timestamptz not null default now()
);
create index on bd.followups (assigned_to, done_at);

create table bd.feedback (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references bd.customers(id) on delete cascade,
  contract_id  uuid references bd.contracts(id) on delete cascade,
  contact_id   uuid references bd.contacts(id) on delete set null,
  owner_id     uuid references people.employees(id) on delete set null,
  stage        text not null default 'after_handover' check (stage in ('after_sale', 'after_handover', 'after_golive', 'periodic')),
  how          text not null default 'phone' check (how in ('phone', 'email', 'meeting', 'form', 'other')),
  overall      int check (overall between 1 and 5),
  recommend    int check (recommend between 0 and 10),
  sales_score  int check (sales_score between 1 and 5),
  comments     text,
  follow_up    text,
  collected_on date not null default (now() at time zone 'Asia/Bangkok')::date,
  collected_by uuid not null references people.employees(id),
  created_at   timestamptz not null default now()
);
create index on bd.feedback (customer_id);

create trigger touch before update on bd.documents for each row execute function app.touch();
create trigger track after insert or update or delete on bd.documents for each row execute function audit.track();
create trigger track after insert or update or delete on bd.followups for each row execute function audit.track();
create trigger track after insert or update or delete on bd.feedback for each row execute function audit.track();

alter table bd.documents enable row level security;
alter table bd.followups enable row level security;
alter table bd.feedback enable row level security;
create policy read_documents on bd.documents for select to authenticated using (
  app.bd_sees(owner_id) or assigned_to = (select app.me()) or created_by = (select app.me())
  or ((select app.bd_role()) = 'implementation' and contract_id is not null));
create policy read_followups on bd.followups for select to authenticated using (
  (select app.bd_all()) or assigned_to = (select app.me()) or created_by = (select app.me())
  or exists (select 1 from people.employees e where e.id = assigned_to and e.supervisor_id = (select app.me())));
create policy read_feedback on bd.feedback for select to authenticated using (
  app.bd_sees(owner_id) or collected_by = (select app.me()) or (select app.bd_role()) = 'implementation');
grant select on bd.documents, bd.followups, bd.feedback to authenticated;

create view public.bd_documents with (security_invoker = true) as
  select d.*, c.code customer_code, c.name customer_name, l.ref lead_ref, k.ref contract_ref, app.person_name(d.assigned_to) assigned_name, app.person_name(d.owner_id) owner_name
  from bd.documents d join bd.customers c on c.id = d.customer_id left join bd.leads l on l.id = d.lead_id left join bd.contracts k on k.id = d.contract_id;
create view public.bd_followups with (security_invoker = true) as
  select f.*, c.name customer_name, l.ref lead_ref, k.ref contract_ref, d.title document_title, app.person_name(f.assigned_to) assigned_name, app.person_name(f.created_by) created_by_name
  from bd.followups f left join bd.customers c on c.id = f.customer_id left join bd.leads l on l.id = f.lead_id
  left join bd.contracts k on k.id = f.contract_id left join bd.documents d on d.id = f.document_id;
create view public.bd_feedback with (security_invoker = true) as
  select b.*, c.code customer_code, c.name customer_name, k.ref contract_ref, x.full_name contact_name, app.person_name(b.collected_by) collected_by_name, app.person_name(b.owner_id) owner_name
  from bd.feedback b join bd.customers c on c.id = b.customer_id left join bd.contracts k on k.id = b.contract_id left join bd.contacts x on x.id = b.contact_id;
grant select on public.bd_documents, public.bd_followups, public.bd_feedback to authenticated;

-- The owner of the related lead or contract, else the customer's owner
create or replace function app.bd_owner_of(p_customer uuid, p_lead uuid, p_contract uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select coalesce((select owner_id from bd.contracts where id = p_contract), (select owner_id from bd.leads where id = p_lead), (select owner_id from bd.customers where id = p_customer));
$$;

create or replace function public.bd_document_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); d bd.documents; did uuid := nullif(p->>'id', '')::uuid; cust uuid := (p->>'customer_id')::uuid;
  ld uuid := nullif(p->>'lead_id', '')::uuid; kt uuid := nullif(p->>'contract_id', '')::uuid;
begin
  if coalesce(trim(p->>'title'), '') = '' or coalesce(trim(p->>'doc_type'), '') = '' then raise exception 'Give the document a type and a name.'; end if;
  if kt is not null then select customer_id, lead_id into cust, ld from bd.contracts where id = kt; end if;
  if ld is not null and kt is null then select customer_id into cust from bd.leads where id = ld; end if;
  if not exists (select 1 from bd.customers where id = cust) then raise exception 'Choose the customer.'; end if;
  if p->>'file_path' is not null and nullif(p->>'file_path', '') is not null and did is not null and p->>'file_path' !~ ('^' || did::text || '/') then raise exception 'The file could not be used.'; end if;
  if did is null then
    if nullif(p->>'file_path', '') is not null then raise exception 'Save the document first, then attach the file.'; end if;
    insert into bd.documents (customer_id, lead_id, contract_id, owner_id, doc_type, title, direction, status, due_on, assigned_to, note, created_by)
    values (cust, ld, kt, app.bd_owner_of(cust, ld, kt), trim(p->>'doc_type'), trim(p->>'title'), coalesce(nullif(p->>'direction', ''), 'from_customer'),
      coalesce(nullif(p->>'status', ''), 'needed'), nullif(p->>'due_on', '')::date, coalesce(nullif(p->>'assigned_to', '')::uuid, me), nullif(trim(p->>'note'), ''), me)
    returning * into d;
  else
    select * into d from bd.documents where id = did for update;
    if d.id is null then raise exception 'Document not found.'; end if;
    if not (app.bd_all() or d.created_by = me or d.assigned_to = me or app.bd_can_edit(d.owner_id)) then raise exception 'You cannot change this document.'; end if;
    update bd.documents set doc_type = trim(p->>'doc_type'), title = trim(p->>'title'), direction = coalesce(nullif(p->>'direction', ''), direction),
      status = coalesce(nullif(p->>'status', ''), status), due_on = nullif(p->>'due_on', '')::date, assigned_to = coalesce(nullif(p->>'assigned_to', '')::uuid, assigned_to),
      note = nullif(trim(p->>'note'), ''), file_path = coalesce(nullif(p->>'file_path', ''), file_path) where id = did returning * into d;
  end if;
  return to_jsonb(d);
end $$;

create or replace function public.bd_followup_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(array['sales', 'salesadmin', 'head', 'implementation']); f bd.followups; fid uuid := nullif(p->>'id', '')::uuid;
  who uuid := coalesce(nullif(p->>'assigned_to', '')::uuid, me);
begin
  if coalesce(trim(p->>'title'), '') = '' then raise exception 'Say what to follow up.'; end if;
  if nullif(p->>'due_on', '') is null then raise exception 'Give a due date.'; end if;
  if who <> me and not (app.bd_all() or exists (select 1 from people.employees e where e.id = who and e.supervisor_id = me)) then
    raise exception 'You can give follow-ups only to yourself or your team.'; end if;
  if not exists (select 1 from people.access a where a.employee_id = who and a.platform = 'bizdev') and not app.has_access_for(who, 'admin') then
    raise exception 'Choose someone with Business Development access.'; end if;
  if fid is null then
    insert into bd.followups (customer_id, lead_id, contract_id, document_id, title, due_on, assigned_to, created_by)
    values (nullif(p->>'customer_id', '')::uuid, nullif(p->>'lead_id', '')::uuid, nullif(p->>'contract_id', '')::uuid, nullif(p->>'document_id', '')::uuid,
      trim(p->>'title'), (p->>'due_on')::date, who, me) returning * into f;
  else
    update bd.followups set title = trim(p->>'title'), due_on = (p->>'due_on')::date, assigned_to = who
     where id = fid and done_at is null and (created_by = me or assigned_to = me or app.bd_all()) returning * into f;
    if f.id is null then raise exception 'You cannot change this follow-up.'; end if;
  end if;
  return to_jsonb(f);
end $$;

create or replace function public.bd_followup_done(p_id uuid, p_note text, p_done boolean default true) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(array['sales', 'salesadmin', 'head', 'implementation']); f bd.followups;
begin
  update bd.followups set done_at = case when p_done then now() end, done_note = case when p_done then nullif(trim(p_note), '') end
   where id = p_id and (assigned_to = me or created_by = me or app.bd_all()) returning * into f;
  if f.id is null then raise exception 'You cannot change this follow-up.'; end if;
  return to_jsonb(f);
end $$;

create or replace function public.bd_feedback_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); b bd.feedback; cust uuid := (p->>'customer_id')::uuid; kt uuid := nullif(p->>'contract_id', '')::uuid;
begin
  if kt is not null then select customer_id into cust from bd.contracts where id = kt; end if;
  if not exists (select 1 from bd.customers where id = cust) then raise exception 'Choose the customer.'; end if;
  if nullif(p->>'overall', '') is null and nullif(p->>'recommend', '') is null and coalesce(trim(p->>'comments'), '') = '' then raise exception 'Record a score or what the customer said.'; end if;
  if nullif(p->>'collected_on', '')::date > (now() at time zone 'Asia/Bangkok')::date then raise exception 'The date is in the future.'; end if;
  insert into bd.feedback (customer_id, contract_id, contact_id, owner_id, stage, how, overall, recommend, sales_score, comments, follow_up, collected_on, collected_by)
  values (cust, kt, nullif(p->>'contact_id', '')::uuid, app.bd_owner_of(cust, null, kt), coalesce(nullif(p->>'stage', ''), 'after_handover'), coalesce(nullif(p->>'how', ''), 'phone'),
    nullif(p->>'overall', '')::int, nullif(p->>'recommend', '')::int, nullif(p->>'sales_score', '')::int, nullif(trim(p->>'comments'), ''), nullif(trim(p->>'follow_up'), ''),
    coalesce(nullif(p->>'collected_on', '')::date, (now() at time zone 'Asia/Bangkok')::date), me) returning * into b;
  return to_jsonb(b);
end $$;

revoke execute on function app.bd_owner_of(uuid, uuid, uuid) from public, anon;
grant execute on function app.bd_owner_of(uuid, uuid, uuid) to authenticated;
revoke execute on function public.bd_document_save(jsonb), public.bd_followup_save(jsonb), public.bd_followup_done(uuid, text, boolean), public.bd_feedback_save(jsonb) from public, anon;
grant execute on function public.bd_document_save(jsonb), public.bd_followup_save(jsonb), public.bd_followup_done(uuid, text, boolean), public.bd_feedback_save(jsonb) to authenticated;

do $do$
declare d text;
begin
  d := pg_get_functiondef('app.clear_groups()'::regprocedure);
  d := replace(d, $x$'Customers, contacts, leads, activities, quotations and contracts (signed files stay in storage)', 'ลูกค้า ผู้ติดต่อ โอกาสการขาย กิจกรรม ใบเสนอราคา และสัญญา (ไฟล์สัญญายังอยู่ในที่เก็บ)', ARRAY['bd.contracts'$x$,
    $x$'Customers, contacts, leads, activities, quotations, contracts, documents, follow-ups and feedback (files stay in storage)', 'ลูกค้า ผู้ติดต่อ โอกาสการขาย กิจกรรม ใบเสนอราคา สัญญา เอกสาร การติดตาม และความเห็นลูกค้า (ไฟล์ยังอยู่ในที่เก็บ)', ARRAY['bd.feedback', 'bd.followups', 'bd.documents', 'bd.contracts'$x$);
  d := replace(d, $x$'Customers, contacts, leads, activities, quotations and contracts (signed files stay in storage)', 'ลูกค้า ผู้ติดต่อ โอกาสการขาย กิจกรรม ใบเสนอราคา และสัญญา (ไฟล์สัญญายังอยู่ในที่เก็บ)', array['bd.contracts'$x$,
    $x$'Customers, contacts, leads, activities, quotations, contracts, documents, follow-ups and feedback (files stay in storage)', 'ลูกค้า ผู้ติดต่อ โอกาสการขาย กิจกรรม ใบเสนอราคา สัญญา เอกสาร การติดตาม และความเห็นลูกค้า (ไฟล์ยังอยู่ในที่เก็บ)', array['bd.feedback', 'bd.followups', 'bd.documents', 'bd.contracts'$x$);
  if position('bd.followups' in d) = 0 then raise exception 'clear_groups not changed'; end if;
  execute d;
  d := pg_get_functiondef('app.clear_order()'::regprocedure);
  d := replace(d, $x$'ops.floor_plans', 'bd.contracts'$x$, $x$'ops.floor_plans', 'bd.feedback', 'bd.followups', 'bd.documents', 'bd.contracts'$x$);
  if position('bd.followups' in d) = 0 then raise exception 'clear_order not changed'; end if;
  execute d;
end $do$;
