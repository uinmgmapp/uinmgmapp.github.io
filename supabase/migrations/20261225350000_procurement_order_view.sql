-- A requester sees their own purchase orders (to confirm goods), but has no access to the supplier list itself.
-- The order view reads the supplier's name and address through a definer function instead of the suppliers table.
create or replace function app.srm_get(p uuid) returns srm.suppliers
language sql stable security definer set search_path = '' as $$
  select s.* from srm.suppliers s where s.id = p and app.me() is not null;
$$;
revoke all on function app.srm_get(uuid) from public, anon;
grant execute on function app.srm_get(uuid) to authenticated;

create or replace view public.pc_orders with (security_invoker = true) as
  select o.*, s.code supplier_code, s.name supplier_name, s.name_th supplier_name_th, s.address supplier_address, s.reg_no supplier_reg_no,
    s.email supplier_email, s.phone supplier_phone, app.srm_review_state(s) supplier_review, s.status supplier_status,
    st.code site_code, st.name site_name, st.address site_address, app.person_name(o.issued_by) issued_by_name, app.person_name(o.created_by) created_by_name,
    (select coalesce(sum(l.qty * l.unit_price), 0) from pc.order_lines l where l.order_id = o.id)::numeric(14, 2) subtotal,
    (select count(*) from pc.quotes q where q.order_id = o.id)::int quotes_n
  from pc.orders o cross join lateral app.srm_get(o.supplier_id) s left join ops.sites st on st.id = o.site_id;

-- IT and GA see received equipment to register without seeing the orders themselves.
create or replace function app.pc_intake_info(p_line uuid) returns table (order_ref text, supplier_name text)
language sql stable security definer set search_path = '' as $$
  select o.ref, s.name from pc.order_lines l join pc.orders o on o.id = l.order_id join srm.suppliers s on s.id = o.supplier_id
  where l.id = p_line and app.me() is not null;
$$;
revoke all on function app.pc_intake_info(uuid) from public, anon;
grant execute on function app.pc_intake_info(uuid) to authenticated;
create or replace view public.pc_asset_intake with (security_invoker = true) as
  select i.*, x.order_ref, x.supplier_name, st.name site_name, app.person_name(i.holder_id) holder_name, app.person_name(i.done_by) done_by_name
  from pc.asset_intake i left join lateral app.pc_intake_info(i.order_line_id) x on true
  left join ops.sites st on st.id = i.site_id;

-- The apps ask which role the signed-in person has (Suppliers also counts Accounting, IT and GA).
create or replace function public.srm_my_role() returns text language sql stable security definer set search_path = '' as $$ select app.srm_role(); $$;
create or replace function public.pc_my_role() returns text language sql stable security definer set search_path = '' as $$ select app.pc_role(); $$;
revoke all on function public.srm_my_role(), public.pc_my_role() from public, anon;
grant execute on function public.srm_my_role(), public.pc_my_role() to authenticated;
