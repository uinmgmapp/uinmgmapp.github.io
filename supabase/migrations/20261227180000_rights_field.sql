-- Rights per activity: Field app.
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('field', 'punch', 'Clock in and out', 'ลงเวลาเข้าและออก', 'Own work', 10),
  ('field', 'work.do', 'Start and complete jobs, add notes and photos', 'เริ่มและปิดงาน เพิ่มบันทึกและรูปถ่าย', 'Own work', 11),
  ('field', 'report', 'Report faults', 'แจ้งเหตุขัดข้อง', 'Own work', 12),
  ('field', 'patrol', 'Walk patrols and scan checkpoints', 'เดินตรวจตราและสแกนจุดตรวจ', 'Own work', 13),
  ('field', 'lead.assign', 'Assign jobs to people', 'มอบหมายงานให้บุคคล', 'Supervising', 20),
  ('field', 'lead.verify', 'Check finished jobs at their sites', 'ตรวจงานที่เสร็จในสถานที่ของตน', 'Supervising', 21),
  ('field', 'lead.incidents', 'See, acknowledge and close incidents at their sites', 'ดู รับทราบ และปิดเหตุการณ์ในสถานที่ของตน', 'Supervising', 22)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;
select app.mig_role('field.technician', array['punch', 'work.do', 'report', 'patrol']);
select app.mig_role('field.supervisor', array['punch', 'work.do', 'report', 'patrol', 'lead.assign', 'lead.verify', 'lead.incidents']);

create or replace function app.field_role() returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((select a.role from people.access a where a.employee_id = app.me() and a.platform = 'field'),
    case when app.rights_ready('field') and cardinality(app.rights_on('field')) > 0 then 'custom' end);
$$;
create or replace function app.is_field_lead() returns boolean
language sql stable security definer set search_path = '' as $$ select app.is_admin() or app.can('field', 'lead.assign') or app.can('field', 'lead.verify'); $$;

select app.mig_swap('public.start_work(uuid)', $o$app.need_field()$o$, $n$app.need_right('field', 'work.do')$n$);
select app.mig_swap('public.save_work(uuid,jsonb,text,text)', $o$app.need_field()$o$, $n$app.need_right('field', 'work.do')$n$);
select app.mig_swap('public.add_log(uuid,text,text,uuid,jsonb,timestamptz)', $o$app.need_field()$o$, $n$app.need_right('field', 'work.do')$n$);
select app.mig_swap('public.add_photo(uuid,text,uuid,timestamptz)', $o$app.need_field()$o$, $n$app.need_right('field', 'work.do')$n$);
select app.mig_swap('public.report_fault(uuid,text,text,uuid,uuid,text)', $o$app.need_field()$o$, $n$app.need_right('field', 'report')$n$);
select app.mig_swap('public.punch(uuid,text,timestamptz,uuid,double precision,double precision,double precision,text,boolean,text)', $o$not app.has_access('field')$o$, $n$not app.can('field', 'punch')$n$);
select app.mig_swap('public.patrol_scan(uuid,text,timestamptz,double precision,double precision,text)', $o$(app.has_access('field') or app.is_fac())$o$, $n$(app.can('field', 'patrol') or app.is_fac())$n$);
select app.mig_swap('public.assign_work(uuid,uuid)', $o$if not app.is_field_lead() then$o$, $n$if not app.can('field', 'lead.assign') then$n$);
select app.mig_swap('public.ack_incident(uuid)', $o$not app.is_field_lead() and$o$, $n$not app.can('field', 'lead.incidents') and$n$);
select app.mig_swap('public.close_incident(uuid,text)', $o$not app.is_field_lead() and$o$, $n$not app.can('field', 'lead.incidents') and$n$);
select app.mig_swap('public.verify_work(uuid,boolean,text)', $o$coalesce(app.field_role() = 'supervisor', false)$o$, $n$app.can('field', 'lead.verify')$n$);
select app.mig_swap('app.can_see_incident(ops.incidents)', $o$(app.field_role() = 'supervisor' and$o$, $n$(app.can('field', 'lead.incidents') and$n$);
select app.mig_ready('field');
