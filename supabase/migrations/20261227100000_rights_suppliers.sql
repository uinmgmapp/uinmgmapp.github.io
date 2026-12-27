-- Rights per activity: Suppliers. Procurement and IT/Facility people keep the supplier access they get today.
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('suppliers', 'view', 'See suppliers and their eGRC review results', 'ดูผู้ขายและผลการประเมินจาก eGRC', 'Suppliers', 10),
  ('suppliers', 'edit', 'Add and edit suppliers', 'เพิ่มและแก้ไขผู้ขาย', 'Suppliers', 11),
  ('suppliers', 'status', 'Put suppliers on hold or block them', 'พักหรือระงับผู้ขาย', 'Suppliers', 12),
  ('suppliers', 'refresh', 'Fetch the latest review results from eGRC', 'ดึงผลการประเมินล่าสุดจาก eGRC', 'eGRC', 20),
  ('suppliers', 'send', 'Send every supplier that needs a review to eGRC', 'ส่งผู้ขายที่ต้องประเมินทั้งหมดไป eGRC', 'eGRC', 21)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;
select app.mig_role('suppliers.admin', array['view', 'edit', 'status', 'refresh', 'send']);
select app.mig_role('suppliers.manager', array['view', 'edit', 'status', 'refresh']);
select app.mig_role('suppliers.viewer', array['view']);

-- an own role with supplier rights also opens Suppliers
create or replace function app.srm_role() returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_admin() then 'admin'
    when (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'suppliers') is not null
      then (select a.role from people.access a where a.employee_id = app.me() and a.platform = 'suppliers')
    when app.rights_ready('suppliers') and cardinality(app.rights_on('suppliers')) > 0 then 'custom'
    when app.pc_role() in ('admin', 'accounting') then 'manager'
    when app.pc_role() = 'viewer' or app.is_it() or app.is_fac() then 'viewer' end;
$$;

-- the person's supplier rights: their own, or the built-in role Procurement, IT and Facility people get today
create or replace function app.srm_rights() returns text[]
language sql stable security definer set search_path = '' as $$
  select case when app.srm_role() is null then '{}'::text[]
    when app.srm_role() in ('admin', 'custom') or exists (select 1 from people.access a where a.employee_id = app.me() and a.platform = 'suppliers')
      then app.rights_on('suppliers')
    else coalesce((select array(select jsonb_array_elements_text(r.rights -> 'suppliers')) from people.roles r where r.id = 'suppliers.' || app.srm_role()), '{}') end;
$$;
create or replace function app.srm_need(p_right text) returns uuid
language plpgsql stable security definer set search_path = '' as $$
begin
  if app.me() is null or not (p_right = any(app.srm_rights())) then
    raise exception 'You do not have the right to do this. An admin can give it to you in Users Management.' using errcode = '42501';
  end if;
  perform app.need_mfa();
  return app.me();
end $$;
create or replace function public.srm_my_rights() returns text[]
language sql stable security definer set search_path = '' as $$ select app.srm_rights(); $$;
revoke all on function public.srm_my_rights() from public, anon;
grant execute on function public.srm_my_rights() to authenticated;

select app.mig_swap('public.srm_supplier_status(uuid,text,text)', $o$app.need_srm()$o$, $n$app.srm_need('status')$n$);
select app.mig_swap('public.srm_supplier_save(jsonb)', $o$app.need_srm()$o$, $n$app.srm_need('edit')$n$);
select app.mig_swap('public.srm_refresh_reviews()', $o$app.need_srm()$o$, $n$app.srm_need('refresh')$n$);
select app.mig_swap('public.srm_send_all()', $o$app.need_srm(array['admin'])$o$, $n$app.srm_need('send')$n$);
select app.mig_ready('suppliers');
