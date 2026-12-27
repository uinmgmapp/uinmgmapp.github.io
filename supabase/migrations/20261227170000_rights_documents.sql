-- Rights per activity: Document Center. Unit controllers and approvers keep working through their unit roles, as today.
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('documents', 'doc.any', 'Manage every document and requirement, not only their own units''', 'จัดการเอกสารและข้อกำหนดทั้งหมด ไม่เฉพาะของหน่วยงานตนเอง', 'Documents', 10),
  ('documents', 'roles.set', 'Name document controllers and approvers for each unit', 'กำหนดผู้ควบคุมและผู้อนุมัติเอกสารของแต่ละหน่วยงาน', 'Settings', 20),
  ('documents', 'settings', 'Change Document Center settings and unit codes', 'เปลี่ยนการตั้งค่าศูนย์เอกสารและรหัสหน่วยงาน', 'Settings', 21),
  ('documents', 'styles', 'Change page styles and the logo', 'เปลี่ยนรูปแบบหน้าและโลโก้', 'Settings', 22)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;
select app.mig_role('documents.admin', array['doc.any', 'roles.set', 'settings', 'styles']);
select app.mig_role('documents.member', array[]::text[]);

create or replace function app.dc_admin() returns boolean
language sql stable security definer set search_path = '' as $$ select app.can('documents', 'doc.any'); $$;

select app.mig_swap('public.dc_settings_save(jsonb)', $o$if not app.dc_admin() then$o$, $n$if not app.can('documents', 'settings') then$n$);
select app.mig_swap('public.dc_unit_codes_save(jsonb)', $o$if not app.dc_admin() then$o$, $n$if not app.can('documents', 'settings') then$n$);
select app.mig_swap('public.dc_page_styles_save(jsonb,text)', $o$if not app.dc_admin() then$o$, $n$if not app.can('documents', 'styles') then$n$);
select app.mig_swap('public.dc_role_set(uuid,uuid,text,boolean)', $o$if not app.dc_admin() then$o$, $n$if not app.can('documents', 'roles.set') then$n$);
select app.mig_swap('app.dc_file_write_ok(text)', $o$if parts[1] = 'set' then return app.dc_admin();$o$, $n$if parts[1] = 'set' then return app.can('documents', 'styles');$n$);
select app.mig_swap('public.dc_me()', $o$jsonb_build_object('admin', app.dc_admin(),$o$, $n$jsonb_build_object('admin', app.dc_admin(), 'rights', to_jsonb(app.rights_on('documents')),$n$);
select app.mig_ready('documents');
