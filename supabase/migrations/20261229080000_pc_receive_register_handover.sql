-- Goods receiving in three steps:
-- 1) the receiving team records goods received on the PO: IT for IT items, GA for furniture/building items and supplies,
--    Accounting (approver or delegate in settings) for anything;
-- 2) supplies go into Facility stock at once; equipment waits in "Equipment to register" until IT/GA registers it as assets;
-- 3) the requester confirms on the PR what was handed over to them. Supplies handed over leave stock as an issue to them.

alter table pc.req_lines add column if not exists handed_qty numeric not null default 0 check (handed_qty >= 0);
-- before today the requester confirmed arrival themselves, so what was received counts as handed over
update pc.req_lines rl set handed_qty = ol.received_qty from pc.order_lines ol
 where ol.id = rl.order_line_id and ol.received_qty > 0 and rl.handed_qty = 0;

create or replace function app.pc_is_acct()
returns boolean language sql stable security definer set search_path = '' as $$
  select app.me() is not null and app.me() in (
    (select nullif(s.data->>'acct_id', '')::uuid from pc.settings s where s.id = 1),
    (select nullif(s.data->>'acct_backup_id', '')::uuid from pc.settings s where s.id = 1));
$$;

-- who records goods received for a line of this category
create or replace function app.pc_can_receive(p_category text)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.me() is not null and (
       (p_category = 'it' and app.can('it', 'intake.register'))
    or (p_category in ('facility', 'stock') and app.can('facility', 'intake.register'))
    or app.pc_is_acct());
$$;

-- how much of a requisition line is ready to hand over: received, less equipment still waiting to be registered
create or replace function app.pc_line_ready(p_line uuid)
returns numeric language sql stable security definer set search_path = '' as $$
  select greatest(coalesce(ol.received_qty, 0)
    - coalesce((select sum(i.qty) from pc.asset_intake i where i.order_line_id = ol.id and i.status = 'waiting'), 0), 0)
  from pc.req_lines rl left join pc.order_lines ol on ol.id = rl.order_line_id where rl.id = p_line;
$$;

create or replace function app.pc_req_ready(p_req uuid)
returns integer language sql stable security definer set search_path = '' as $$
  select count(*)::int from pc.req_lines rl where rl.req_id = p_req and app.pc_line_ready(rl.id) > rl.handed_qty;
$$;

create or replace view public.pc_req_lines with (security_invoker = true) as
 SELECT l.id, l.req_id, l.line_no, l.description, l.category, l.stock_item_id, l.is_asset, l.qty, l.unit, l.est_price, l.order_line_id,
    r.ref AS req_ref, r.status AS req_status, r.employee_id, app.person_name(r.employee_id) AS employee_name, r.site_id, r.needed_by,
    i.code AS stock_code, ol.order_id, o.ref AS order_ref, o.status AS order_status,
    coalesce(ol.received_qty, 0) AS received_qty, app.pc_line_ready(l.id) AS ready_qty, l.handed_qty
   FROM pc.req_lines l
     JOIN pc.requisitions r ON r.id = l.req_id
     LEFT JOIN ops.stock_items i ON i.id = l.stock_item_id
     LEFT JOIN pc.order_lines ol ON ol.id = l.order_line_id
     LEFT JOIN pc.orders o ON o.id = ol.order_id;

create or replace view public.pc_requisitions with (security_invoker = true) as
 SELECT r.id, r.ref, r.employee_id, r.unit_id, r.site_id, r.needed_by, r.reason, r.supplier_hint, r.files, r.total, r.status, r.decided_at, r.note, r.created_at, r.updated_at,
    app.person_name(r.employee_id) AS employee_name, u.name AS unit_name, st.code AS site_code, st.name AS site_name,
    ((SELECT count(*) FROM pc.req_lines l WHERE l.req_id = r.id))::integer AS lines_n,
    (SELECT a.label FROM pc.approvals a WHERE a.req_id = r.id AND a.status = 'pending' ORDER BY a.step LIMIT 1) AS waiting_on,
    (EXISTS (SELECT 1 FROM pc.approvals a WHERE a.req_id = r.id AND app.pc_can_decide(a.*, r.employee_id))) AS can_decide,
    (EXISTS (SELECT 1 FROM pc.approvals a WHERE a.req_id = r.id AND a.self_approved)) AS self_approved,
    r.project_id,
    (app.pc_req_extras(r.id) -> 'project') AS project,
    coalesce(app.pc_req_extras(r.id) -> 'cost_centers', '[]'::jsonb) AS cost_centers,
    (case when r.status = 'ordered' then app.pc_req_ready(r.id) else 0 end) AS handover_n
   FROM pc.requisitions r
     LEFT JOIN people.units u ON u.id = r.unit_id
     LEFT JOIN ops.sites st ON st.id = r.site_id;

-- open orders with lines the caller can receive
create or replace function public.pc_to_receive()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(x order by x->>'deliver_by' nulls last, x->>'ref'), '[]'::jsonb) from (
    select jsonb_build_object('id', o.id, 'ref', o.ref, 'supplier_name', s.name, 'site_name', st.name, 'deliver_by', o.deliver_by, 'status', o.status,
      'lines', jsonb_agg(jsonb_build_object('id', l.id, 'description', l.description, 'qty', l.qty, 'received_qty', l.received_qty, 'unit', l.unit,
         'category', rl.category, 'is_asset', rl.is_asset, 'req_ref', r.ref, 'requester_name', app.person_name(r.employee_id)) order by l.line_no)) x
    from pc.orders o join pc.order_lines l on l.order_id = o.id join pc.req_lines rl on rl.id = l.req_line_id join pc.requisitions r on r.id = rl.req_id
      left join srm.suppliers s on s.id = o.supplier_id left join ops.sites st on st.id = o.site_id
    where o.status in ('issued', 'partly_received') and l.received_qty < l.qty and app.pc_can_receive(rl.category)
    group by o.id, s.name, st.name) q;
$$;
revoke all on function public.pc_to_receive() from public, anon;
grant execute on function public.pc_to_receive() to authenticated;

create or replace function public.pc_receive(p_order uuid, p_lines jsonb, p_on date, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); o pc.orders; g pc.receipts; ln jsonb; l pc.order_lines; rl pc.req_lines; rq pc.requisitions; q numeric; n int := 0;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  perform app.need_mfa();
  select * into o from pc.orders where id = p_order for update;
  if o.id is null then raise exception 'Order not found.'; end if;
  if o.status not in ('issued', 'partly_received') then raise exception 'Goods can be received on issued orders only.'; end if;
  if p_on is null or p_on > (now() at time zone 'Asia/Bangkok')::date then raise exception 'Give the date the goods arrived.'; end if;
  insert into pc.receipts (ref, order_id, received_by, received_on, note) values (app.pc_next('GR'), o.id, me, p_on, nullif(trim(p_note), '')) returning * into g;
  for ln in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    q := coalesce(nullif(ln->>'qty', '')::numeric, 0);
    continue when q <= 0;
    select * into l from pc.order_lines where id = (ln->>'id')::uuid and order_id = o.id for update;
    if l.id is null then raise exception 'Line not found on this order.'; end if;
    select * into rl from pc.req_lines where id = l.req_line_id;
    select * into rq from pc.requisitions where id = rl.req_id;
    if not app.pc_can_receive(rl.category) then
      raise exception '"%" is received by %.', l.description,
        case rl.category when 'it' then 'IT or Accounting' when 'facility' then 'GA or Accounting' when 'stock' then 'GA or Accounting' else 'Accounting' end using errcode = '42501';
    end if;
    if l.received_qty + q > l.qty then raise exception 'More than ordered for "%".', l.description; end if;
    update pc.order_lines set received_qty = received_qty + q where id = l.id;
    insert into pc.receipt_lines (receipt_id, order_line_id, qty) values (g.id, l.id, q);
    -- supplies go into Facility stock; they leave it again when the requester confirms the handover
    if rl.category = 'stock' and rl.stock_item_id is not null and coalesce(o.site_id, rq.site_id) is not null and q = trunc(q) then
      insert into ops.stock_moves (item_id, site_id, qty, kind, note, created_by)
      values (rl.stock_item_id, coalesce(o.site_id, rq.site_id), q::int, 'in', 'Goods receipt ' || g.ref || ' · ' || coalesce(o.ref, ''), me);
    end if;
    -- equipment waits for IT or GA to register it as assets before it can be handed over
    if rl.is_asset then
      insert into pc.asset_intake (order_line_id, receipt_id, team, description, qty, site_id, holder_id)
      values (l.id, g.id, rl.category, l.description, q, coalesce(o.site_id, rq.site_id), rq.employee_id);
    end if;
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'Enter how many of each item arrived.'; end if;
  update pc.orders set status = case when not exists (select 1 from pc.order_lines where order_id = o.id and received_qty < qty) then 'received' else 'partly_received' end
   where id = o.id;
  return to_jsonb(g);
end $$;

-- the requester confirms on the PR what they have been handed
create or replace function public.pc_handover_confirm(p_req uuid, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r pc.requisitions; rl pc.req_lines; ready numeric; give numeric; n int := 0; site uuid;
begin
  select * into r from pc.requisitions where id = p_req for update;
  if r.id is null then raise exception 'Requisition not found.'; end if;
  if r.employee_id is distinct from me then raise exception 'Only the person who asked can confirm they received it.' using errcode = '42501'; end if;
  if r.status <> 'ordered' then raise exception 'This requisition has nothing waiting to be handed over.'; end if;
  for rl in select * from pc.req_lines where req_id = r.id order by line_no for update loop
    ready := app.pc_line_ready(rl.id);
    give := ready - rl.handed_qty;
    continue when give <= 0;
    update pc.req_lines set handed_qty = ready where id = rl.id;
    if rl.category = 'stock' and rl.stock_item_id is not null and give = trunc(give) then
      select coalesce(o.site_id, r.site_id) into site from pc.order_lines ol join pc.orders o on o.id = ol.order_id where ol.id = rl.order_line_id;
      if site is not null then
        insert into ops.stock_moves (item_id, site_id, qty, kind, employee_id, note, created_by)
        values (rl.stock_item_id, site, -give::int, 'issue', r.employee_id, 'Handed over · ' || r.ref || coalesce(' · ' || nullif(trim(p_note), ''), ''), me);
      end if;
    end if;
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'Nothing is ready to hand over yet.'; end if;
  update pc.requisitions x set status = 'received', note = coalesce(nullif(trim(p_note), ''), x.note)
   where x.id = r.id and not exists (
     select 1 from pc.req_lines l left join pc.order_lines ol on ol.id = l.order_line_id
     where l.req_id = r.id and (ol.id is null or l.handed_qty < ol.qty));
  return (select to_jsonb(x) from pc.requisitions x where x.id = r.id);
end $$;
revoke all on function public.pc_handover_confirm(uuid, text) from public, anon;
grant execute on function public.pc_handover_confirm(uuid, text) to authenticated;

-- null-safe versions (applied live as pc_receive_null_safe): an empty delegate must not turn the check into NULL
create or replace function app.pc_is_acct()
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(app.me() is not null and exists (select 1 from pc.settings s where s.id = 1
    and app.me() in (nullif(s.data->>'acct_id', '')::uuid, nullif(s.data->>'acct_backup_id', '')::uuid)), false);
$$;

create or replace function app.pc_can_receive(p_category text)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(app.me() is not null and (
       (p_category = 'it' and app.can('it', 'intake.register'))
    or (p_category in ('facility', 'stock') and app.can('facility', 'intake.register'))
    or app.pc_is_acct()), false);
$$;

-- applied live as pc_handover_partly_ordered: a request with only some items on an order stays "approved";
-- handover_n in public.pc_requisitions counts for status in ('approved','ordered') and pc_handover_confirm accepts both.
select app.mig_swap('public.pc_handover_confirm(uuid,text)', $q$if r.status <> 'ordered' then$q$, $q$if r.status not in ('approved', 'ordered') then$q$);
