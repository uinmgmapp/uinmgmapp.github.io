-- Rights per activity: Project Management. Department reviewers keep reviewing through their department, as today.
create or replace function app.need_right_mfa(p text, r text) returns uuid
language plpgsql stable security definer set search_path = '' as $$
begin perform app.need_right(p, r); perform app.need_mfa(); return app.me(); end $$;

insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('projects', 'view', 'See every project profile and its reviews', 'ดูโปรไฟล์โครงการและผลการทบทวนทั้งหมด', 'Projects', 10),
  ('projects', 'project.edit', 'Create and edit project profiles', 'สร้างและแก้ไขโปรไฟล์โครงการ', 'Projects', 11),
  ('projects', 'security.edit', 'Answer the security questions', 'ตอบคำถามด้านความปลอดภัย', 'Projects', 12),
  ('projects', 'request.submit', 'Send projects to the departments for review', 'ส่งโครงการให้แผนกทบทวน', 'Reviews', 20),
  ('projects', 'request.manage', 'Send again or withdraw review requests', 'ส่งอีกครั้งหรือถอนคำขอทบทวน', 'Reviews', 21),
  ('projects', 'comment.any', 'Comment for any department', 'แสดงความเห็นแทนแผนกใดก็ได้', 'Reviews', 22),
  ('projects', 'risk.set', 'Change the risk level without being in Governance and Compliance', 'เปลี่ยนระดับความเสี่ยงโดยไม่ต้องอยู่ในฝ่ายกำกับดูแล', 'Reviews', 23),
  ('projects', 'commence', 'Confirm that a project has started', 'ยืนยันว่าโครงการเริ่มแล้ว', 'Start', 30),
  ('projects', 'settings', 'Set up departments, reviewers and review questions', 'ตั้งค่าแผนก ผู้ทบทวน และคำถามทบทวน', 'Settings', 40)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;
select app.mig_role('projects.admin', array['view', 'project.edit', 'security.edit', 'request.submit', 'request.manage', 'comment.any', 'risk.set', 'commence', 'settings']);
select app.mig_role('projects.salesadmin', array['view', 'project.edit', 'security.edit', 'request.submit', 'request.manage', 'commence']);
select app.mig_role('projects.member', array['view']);

create or replace function app.pm_role() returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_admin() then 'admin'
    when (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'projects') is not null
      then (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'projects')
    when app.rights_ready('projects') and cardinality(app.rights_on('projects')) > 0 then 'custom' end;
$$;

select app.mig_swap('public.pm_project_save(jsonb)', $o$app.need_pm()$o$, $n$app.need_right_mfa('projects', 'project.edit')$n$);
select app.mig_swap('public.pm_security_save(uuid,jsonb)', $o$app.need_pm()$o$, $n$app.need_right_mfa('projects', 'security.edit')$n$);
select app.mig_swap('public.pm_request_submit(uuid,text,text)', $o$app.need_pm()$o$, $n$app.need_right_mfa('projects', 'request.submit')$n$);
select app.mig_swap('public.pm_request_resubmit(uuid,text)', $o$app.need_pm()$o$, $n$app.need_right_mfa('projects', 'request.manage')$n$);
select app.mig_swap('public.pm_request_withdraw(uuid,text)', $o$app.need_pm()$o$, $n$app.need_right_mfa('projects', 'request.manage')$n$);
select app.mig_swap('public.pm_department_save(jsonb)', $o$app.need_pm(array['admin'])$o$, $n$app.need_right_mfa('projects', 'settings')$n$);
select app.mig_swap('public.pm_question_save(jsonb)', $o$app.need_pm(array['admin'])$o$, $n$app.need_right_mfa('projects', 'settings')$n$);
select app.mig_swap('public.pm_comment(uuid,text,text)', $o$coalesce(app.pm_role() = 'admin', false)$o$, $n$app.can('projects', 'comment.any')$n$);
select app.mig_swap('public.pm_risk_set(uuid,text,text)', $o$coalesce(app.pm_role() = 'admin', false)$o$, $n$app.can('projects', 'risk.set')$n$);
select app.mig_swap('public.pm_commence(uuid,date,text)', $o$coalesce(app.pm_role() in ('admin', 'salesadmin'), false)$o$, $n$app.can('projects', 'commence')$n$);
select app.mig_ready('projects');
