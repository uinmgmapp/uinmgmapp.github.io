-- Business Development: product and service catalog with a cost breakdown per item, picked into quotations.
-- Sales Administration and the BD head keep the catalog; everyone with Business Development access can pick from it.
-- An item's cost is the sum of its parts when it has parts, otherwise the cost typed on the item.
create sequence bd.catalog_no;

create table bd.catalog (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique default 'PS-' || lpad(nextval('bd.catalog_no')::text, 4, '0'),
  kind        text not null default 'product' check (kind in ('product', 'service')),
  name        text not null,
  name_th     text,
  category    text not null,
  unit        text,
  cost        numeric(14, 2) not null default 0 check (cost >= 0),
  list_price  numeric(14, 2) check (list_price >= 0),
  supplier    text,
  description text,
  active      boolean not null default true,
  created_by  uuid references people.employees(id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create unique index catalog_name_unique on bd.catalog (lower(trim(name)));

create table bd.catalog_parts (
  id          uuid primary key default gen_random_uuid(),
  item_id     uuid not null references bd.catalog(id) on delete cascade,
  sort        int not null default 0,
  category    text not null,
  description text not null,
  qty         numeric(14, 3) not null default 1 check (qty >= 0),
  unit        text,
  unit_cost   numeric(14, 2) not null default 0 check (unit_cost >= 0),
  supplier    text
);
create index on bd.catalog_parts (item_id, sort);

alter table bd.quote_lines add column catalog_id uuid references bd.catalog(id) on delete set null;
alter table bd.quote_lines add column grp text;

create trigger touch before update on bd.catalog for each row execute function app.touch();
create trigger track after insert or update or delete on bd.catalog for each row execute function audit.track();

alter table bd.catalog enable row level security;
alter table bd.catalog_parts enable row level security;
create policy read_catalog on bd.catalog for select to authenticated using ((select app.bd_role()) is not null);
create policy read_catalog_parts on bd.catalog_parts for select to authenticated using ((select app.bd_role()) is not null);
grant select on bd.catalog, bd.catalog_parts to authenticated;

create view public.bd_catalog with (security_invoker = true) as
  select c.*, (select count(*) from bd.catalog_parts p where p.item_id = c.id)::int parts,
    (select count(distinct l.quote_id) from bd.quote_lines l where l.catalog_id = c.id)::int used_in
  from bd.catalog c;
create view public.bd_catalog_parts with (security_invoker = true) as select * from bd.catalog_parts;
grant select on public.bd_catalog, public.bd_catalog_parts to authenticated;

-- the quotation lines view needs the new columns
create or replace view public.bd_quote_lines with (security_invoker = true) as select * from bd.quote_lines;

create or replace function public.bd_catalog_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_bd(array['salesadmin', 'head']); c bd.catalog; cid uuid := nullif(p->>'id', '')::uuid; cats text[]; pt jsonb; i int := 0; dup text;
begin
  select array_agg(x->>'key') into cats from jsonb_array_elements(public.bd_settings()->'categories') x;
  if coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the item a name.'; end if;
  if not (p->>'category' = any (cats)) then raise exception 'Choose a cost type.'; end if;
  select code into dup from bd.catalog where lower(trim(name)) = lower(trim(p->>'name')) and id is distinct from cid;
  if dup is not null then raise exception 'This item is already in the catalog: %.', dup; end if;
  if cid is null then
    insert into bd.catalog (kind, name, name_th, category, unit, cost, list_price, supplier, description, active, created_by)
    values (coalesce(nullif(p->>'kind', ''), 'product'), trim(p->>'name'), nullif(trim(p->>'name_th'), ''), p->>'category', nullif(trim(p->>'unit'), ''),
      coalesce(nullif(p->>'cost', '')::numeric, 0), nullif(p->>'list_price', '')::numeric, nullif(trim(p->>'supplier'), ''), nullif(trim(p->>'description'), ''),
      coalesce((p->>'active')::boolean, true), me) returning * into c;
  else
    update bd.catalog set kind = coalesce(nullif(p->>'kind', ''), kind), name = trim(p->>'name'), name_th = nullif(trim(p->>'name_th'), ''), category = p->>'category',
      unit = nullif(trim(p->>'unit'), ''), cost = coalesce(nullif(p->>'cost', '')::numeric, 0), list_price = nullif(p->>'list_price', '')::numeric,
      supplier = nullif(trim(p->>'supplier'), ''), description = nullif(trim(p->>'description'), ''), active = coalesce((p->>'active')::boolean, true)
    where id = cid returning * into c;
    if c.id is null then raise exception 'Item not found.'; end if;
    delete from bd.catalog_parts where item_id = cid;
  end if;
  for pt in select * from jsonb_array_elements(coalesce(p->'parts', '[]'::jsonb)) loop
    i := i + 1;
    if coalesce(trim(pt->>'description'), '') = '' then raise exception 'Part % needs a description.', i; end if;
    if not (pt->>'category' = any (cats)) then raise exception 'Part % has an unknown cost type.', i; end if;
    insert into bd.catalog_parts (item_id, sort, category, description, qty, unit, unit_cost, supplier)
    values (c.id, i, pt->>'category', trim(pt->>'description'), coalesce(nullif(pt->>'qty', '')::numeric, 1), nullif(trim(pt->>'unit'), ''),
      coalesce(nullif(pt->>'unit_cost', '')::numeric, 0), nullif(trim(pt->>'supplier'), ''));
  end loop;
  if i > 0 then
    update bd.catalog set cost = (select coalesce(sum(qty * unit_cost), 0) from bd.catalog_parts where item_id = c.id) where id = c.id returning * into c;
  end if;
  return to_jsonb(c);
end $$;

revoke execute on function public.bd_catalog_save(jsonb) from public, anon;
grant execute on function public.bd_catalog_save(jsonb) to authenticated;

-- quotation lines keep which catalog item and group they came from
do $do$
declare d text := pg_get_functiondef('public.bd_quote_save(jsonb)'::regprocedure);
begin
  d := replace(d, 'insert into bd.quote_lines (quote_id, sort, category, description, qty, unit, unit_cost, unit_price, supplier, show_on_quote)
    values (q.id, i,', 'insert into bd.quote_lines (quote_id, sort, category, description, qty, unit, unit_cost, unit_price, supplier, show_on_quote, catalog_id, grp)
    values (q.id, i,');
  d := replace(d, $x$      coalesce((ln->>'show_on_quote')::boolean, true));$x$, $x$      coalesce((ln->>'show_on_quote')::boolean, true),
      (select c.id from bd.catalog c where c.id = nullif(ln->>'catalog_id', '')::uuid), nullif(trim(ln->>'grp'), ''));$x$);
  if position('catalog_id, grp' in d) = 0 or position('nullif(trim(ln->>''grp'')' in d) = 0 then raise exception 'bd_quote_save not changed'; end if;
  execute d;
  d := pg_get_functiondef('public.bd_quote_revise(uuid)'::regprocedure);
  d := replace(d, 'insert into bd.quote_lines (quote_id, sort, category, description, qty, unit, unit_cost, unit_price, supplier, show_on_quote)
    select n.id, sort, category, description, qty, unit, unit_cost, unit_price, supplier, show_on_quote from', 'insert into bd.quote_lines (quote_id, sort, category, description, qty, unit, unit_cost, unit_price, supplier, show_on_quote, catalog_id, grp)
    select n.id, sort, category, description, qty, unit, unit_cost, unit_price, supplier, show_on_quote, catalog_id, grp from');
  if position('catalog_id, grp from' in d) = 0 then raise exception 'bd_quote_revise not changed'; end if;
  execute d;
  -- Clear data: the catalog is master data of its own
  d := pg_get_functiondef('app.clear_groups()'::regprocedure);
  d := replace(d, $x$  ('stock_items', 'Master data'$x$, $x$  ('bd_catalog', 'Master data', 'Product and service catalog with cost breakdowns', 'แคตตาล็อกสินค้าและบริการพร้อมโครงสร้างต้นทุน', ARRAY['bd.catalog_parts', 'bd.catalog'], '{}', true, 21),
  ('stock_items', 'Master data'$x$);
  if position('bd_catalog' in d) = 0 then raise exception 'clear_groups not changed'; end if;
  execute d;
  d := pg_get_functiondef('app.clear_order()'::regprocedure);
  d := replace(d, $x$'bd.contacts', 'bd.customers',$x$, $x$'bd.contacts', 'bd.customers', 'bd.catalog_parts', 'bd.catalog',$x$);
  if position('bd.catalog_parts' in d) = 0 then raise exception 'clear_order not changed'; end if;
  execute d;
  d := pg_get_functiondef('public.admin_clear_data(text[],text)'::regprocedure);
  d := replace(d, $x$perform setval('bd.quote_no', 1, false); end if;$x$, $x$perform setval('bd.quote_no', 1, false); end if;
  if not exists (select 1 from bd.catalog) then perform setval('bd.catalog_no', 1, false); end if;$x$);
  if position('bd.catalog_no' in d) = 0 then raise exception 'admin_clear_data not changed'; end if;
  execute d;
end $do$;
