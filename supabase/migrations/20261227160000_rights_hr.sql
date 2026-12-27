-- Rights per activity: HR, with the call tree and Points. "See everyone's HR records" is what lets someone read HR's lists.
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('hr', 'people.view', 'See everyone''s HR records, leave and attendance', 'ดูข้อมูลบุคคล การลา และการลงเวลาของทุกคน', 'People', 10),
  ('hr', 'people.edit', 'Add and edit employees and their photos', 'เพิ่มและแก้ไขพนักงานและรูปถ่าย', 'People', 11),
  ('hr', 'people.invite', 'Send sign-in invitations', 'ส่งคำเชิญเข้าระบบ', 'People', 12),
  ('hr', 'people.leave', 'Record leavers and start offboarding', 'บันทึกผู้ลาออกและเริ่มขั้นตอนออกจากงาน', 'People', 13),
  ('hr', 'people.field', 'Give or remove Field app access', 'ให้หรือถอนสิทธิ์แอปภาคสนาม', 'People', 14),
  ('hr', 'phone.manage', 'Remove anyone''s phone and make activation codes', 'ลบโทรศัพท์ของทุกคนและสร้างรหัสเปิดใช้งาน', 'People', 15),
  ('hr', 'change.decide', 'Approve or turn down change requests', 'อนุมัติหรือไม่อนุมัติคำขอแก้ไขข้อมูล', 'People', 16),
  ('hr', 'people.manage', 'Act as anyone''s manager (approve leave, fix attendance)', 'ทำหน้าที่แทนหัวหน้าของทุกคน (อนุมัติลา แก้ไขการลงเวลา)', 'Leave and time', 20),
  ('hr', 'leave.setup', 'Set leave types, holidays and allowances', 'กำหนดประเภทการลา วันหยุด และสิทธิ์การลา', 'Leave and time', 21),
  ('hr', 'shift.edit', 'Set up shifts and give people shifts', 'ตั้งค่ากะและกำหนดกะให้พนักงาน', 'Leave and time', 22),
  ('hr', 'lifecycle.edit', 'Edit joining and leaving checklists', 'แก้ไขรายการตรวจการเข้าและออกจากงาน', 'Joining and leaving', 30),
  ('hr', 'lifecycle.run', 'Tick off joining and leaving tasks', 'ทำเครื่องหมายงานการเข้าและออกจากงาน', 'Joining and leaving', 31),
  ('hr', 'units.edit', 'Edit the organisation chart (units)', 'แก้ไขผังองค์กร (หน่วยงาน)', 'Organisation', 40),
  ('hr', 'sites.edit', 'Edit sites, gate codes and who works at each site', 'แก้ไขสถานที่ รหัสประตู และผู้ทำงานในแต่ละสถานที่', 'Organisation', 41),
  ('hr', 'bcp.admin', 'Set up the call tree (coordinators and leaders)', 'ตั้งค่าผังการติดต่อ (ผู้ประสานงานและหัวหน้า)', 'Call tree', 50),
  ('hr', 'points.view', 'See everyone''s points', 'ดูคะแนนของทุกคน', 'Points', 60),
  ('hr', 'points.adjust', 'Add or take away points by hand', 'เพิ่มหรือหักคะแนนเอง', 'Points', 61),
  ('hr', 'points.decide', 'Approve or turn down reward requests', 'อนุมัติหรือไม่อนุมัติการแลกรางวัล', 'Points', 62),
  ('hr', 'points.setup', 'Set rewards, unit budgets and points rules', 'กำหนดรางวัล งบประมาณหน่วยงาน และกฎคะแนน', 'Points', 63),
  ('hr', 'egrc.send', 'See what was sent to eGRC and send it all again', 'ดูสิ่งที่ส่งไป eGRC และส่งทั้งหมดอีกครั้ง', 'eGRC', 70),
  ('hr', 'settings', 'Change HR settings (probation length)', 'เปลี่ยนการตั้งค่าฝ่ายบุคคล (ระยะทดลองงาน)', 'Settings', 80)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;
select app.mig_role('hr.member', array['people.view', 'people.edit', 'people.invite', 'people.leave', 'people.field', 'phone.manage', 'change.decide', 'people.manage',
  'leave.setup', 'shift.edit', 'lifecycle.edit', 'lifecycle.run', 'units.edit', 'sites.edit', 'bcp.admin', 'points.view', 'points.adjust', 'points.decide', 'points.setup', 'egrc.send', 'settings']);

-- HR's own lists are read by whoever may see everyone's HR records
create or replace function app.is_hr() returns boolean
language sql stable security definer set search_path = '' as $$ select app.is_admin() or app.can('hr', 'people.view'); $$;
create or replace function app.manages(p_employee uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.can('hr', 'people.manage') or exists (select 1 from people.employees e where e.id = p_employee and e.supervisor_id = app.me() and e.supervisor_id is not null);
$$;

select app.mig_swap('public.hr_save_employee(jsonb)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'people.edit')$n$);
select app.mig_swap('public.hr_set_photo(uuid,text)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'people.edit')$n$);
select app.mig_swap('public.hr_mark_left(uuid)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'people.leave')$n$);
select app.mig_swap('public.hr_offboard(uuid,date)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'people.leave')$n$);
select app.mig_swap('public.hr_set_field_access(uuid,text)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'people.field')$n$);
select app.mig_swap('public.hr_decide_change(uuid,boolean,text)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'change.decide')$n$);
select app.mig_swap('public.hr_save_leave_type(jsonb)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'leave.setup')$n$);
select app.mig_swap('public.hr_save_holiday(date,text,text,boolean)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'leave.setup')$n$);
select app.mig_swap('public.hr_set_allowance(uuid,integer,text,numeric)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'leave.setup')$n$);
select app.mig_swap('public.hr_save_shift(jsonb)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'shift.edit')$n$);
select app.mig_swap('public.hr_set_shift(uuid,uuid)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'shift.edit')$n$);
select app.mig_swap('public.hr_save_template(jsonb)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'lifecycle.edit')$n$);
select app.mig_swap('public.hr_task_done(uuid,boolean,text)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'lifecycle.run')$n$);
select app.mig_swap('public.hr_save_unit(jsonb)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'units.edit')$n$);
select app.mig_swap('public.admin_save_site(jsonb)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'sites.edit')$n$);
select app.mig_swap('public.admin_new_gate_code(uuid)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'sites.edit')$n$);
select app.mig_swap('public.admin_set_site_member(uuid,uuid,boolean)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'sites.edit')$n$);
select app.mig_swap('public.bcp_coordinator_set(uuid,boolean)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'bcp.admin')$n$);
select app.mig_swap('public.bcp_leader_set(uuid,uuid,uuid)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'bcp.admin')$n$);
select app.mig_swap('public.pts_adjust(uuid,integer,text)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'points.adjust')$n$);
select app.mig_swap('public.pts_decide(uuid,boolean,text)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'points.decide')$n$);
select app.mig_swap('public.pts_reward_save(jsonb)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'points.setup')$n$);
select app.mig_swap('public.pts_budget_set(uuid,integer,integer)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'points.setup')$n$);
select app.mig_swap('public.pts_settings_save(jsonb)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'points.setup')$n$);
select app.mig_swap('public.admin_egrc_event_status()', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'egrc.send')$n$);
select app.mig_swap('public.admin_resend_to_egrc()', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'egrc.send')$n$);
select app.mig_swap('public.hr_settings_save(text,jsonb)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'settings')$n$);
select app.mig_swap('public.activation_code_new(uuid)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'phone.manage')$n$);
select app.mig_swap('public.phone_remove(text,uuid)', $o$app.need_hr()$o$, $n$app.need_right_mfa('hr', 'phone.manage')$n$);
select app.mig_swap('public.admin_egrc_sync_status()', $o$if not app.is_hr() then$o$, $n$if not app.can('hr', 'egrc.send') then$n$);
select app.mig_swap('public.admin_site_codes()', $o$if not app.is_hr() then$o$, $n$if not app.can('hr', 'sites.edit') then$n$);
select app.mig_swap('public.admin_site_members(uuid)', $o$if not app.is_hr() then$o$, $n$if not app.can('hr', 'sites.edit') then$n$);
select app.mig_swap('public.pts_admin()', $o$if not app.is_hr() then$o$, $n$if not app.can('hr', 'points.view') then$n$);
select app.mig_swap('public.pts_person(uuid)', $o$if not app.is_hr() then$o$, $n$if not app.can('hr', 'points.view') then$n$);
select app.mig_swap('public.bcp_admin()', $o$if not (app.is_hr() or app.bcp_coord()) then$o$, $n$if not (app.can('hr', 'bcp.admin') or app.bcp_coord()) then$n$);

alter policy staff_photos_insert on storage.objects with check ((bucket_id = 'staff-photos'::text) AND ( SELECT app.can('hr', 'people.edit')) AND ( SELECT app.aal2() AS aal2));
alter policy staff_photos_update on storage.objects using ((bucket_id = 'staff-photos'::text) AND ( SELECT app.can('hr', 'people.edit')) AND ( SELECT app.aal2() AS aal2));
alter policy staff_photos_delete on storage.objects using ((bucket_id = 'staff-photos'::text) AND ( SELECT app.can('hr', 'people.edit')) AND ( SELECT app.aal2() AS aal2));
select app.mig_ready('hr');
