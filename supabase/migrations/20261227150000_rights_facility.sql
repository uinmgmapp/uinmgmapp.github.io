-- Rights per activity: Facility. Seeing Facility's lists stays with anyone who opens Facility.
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('facility', 'work.manage', 'Create, assign and cancel jobs', 'สร้าง มอบหมาย และยกเลิกงาน', 'Jobs and maintenance', 10),
  ('facility', 'work.verify', 'Check and close finished jobs', 'ตรวจและปิดงานที่เสร็จแล้ว', 'Jobs and maintenance', 11),
  ('facility', 'pm.edit', 'Set up PM plans and checklists, and create the jobs now', 'ตั้งค่าแผนบำรุงรักษาและรายการตรวจ และสร้างงานทันที', 'Jobs and maintenance', 12),
  ('facility', 'site.edit', 'Edit site details (equipment, contacts, landlord)', 'แก้ไขรายละเอียดสถานที่ (อุปกรณ์ ผู้ติดต่อ ผู้ให้เช่า)', 'Sites', 20),
  ('facility', 'floorplan.edit', 'Add floor plans and place pins on them', 'เพิ่มแผนผังชั้นและปักหมุด', 'Sites', 21),
  ('facility', 'visitor.desk', 'Check visitors in and out (reception)', 'ลงทะเบียนผู้มาติดต่อเข้าและออก (ต้อนรับ)', 'Visitors', 30),
  ('facility', 'visitor.any', 'Add, change and cancel visits for any host', 'เพิ่ม แก้ไข และยกเลิกการมาติดต่อของทุกคน', 'Visitors', 31),
  ('facility', 'key.edit', 'Add and edit keys', 'เพิ่มและแก้ไขกุญแจ', 'Keys', 40),
  ('facility', 'key.issue', 'Hand out keys and take them back', 'มอบและรับคืนกุญแจ', 'Keys', 41),
  ('facility', 'patrol.edit', 'Set up patrol routes and checkpoints', 'ตั้งค่าเส้นทางและจุดตรวจตรา', 'Patrols', 50),
  ('facility', 'stock.items', 'Add and edit stock items', 'เพิ่มและแก้ไขรายการสต็อก', 'Stock', 60),
  ('facility', 'stock.move', 'Receive, count and move stock', 'รับเข้า ตรวจนับ และโอนย้ายสต็อก', 'Stock', 61),
  ('facility', 'stock.issue', 'Hand out or turn down stock requests', 'จ่ายหรือปฏิเสธคำขอเบิก', 'Stock', 62),
  ('facility', 'stock.any', 'Ask for stock for anyone and cancel any request', 'ขอเบิกให้ทุกคนและยกเลิกคำขอใดก็ได้', 'Stock', 63),
  ('facility', 'archive.edit', 'Add archive boxes, lend them and take them back', 'เพิ่มกล่องเอกสาร ให้ยืม และรับคืน', 'Archive', 70),
  ('facility', 'archive.destroy_request', 'Ask to destroy archive boxes', 'ขอทำลายกล่องเอกสาร', 'Archive', 71),
  ('facility', 'archive.destroy_approve', 'Approve destroying archive boxes', 'อนุมัติการทำลายกล่องเอกสาร', 'Archive', 72),
  ('facility', 'archive.destroyed', 'Record archive boxes as destroyed', 'บันทึกว่าทำลายกล่องเอกสารแล้ว', 'Archive', 73),
  ('facility', 'purchase.check', 'Do the GA check on purchase requests', 'ตรวจสอบคำขอซื้อในฐานะธุรการ', 'Other platforms', 80),
  ('facility', 'intake.register', 'Register building equipment received from Procurement', 'ลงทะเบียนอุปกรณ์อาคารที่รับจากฝ่ายจัดซื้อ', 'Other platforms', 81)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;
select app.mig_role('facility.member', array['work.manage', 'work.verify', 'pm.edit', 'site.edit', 'floorplan.edit', 'visitor.desk', 'visitor.any', 'key.edit', 'key.issue',
  'patrol.edit', 'stock.items', 'stock.move', 'stock.issue', 'stock.any', 'archive.edit', 'archive.destroy_request', 'archive.destroy_approve', 'archive.destroyed',
  'purchase.check', 'intake.register']);

select app.mig_swap('public.admin_new_work(jsonb)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'work.manage')$n$);
select app.mig_swap('public.admin_cancel_work(uuid,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'work.manage')$n$);
select app.mig_swap('public.fac_assign_work(uuid,uuid)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'work.manage')$n$);
select app.mig_swap('public.fac_verify_work(uuid,boolean,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'work.verify')$n$);
select app.mig_swap('public.admin_save_plan(jsonb)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'pm.edit')$n$);
select app.mig_swap('public.admin_save_checklist(jsonb)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'pm.edit')$n$);
select app.mig_swap('public.admin_run_pm()', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'pm.edit')$n$);
select app.mig_swap('public.fac_site_save(jsonb)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'site.edit')$n$);
select app.mig_swap('public.plan_save(jsonb)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'floorplan.edit')$n$);
select app.mig_swap('public.plan_delete(uuid)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'floorplan.edit')$n$);
select app.mig_swap('public.pin_save(jsonb)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'floorplan.edit')$n$);
select app.mig_swap('public.pin_delete(uuid)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'floorplan.edit')$n$);
select app.mig_swap('public.key_save(jsonb)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'key.edit')$n$);
select app.mig_swap('public.key_issue(uuid,uuid,date,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'key.issue')$n$);
select app.mig_swap('public.key_return(uuid,boolean,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'key.issue')$n$);
select app.mig_swap('public.route_save(jsonb)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'patrol.edit')$n$);
select app.mig_swap('public.checkpoint_save(jsonb)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'patrol.edit')$n$);
select app.mig_swap('public.stock_item_save(jsonb)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'stock.items')$n$);
select app.mig_swap('public.stock_receive(uuid,uuid,integer,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'stock.move')$n$);
select app.mig_swap('public.stock_count(uuid,uuid,integer,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'stock.move')$n$);
select app.mig_swap('public.stock_transfer(uuid,uuid,uuid,integer,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'stock.move')$n$);
select app.mig_swap('public.stock_issue(uuid,jsonb,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'stock.issue')$n$);
select app.mig_swap('public.stock_reject(uuid,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'stock.issue')$n$);
select app.mig_swap('public.stock_request(jsonb)', $o$app.is_fac()$o$, $n$app.can('facility', 'stock.any')$n$);
select app.mig_swap('public.stock_request_cancel(uuid)', $o$app.is_fac()$o$, $n$app.can('facility', 'stock.any')$n$);
select app.mig_swap('public.box_save(jsonb)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'archive.edit')$n$);
select app.mig_swap('public.box_lend(uuid,uuid,date,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'archive.edit')$n$);
select app.mig_swap('public.box_return(uuid,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'archive.edit')$n$);
select app.mig_swap('public.box_destroy_request(uuid,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'archive.destroy_request')$n$);
select app.mig_swap('public.box_destroy_decide(uuid,boolean,text)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'archive.destroy_approve')$n$);
select app.mig_swap('public.box_destroyed(uuid,text,text,date)', $o$app.need_fac()$o$, $n$app.need_right_mfa('facility', 'archive.destroyed')$n$);
select app.mig_swap('public.visitor_check_in(uuid,text,boolean)', $o$if not app.is_fac() then$o$, $n$if not app.can('facility', 'visitor.desk') then$n$);
select app.mig_swap('public.visitor_check_out(uuid)', $o$if not app.is_fac() then$o$, $n$if not app.can('facility', 'visitor.desk') then$n$);
select app.mig_swap('public.visitor_save(jsonb)', $o$fac boolean := app.is_fac()$o$, $n$fac boolean := app.can('facility', 'visitor.any')$n$);
select app.mig_swap('public.visitor_cancel(uuid)', $o$app.is_fac()$o$, $n$app.can('facility', 'visitor.any')$n$);
select app.mig_swap('app.pc_can_decide(pc.approvals,uuid)', $o$(a.kind = 'facility' and app.is_fac())$o$, $n$(a.kind = 'facility' and app.can('facility', 'purchase.check'))$n$);
select app.mig_swap('app.pc_sees_req(uuid)', $o$(a.kind = 'facility' and app.is_fac())$o$, $n$(a.kind = 'facility' and app.can('facility', 'purchase.check'))$n$);
select app.mig_swap('public.pc_intake_done(uuid,uuid[])', $o$(i.team = 'facility' and app.is_fac())$o$, $n$(i.team = 'facility' and app.can('facility', 'intake.register'))$n$);

alter policy floor_plans_insert on storage.objects with check ((bucket_id = 'floor-plans'::text) AND ( SELECT app.can('facility', 'floorplan.edit')) AND ( SELECT app.aal2() AS aal2));
alter policy floor_plans_update on storage.objects using ((bucket_id = 'floor-plans'::text) AND ( SELECT app.can('facility', 'floorplan.edit')) AND ( SELECT app.aal2() AS aal2));
alter policy floor_plans_delete on storage.objects using ((bucket_id = 'floor-plans'::text) AND ( SELECT app.can('facility', 'floorplan.edit')) AND ( SELECT app.aal2() AS aal2));
select app.mig_ready('facility');
