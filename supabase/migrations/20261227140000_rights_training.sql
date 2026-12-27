-- Rights per activity: Training.
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('training', 'course.edit', 'Create, edit and retire courses and learning paths', 'สร้าง แก้ไข และเลิกใช้หลักสูตรและเส้นทางการเรียน', 'Courses', 10),
  ('training', 'lesson.edit', 'Write lessons and quiz questions', 'เขียนบทเรียนและคำถามแบบทดสอบ', 'Courses', 11),
  ('training', 'resource.edit', 'Add learning resources and materials', 'เพิ่มแหล่งเรียนรู้และเอกสารประกอบ', 'Courses', 12),
  ('training', 'rule.edit', 'Set training rules (who must take what, and how often)', 'กำหนดกฎการอบรม (ใครต้องเรียนอะไร บ่อยแค่ไหน)', 'Courses', 13),
  ('training', 'assign', 'Assign courses to people', 'มอบหมายหลักสูตรให้บุคคล', 'People', 20),
  ('training', 'record', 'Record training results by hand', 'บันทึกผลการอบรมเอง', 'People', 21),
  ('training', 'session.run', 'Plan and run classes: invite, check-in codes, attendance and results', 'จัดและดำเนินการอบรม: เชิญ รหัสเช็กอิน การเข้าเรียน และผล', 'Classes', 30),
  ('training', 'licence.check', 'Check licences and certificates people upload', 'ตรวจใบอนุญาตและใบรับรองที่ส่งมา', 'Licences', 40),
  ('training', 'licence.edit', 'Add or change anyone''s licences and certificates', 'เพิ่มหรือแก้ไขใบอนุญาตและใบรับรองของทุกคน', 'Licences', 41),
  ('training', 'licence.remove', 'Remove anyone''s licences and certificates', 'ลบใบอนุญาตและใบรับรองของทุกคน', 'Licences', 42),
  ('training', 'awareness.send', 'Send awareness training results to eGRC', 'ส่งผลการอบรมความตระหนักไป eGRC', 'eGRC', 50),
  ('training', 'settings', 'Change training settings', 'เปลี่ยนการตั้งค่าการอบรม', 'Settings', 60)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;
select app.mig_role('training.admin', array['course.edit', 'lesson.edit', 'resource.edit', 'rule.edit', 'assign', 'record', 'session.run', 'licence.check', 'licence.edit', 'licence.remove', 'awareness.send', 'settings']);
select app.mig_role('training.trainer', array['assign', 'record', 'session.run', 'licence.check', 'licence.edit']);

create or replace function app.trn_role() returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_admin() then 'admin'
    when (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'training') is not null
      then (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'training')
    when app.rights_ready('training') and cardinality(app.rights_on('training')) > 0 then 'custom' end;
$$;

select app.mig_swap('public.trn_course_save(jsonb)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'course.edit')$n$);
select app.mig_swap('public.trn_path_save(jsonb)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'course.edit')$n$);
select app.mig_swap('public.trn_set_status(uuid,text,text)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'course.edit')$n$);
select app.mig_swap('public.trn_lesson_save(jsonb)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'lesson.edit')$n$);
select app.mig_swap('public.trn_lesson_delete(uuid)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'lesson.edit')$n$);
select app.mig_swap('public.trn_question_save(jsonb)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'lesson.edit')$n$);
select app.mig_swap('public.trn_question_delete(uuid)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'lesson.edit')$n$);
select app.mig_swap('public.trn_resource_save(jsonb)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'resource.edit')$n$);
select app.mig_swap('public.trn_rule_save(jsonb)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'rule.edit')$n$);
select app.mig_swap('public.trn_awareness_send(uuid,integer)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'awareness.send')$n$);
select app.mig_swap('public.trn_settings_save(jsonb)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'settings')$n$);
select app.mig_swap('public.trn_assign(uuid,uuid[],date,text)', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'assign')$n$);
select app.mig_swap('public.trn_record(uuid[],date,text,integer,text)', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'record')$n$);
select app.mig_swap('public.trn_licence_check(uuid,boolean,text)', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'licence.check')$n$);
select app.mig_swap('public.trn_session_save(jsonb)', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'session.run')$n$);
select app.mig_swap('public.trn_session_invite(uuid,uuid[])', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'session.run')$n$);
select app.mig_swap('public.trn_session_uninvite(uuid,uuid)', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'session.run')$n$);
select app.mig_swap('public.trn_session_qr(uuid)', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'session.run')$n$);
select app.mig_swap('public.trn_session_codes(uuid)', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'session.run')$n$);
select app.mig_swap('public.trn_session_mark(uuid,uuid,boolean)', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'session.run')$n$);
select app.mig_swap('public.trn_session_close(uuid,jsonb)', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'session.run')$n$);
select app.mig_swap('public.trn_session_cancel(uuid,text)', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'session.run')$n$);
select app.mig_swap('public.trn_delete(jsonb)', $o$app.need_trn(array['admin', 'trainer'])$o$, $n$app.need_right_mfa('training', 'session.run')$n$);
select app.mig_swap('public.trn_delete(jsonb)', $o$app.need_trn()$o$, $n$app.need_right_mfa('training', 'course.edit')$n$);
select app.mig_swap('public.trn_licence_save(jsonb)', $o$coalesce(app.trn_role() in ('admin', 'trainer'), false)$o$, $n$app.can('training', 'licence.edit')$n$);
select app.mig_swap('public.trn_licence_remove(uuid,text)', $o$coalesce(app.trn_role() = 'admin', false)$o$, $n$app.can('training', 'licence.remove')$n$);

alter policy read_questions on trn.questions using (( SELECT app.can('training', 'lesson.edit')));
alter policy trn_lic_insert on storage.objects with check ((bucket_id = 'trn-licences'::text) AND (((storage.foldername(name))[1] = (( SELECT app.me() AS me))::text) OR ( SELECT app.can('training', 'licence.edit'))));
alter policy trn_mat_insert on storage.objects with check ((bucket_id = 'trn-materials'::text) AND ( SELECT app.can('training', 'resource.edit')));
alter policy trn_lesson_insert on storage.objects with check ((bucket_id = 'trn-lessons'::text) AND ( SELECT app.can('training', 'lesson.edit')) AND (COALESCE(( SELECT (auth.jwt() ->> 'aal'::text)), ''::text) = 'aal2'::text));
select app.mig_ready('training');

-- (applied as rights_training_assignments) waiving and cancelling assigned training is its own right
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('training', 'assignment.manage', 'Waive, cancel or reopen someone''s assigned training', 'ยกเว้น ยกเลิก หรือเปิดการอบรมที่มอบหมายอีกครั้ง', 'People', 22)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;
update app.rights set label = 'Create, edit, retire and delete courses, paths and records', label_th = 'สร้าง แก้ไข เลิกใช้ และลบหลักสูตร เส้นทาง และบันทึก' where platform = 'training' and key = 'course.edit';
select app.mig_role('training.admin', array['course.edit', 'lesson.edit', 'resource.edit', 'rule.edit', 'assign', 'record', 'assignment.manage', 'session.run', 'licence.check', 'licence.edit', 'licence.remove', 'awareness.send', 'settings']);
select app.mig_swap('public.trn_set_status(uuid,text,text)', $o$app.need_right_mfa('training', 'course.edit')$o$, $n$app.need_right_mfa('training', 'assignment.manage')$n$);
