-- Business Development: English and Thai for the printed quotation.
-- Thai versions of the quotation title, payment terms, delivery and terms; a Thai description for every line and catalog part;
-- Thai company name, address, payment terms and terms in Settings. The page prints in English, Thai or both.
alter table bd.quotes add column title_th text, add column payment_terms_th text, add column delivery_th text, add column terms_th text;
alter table bd.quote_lines add column description_th text, add column grp_th text;
alter table bd.catalog_parts add column description_th text;

drop view public.bd_quotes;
create view public.bd_quotes with (security_invoker = true) as
  select q.*, c.code customer_code, c.name customer_name, c.name_th customer_name_th, c.address customer_address, c.company_no customer_company_no,
    x.full_name contact_name, x.position contact_position, x.email contact_email, x.phone contact_phone, l.ref lead_ref, l.title lead_title,
    app.person_name(q.owner_id) owner_name, app.person_name(q.created_by) created_by_name, app.person_name(q.approved_by) approved_by_name,
    q.price_total - q.discount net_price, round((q.price_total - q.discount) * q.vat_pct / 100, 2) vat_amount,
    round((q.price_total - q.discount) * (1 + q.vat_pct / 100), 2) grand_total
  from bd.quotes q join bd.customers c on c.id = q.customer_id join bd.leads l on l.id = q.lead_id left join bd.contacts x on x.id = q.contact_id;
grant select on public.bd_quotes to authenticated;
create or replace view public.bd_quote_lines with (security_invoker = true) as select * from bd.quote_lines;
create or replace view public.bd_catalog_parts with (security_invoker = true) as select * from bd.catalog_parts;

create or replace function app.bd_quote_defaults() returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_build_object(
    'categories', jsonb_build_array(
      jsonb_build_object('key', 'product', 'en', 'Products and equipment', 'th', 'สินค้าและอุปกรณ์', 'unit', 'unit'),
      jsonb_build_object('key', 'software', 'en', 'Software and licences', 'th', 'ซอฟต์แวร์และไลเซนส์', 'unit', 'licence'),
      jsonb_build_object('key', 'labour', 'en', 'Labour', 'th', 'ค่าแรง', 'unit', 'man-day', 'rate', 8000),
      jsonb_build_object('key', 'subcontract', 'en', 'Subcontract', 'th', 'ผู้รับเหมาช่วง', 'unit', 'lot'),
      jsonb_build_object('key', 'travel', 'en', 'Travel and expenses', 'th', 'ค่าเดินทางและค่าใช้จ่าย', 'unit', 'trip'),
      jsonb_build_object('key', 'other', 'en', 'Other', 'th', 'อื่นๆ', 'unit', 'lot')),
    'overhead_pct', 10, 'target_margin_pct', 25, 'approve_below_margin_pct', 15, 'approve_above_amount', 1000000,
    'vat_pct', 7, 'valid_days', 30, 'payment_terms', '30 days after invoice', 'payment_terms_th', 'ชำระภายใน 30 วันนับจากวันที่ในใบแจ้งหนี้',
    'terms', '', 'terms_th', '', 'company_name', '', 'company_name_th', '', 'company_address', '', 'company_address_th', '',
    'company_tax_no', '', 'company_phone', '', 'print_lang', 'both');
$$;

create or replace function public.bd_quote_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); q bd.quotes; qid uuid := nullif(p->>'id', '')::uuid; ld bd.leads; s jsonb := public.bd_settings(); ln jsonb; i int := 0;
  cats text[];
begin
  select array_agg(c->>'key') into cats from jsonb_array_elements(s->'categories') c;
  if coalesce(trim(p->>'title'), '') = '' then raise exception 'Give the quotation a title.'; end if;
  if jsonb_typeof(p->'lines') <> 'array' or jsonb_array_length(p->'lines') = 0 then raise exception 'Add at least one cost line.'; end if;
  if qid is null then
    select * into ld from bd.leads where id = (p->>'lead_id')::uuid;
    if ld.id is null or not (app.bd_sees(ld.owner_id) or ld.created_by = me) then raise exception 'Choose a lead you can see.'; end if;
    if not app.bd_can_edit(ld.owner_id) then raise exception 'Only the lead''s owner, their manager or Sales Administration can quote on it.'; end if;
    insert into bd.quotes (lead_id, customer_id, contact_id, owner_id, title, title_th, valid_until, payment_terms, payment_terms_th, delivery, delivery_th, terms, terms_th,
      notes, discount, overhead_pct, vat_pct, created_by)
    values (ld.id, ld.customer_id, coalesce(nullif(p->>'contact_id', '')::uuid, ld.contact_id), ld.owner_id, trim(p->>'title'), nullif(trim(p->>'title_th'), ''),
      coalesce(nullif(p->>'valid_until', '')::date, (now() at time zone 'Asia/Bangkok')::date + (s->>'valid_days')::int),
      coalesce(nullif(trim(p->>'payment_terms'), ''), s->>'payment_terms'), coalesce(nullif(trim(p->>'payment_terms_th'), ''), nullif(s->>'payment_terms_th', '')),
      nullif(trim(p->>'delivery'), ''), nullif(trim(p->>'delivery_th'), ''),
      coalesce(nullif(trim(p->>'terms'), ''), nullif(s->>'terms', '')), coalesce(nullif(trim(p->>'terms_th'), ''), nullif(s->>'terms_th', '')),
      nullif(trim(p->>'notes'), ''), coalesce(nullif(p->>'discount', '')::numeric, 0), (s->>'overhead_pct')::numeric, (s->>'vat_pct')::numeric, me)
    returning * into q;
  else
    select * into q from bd.quotes where id = qid for update;
    if q.id is null then raise exception 'Quotation not found.'; end if;
    if q.status not in ('draft', 'rejected') then raise exception 'This quotation is no longer a draft. Make a new version to change it.'; end if;
    if not (q.created_by = me or app.bd_can_edit(q.owner_id)) then raise exception 'Only the person who made it, the lead''s owner or Sales Administration can change it.'; end if;
    update bd.quotes set title = trim(p->>'title'), title_th = nullif(trim(p->>'title_th'), ''), contact_id = nullif(p->>'contact_id', '')::uuid,
      valid_until = nullif(p->>'valid_until', '')::date, payment_terms = nullif(trim(p->>'payment_terms'), ''), payment_terms_th = nullif(trim(p->>'payment_terms_th'), ''),
      delivery = nullif(trim(p->>'delivery'), ''), delivery_th = nullif(trim(p->>'delivery_th'), ''), terms = nullif(trim(p->>'terms'), ''), terms_th = nullif(trim(p->>'terms_th'), ''),
      notes = nullif(trim(p->>'notes'), ''), discount = coalesce(nullif(p->>'discount', '')::numeric, 0), status = 'draft',
      approved_by = null, approved_at = null where id = qid returning * into q;
    delete from bd.quote_lines where quote_id = qid;
  end if;
  if q.contact_id is not null and not exists (select 1 from bd.contacts where id = q.contact_id and customer_id = q.customer_id) then raise exception 'Choose a contact at this customer.'; end if;
  for ln in select * from jsonb_array_elements(p->'lines') loop
    i := i + 1;
    if coalesce(trim(ln->>'description'), '') = '' then raise exception 'Line % needs a description.', i; end if;
    if not (ln->>'category' = any (cats)) then raise exception 'Line % has an unknown cost category.', i; end if;
    insert into bd.quote_lines (quote_id, sort, category, description, description_th, qty, unit, unit_cost, unit_price, supplier, show_on_quote, catalog_id, grp, grp_th)
    values (q.id, i, ln->>'category', trim(ln->>'description'), nullif(trim(ln->>'description_th'), ''), coalesce(nullif(ln->>'qty', '')::numeric, 1), nullif(trim(ln->>'unit'), ''),
      coalesce(nullif(ln->>'unit_cost', '')::numeric, 0), coalesce(nullif(ln->>'unit_price', '')::numeric, 0), nullif(trim(ln->>'supplier'), ''),
      coalesce((ln->>'show_on_quote')::boolean, true),
      (select c.id from bd.catalog c where c.id = nullif(ln->>'catalog_id', '')::uuid), nullif(trim(ln->>'grp'), ''), nullif(trim(ln->>'grp_th'), ''));
  end loop;
  perform app.bd_quote_totals(q.id);
  select * into q from bd.quotes where id = q.id;
  return to_jsonb(q);
end $$;

create or replace function public.bd_quote_revise(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(); q bd.quotes; n bd.quotes;
begin
  select * into q from bd.quotes where id = p_id for update;
  if q.id is null then raise exception 'Quotation not found.'; end if;
  if q.status in ('draft', 'superseded', 'accepted') then raise exception 'This quotation cannot get a new version.'; end if;
  if exists (select 1 from bd.quotes where ref = q.ref and version > q.version) then raise exception 'A newer version already exists.'; end if;
  if not (q.created_by = me or app.bd_can_edit(q.owner_id)) then raise exception 'Only the person who made it, the lead''s owner or Sales Administration can do this.'; end if;
  insert into bd.quotes (ref, version, lead_id, customer_id, contact_id, owner_id, title, title_th, valid_until, payment_terms, payment_terms_th, delivery, delivery_th,
    terms, terms_th, notes, discount, overhead_pct, vat_pct, created_by)
  values (q.ref, q.version + 1, q.lead_id, q.customer_id, q.contact_id, q.owner_id, q.title, q.title_th,
    (now() at time zone 'Asia/Bangkok')::date + (public.bd_settings()->>'valid_days')::int, q.payment_terms, q.payment_terms_th, q.delivery, q.delivery_th,
    q.terms, q.terms_th, q.notes, q.discount, q.overhead_pct, q.vat_pct, me)
  returning * into n;
  insert into bd.quote_lines (quote_id, sort, category, description, description_th, qty, unit, unit_cost, unit_price, supplier, show_on_quote, catalog_id, grp, grp_th)
    select n.id, sort, category, description, description_th, qty, unit, unit_cost, unit_price, supplier, show_on_quote, catalog_id, grp, grp_th from bd.quote_lines where quote_id = q.id;
  update bd.quotes set status = 'superseded' where id = q.id;
  perform app.bd_quote_totals(n.id);
  select * into n from bd.quotes where id = n.id;
  return to_jsonb(n);
end $$;

do $do$
declare d text := pg_get_functiondef('public.bd_catalog_save(jsonb)'::regprocedure);
begin
  d := replace(d, 'insert into bd.catalog_parts (item_id, sort, category, description, qty, unit, unit_cost, supplier)
    values (c.id, i, pt->>''category'', trim(pt->>''description''),', 'insert into bd.catalog_parts (item_id, sort, category, description, description_th, qty, unit, unit_cost, supplier)
    values (c.id, i, pt->>''category'', trim(pt->>''description''), nullif(trim(pt->>''description_th''), ''''),');
  if position('description_th' in d) = 0 then raise exception 'bd_catalog_save not changed'; end if;
  execute d;
end $do$;
