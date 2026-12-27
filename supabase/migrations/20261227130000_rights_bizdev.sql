-- Rights per activity: Business Development. Who sees what (all, own team, handed over) is a right too.
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('bizdev', 'see.all', 'See every customer, lead, quotation and contract', 'ดูลูกค้า โอกาสขาย ใบเสนอราคา และสัญญาทั้งหมด', 'What they see', 10),
  ('bizdev', 'see.team', 'See their own and their team''s leads, quotations and contracts', 'ดูโอกาสขาย ใบเสนอราคา และสัญญาของตนเองและทีม', 'What they see', 11),
  ('bizdev', 'see.handover', 'See contracts, documents and feedback handed over for delivery', 'ดูสัญญา เอกสาร และความเห็นที่ส่งมอบให้ดำเนินการ', 'What they see', 12),
  ('bizdev', 'customer.edit', 'Add and edit customers and contacts', 'เพิ่มและแก้ไขลูกค้าและผู้ติดต่อ', 'Customers and leads', 20),
  ('bizdev', 'lead.edit', 'Add leads, move them between stages and mark them lost', 'เพิ่มโอกาสขาย เปลี่ยนขั้น และบันทึกว่าไม่ได้งาน', 'Customers and leads', 21),
  ('bizdev', 'activity.edit', 'Log activities and follow-ups', 'บันทึกกิจกรรมและการติดตาม', 'Customers and leads', 22),
  ('bizdev', 'quote.edit', 'Write, revise and delete quotations', 'เขียน แก้ไข และลบใบเสนอราคา', 'Quotations', 30),
  ('bizdev', 'quote.submit', 'Send quotations for approval', 'ส่งใบเสนอราคาเพื่ออนุมัติ', 'Quotations', 31),
  ('bizdev', 'quote.approve', 'Approve or turn down quotations', 'อนุมัติหรือไม่อนุมัติใบเสนอราคา', 'Quotations', 32),
  ('bizdev', 'quote.mark', 'Mark quotations as sent, won or lost', 'บันทึกว่าใบเสนอราคาส่งแล้ว ได้งาน หรือไม่ได้งาน', 'Quotations', 33),
  ('bizdev', 'contract.edit', 'Add contracts, signed copies, documents and feedback, and end contracts', 'เพิ่มสัญญา ฉบับลงนาม เอกสาร ความเห็น และสิ้นสุดสัญญา', 'Contracts', 40),
  ('bizdev', 'contract.handover', 'Hand contracts over for delivery', 'ส่งมอบสัญญาเพื่อดำเนินการ', 'Contracts', 41),
  ('bizdev', 'contract.accept', 'Accept a contract handed to them', 'รับสัญญาที่ส่งมอบให้ตนเอง', 'Contracts', 42),
  ('bizdev', 'contract.accept_any', 'Accept a handover for someone else', 'รับการส่งมอบแทนผู้อื่น', 'Contracts', 43),
  ('bizdev', 'files.delete', 'Delete contract files', 'ลบไฟล์สัญญา', 'Contracts', 44),
  ('bizdev', 'catalog.edit', 'Edit the product and service catalog', 'แก้ไขแคตตาล็อกสินค้าและบริการ', 'Settings', 50),
  ('bizdev', 'settings', 'Change quotation defaults (company details, terms, numbering)', 'เปลี่ยนค่าเริ่มต้นของใบเสนอราคา', 'Settings', 51),
  ('bizdev', 'project.view', 'See project profiles in Project Management', 'ดูโปรไฟล์โครงการในบริหารโครงการ', 'Other platforms', 60),
  ('bizdev', 'project.start', 'Confirm a project has started in Project Management', 'ยืนยันการเริ่มโครงการในบริหารโครงการ', 'Other platforms', 61)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;
select app.mig_role('bizdev.head', array['see.all', 'customer.edit', 'lead.edit', 'activity.edit', 'quote.edit', 'quote.submit', 'quote.approve', 'quote.mark',
  'contract.edit', 'contract.handover', 'contract.accept', 'contract.accept_any', 'files.delete', 'catalog.edit', 'settings', 'project.view', 'project.start']);
select app.mig_role('bizdev.salesadmin', array['see.all', 'customer.edit', 'lead.edit', 'activity.edit', 'quote.edit', 'quote.submit', 'quote.mark',
  'contract.edit', 'contract.handover', 'files.delete', 'catalog.edit', 'project.view']);
select app.mig_role('bizdev.sales', array['see.team', 'customer.edit', 'lead.edit', 'activity.edit', 'quote.edit', 'quote.submit', 'quote.mark', 'contract.edit', 'contract.handover']);
select app.mig_role('bizdev.implementation', array['see.handover', 'activity.edit', 'contract.accept', 'project.view', 'project.start']);

create or replace function app.bd_role() returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_admin() then 'head'
    when (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'bizdev') is not null
      then (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'bizdev')
    when app.rights_ready('bizdev') and cardinality(app.rights_on('bizdev')) > 0 then 'custom' end;
$$;
create or replace function app.bd_all() returns boolean
language sql stable security definer set search_path = '' as $$ select app.can('bizdev', 'see.all'); $$;
create or replace function app.bd_sees(p_owner uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.bd_all() or (app.can('bizdev', 'see.team') and (p_owner = app.me()
    or exists (select 1 from people.employees e where e.id = p_owner and e.supervisor_id = app.me())));
$$;

select app.mig_swap('public.bd_customer_save(jsonb)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'customer.edit')$n$);
select app.mig_swap('public.bd_contact_save(jsonb)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'customer.edit')$n$);
select app.mig_swap('public.bd_lead_save(jsonb)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'lead.edit')$n$);
select app.mig_swap('public.bd_lead_stage(uuid,text,text)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'lead.edit')$n$);
select app.mig_swap('public.bd_lead_lost(uuid,text,text,text)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'lead.edit')$n$);
select app.mig_swap('public.bd_activity_save(jsonb)', $o$app.need_bd(array['sales', 'salesadmin', 'head', 'implementation'])$o$, $n$app.need_right('bizdev', 'activity.edit')$n$);
select app.mig_swap('public.bd_activity_delete(uuid)', $o$app.need_bd(array['sales', 'salesadmin', 'head', 'implementation'])$o$, $n$app.need_right('bizdev', 'activity.edit')$n$);
select app.mig_swap('public.bd_followup_save(jsonb)', $o$app.need_bd(array['sales', 'salesadmin', 'head', 'implementation'])$o$, $n$app.need_right('bizdev', 'activity.edit')$n$);
select app.mig_swap('public.bd_followup_done(uuid,text,boolean)', $o$app.need_bd(array['sales', 'salesadmin', 'head', 'implementation'])$o$, $n$app.need_right('bizdev', 'activity.edit')$n$);
select app.mig_swap('public.bd_quote_save(jsonb)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'quote.edit')$n$);
select app.mig_swap('public.bd_quote_revise(uuid)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'quote.edit')$n$);
select app.mig_swap('public.bd_quote_delete(uuid)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'quote.edit')$n$);
select app.mig_swap('public.bd_quote_submit(uuid)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'quote.submit')$n$);
select app.mig_swap('public.bd_quote_mark(uuid,text,text)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'quote.mark')$n$);
select app.mig_swap('public.bd_quote_decide(uuid,boolean,text)', $o$app.need_bd(array['head'])$o$, $n$app.need_right('bizdev', 'quote.approve')$n$);
select app.mig_swap('public.bd_contract_save(jsonb)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'contract.edit')$n$);
select app.mig_swap('public.bd_contract_sign(uuid,date,text)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'contract.edit')$n$);
select app.mig_swap('public.bd_contract_end(uuid,text,text)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'contract.edit')$n$);
select app.mig_swap('public.bd_document_save(jsonb)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'contract.edit')$n$);
select app.mig_swap('public.bd_feedback_save(jsonb)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'contract.edit')$n$);
select app.mig_swap('public.bd_contract_handover(uuid,uuid,text)', $o$app.need_bd()$o$, $n$app.need_right('bizdev', 'contract.handover')$n$);
select app.mig_swap('public.bd_contract_accept(uuid,text)', $o$app.need_bd(array['implementation', 'head'])$o$, $n$app.need_right('bizdev', 'contract.accept')$n$);
select app.mig_swap('public.bd_contract_accept(uuid,text)', $o$app.bd_role() <> 'head'$o$, $n$not app.can('bizdev', 'contract.accept_any')$n$);
select app.mig_swap('public.bd_catalog_save(jsonb)', $o$app.need_bd(array['salesadmin', 'head'])$o$, $n$app.need_right('bizdev', 'catalog.edit')$n$);
select app.mig_swap('public.bd_settings_save(jsonb)', $o$app.need_bd(array['head'])$o$, $n$app.need_right('bizdev', 'settings')$n$);
select app.mig_swap('public.pm_commence(uuid,date,text)', $o$coalesce(app.bd_role() in ('implementation', 'head'), false)$o$, $n$app.can('bizdev', 'project.start')$n$);
select app.mig_swap('app.pm_sees()', $o$coalesce(app.bd_role() in ('head', 'salesadmin', 'implementation'), false)$o$, $n$app.can('bizdev', 'project.view')$n$);

alter policy read_activities on bd.activities using (( SELECT app.bd_all() AS bd_all) OR (by_id = ( SELECT app.me() AS me)) OR ((lead_id IS NOT NULL) AND (EXISTS ( SELECT 1 FROM bd.leads l WHERE ((l.id = activities.lead_id) AND app.bd_sees(l.owner_id))))) OR ((lead_id IS NULL) AND ( SELECT app.can('bizdev', 'see.team')) AND (EXISTS ( SELECT 1 FROM people.employees e WHERE ((e.id = activities.by_id) AND (e.supervisor_id = ( SELECT app.me() AS me)))))));
alter policy read_contracts on bd.contracts using (app.bd_sees(owner_id) OR (created_by = ( SELECT app.me() AS me)) OR (( SELECT app.can('bizdev', 'see.handover')) AND (handover_at IS NOT NULL)));
alter policy read_documents on bd.documents using (app.bd_sees(owner_id) OR (assigned_to = ( SELECT app.me() AS me)) OR (created_by = ( SELECT app.me() AS me)) OR (( SELECT app.can('bizdev', 'see.handover')) AND (contract_id IS NOT NULL)));
alter policy read_feedback on bd.feedback using (app.bd_sees(owner_id) OR (collected_by = ( SELECT app.me() AS me)) OR ( SELECT app.can('bizdev', 'see.handover')));
alter policy bd_contracts_insert on storage.objects with check ((bucket_id = 'bd-contracts'::text) AND ( SELECT app.can('bizdev', 'contract.edit')));
alter policy bd_contracts_delete on storage.objects using ((bucket_id = 'bd-contracts'::text) AND ( SELECT app.can('bizdev', 'files.delete')));
select app.mig_swap('public.bd_people()', $o$(a.role is not null or app.has_access_for(e.id, 'admin'))$o$, $n$(a.role is not null or app.has_access_for(e.id, 'admin') or app.has_access_for(e.id, 'bizdev'))$n$);
select app.mig_ready('bizdev');
