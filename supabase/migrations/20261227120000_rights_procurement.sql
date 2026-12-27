-- Rights per activity: Procurement. Supervisors and the approval ladder still approve through their step, as today.
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('procurement', 'view', 'See every purchase request and order', 'ดูคำขอซื้อและใบสั่งซื้อทั้งหมด', 'Requests', 10),
  ('procurement', 'req.cancel', 'Cancel anyone''s purchase request', 'ยกเลิกคำขอซื้อของทุกคน', 'Requests', 11),
  ('procurement', 'approve.unassigned', 'Approve steps that have no approver set', 'อนุมัติขั้นที่ยังไม่มีผู้อนุมัติ', 'Requests', 12),
  ('procurement', 'quote.edit', 'Add and remove supplier quotes', 'เพิ่มและลบใบเสนอราคาของผู้ขาย', 'Orders', 20),
  ('procurement', 'order.edit', 'Create and edit purchase orders', 'สร้างและแก้ไขใบสั่งซื้อ', 'Orders', 21),
  ('procurement', 'order.issue', 'Issue purchase orders to suppliers', 'ออกใบสั่งซื้อให้ผู้ขาย', 'Orders', 22),
  ('procurement', 'order.cancel', 'Cancel purchase orders and delete drafts', 'ยกเลิกใบสั่งซื้อและลบฉบับร่าง', 'Orders', 23),
  ('procurement', 'settings', 'Change procurement settings and the approval ladder', 'เปลี่ยนการตั้งค่าจัดซื้อและลำดับการอนุมัติ', 'Settings', 30)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;
select app.mig_role('procurement.admin', array['view', 'req.cancel', 'approve.unassigned', 'quote.edit', 'order.edit', 'order.issue', 'order.cancel', 'settings']);
select app.mig_role('procurement.accounting', array['view', 'req.cancel', 'quote.edit', 'order.edit', 'order.issue', 'order.cancel']);
select app.mig_role('procurement.viewer', array['view']);

create or replace function app.pc_role() returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_admin() then 'admin'
    when (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'procurement') is not null
      then (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'procurement')
    when app.rights_ready('procurement') and cardinality(app.rights_on('procurement')) > 0 then 'custom' end;
$$;

select app.mig_swap('public.pc_quote_add(jsonb)', $o$app.need_pc()$o$, $n$app.need_right_mfa('procurement', 'quote.edit')$n$);
select app.mig_swap('public.pc_quote_remove(uuid)', $o$app.need_pc()$o$, $n$app.need_right_mfa('procurement', 'quote.edit')$n$);
select app.mig_swap('public.pc_order_create(jsonb)', $o$app.need_pc()$o$, $n$app.need_right_mfa('procurement', 'order.edit')$n$);
select app.mig_swap('public.pc_order_save(jsonb)', $o$app.need_pc()$o$, $n$app.need_right_mfa('procurement', 'order.edit')$n$);
select app.mig_swap('public.pc_order_line_remove(uuid)', $o$app.need_pc()$o$, $n$app.need_right_mfa('procurement', 'order.edit')$n$);
select app.mig_swap('public.pc_order_issue(uuid)', $o$app.need_pc()$o$, $n$app.need_right_mfa('procurement', 'order.issue')$n$);
select app.mig_swap('public.pc_order_cancel(uuid,text)', $o$app.need_pc()$o$, $n$app.need_right_mfa('procurement', 'order.cancel')$n$);
select app.mig_swap('public.pc_settings_save(jsonb)', $o$app.need_pc(array['admin'])$o$, $n$app.need_right_mfa('procurement', 'settings')$n$);
select app.mig_swap('public.pc_requisition_cancel(uuid,text)', $o$coalesce(app.pc_role(), '') not in ('admin', 'accounting')$o$, $n$not app.can('procurement', 'req.cancel')$n$);
select app.mig_swap('app.pc_can_decide(pc.approvals,uuid)', $o$app.pc_role() = 'admin' and$o$, $n$app.can('procurement', 'approve.unassigned') and$n$);

-- order files: whoever may edit orders
alter policy pc_files_insert on storage.objects with check ((bucket_id = 'pc-files'::text) AND ((((storage.foldername(name))[1] = 'po'::text) AND (( SELECT app.can('procurement', 'order.edit')))) OR (((storage.foldername(name))[1] = 'req'::text) AND (( SELECT app.me() AS me) IS NOT NULL) AND ((storage.foldername(name))[2] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'::text) AND (NOT (EXISTS ( SELECT 1 FROM pc.requisitions r WHERE ((r.id)::text = (storage.foldername(objects.name))[2])))))));

create or replace function public.pc_my_rights() returns text[]
language sql stable security definer set search_path = '' as $$ select app.rights_on('procurement'); $$;
revoke all on function public.pc_my_rights() from public, anon;
grant execute on function public.pc_my_rights() to authenticated;
select app.mig_ready('procurement');
