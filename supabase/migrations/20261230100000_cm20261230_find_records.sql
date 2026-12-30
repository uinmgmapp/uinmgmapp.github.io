-- Search records from the Search box on every Workplace app (comments #cm20261230-01).
-- Each kind shows only when its app is licensed, and only rows the person could already open
-- (same rules as the tables' read policies). Returns at most 6 rows per kind.
create or replace function public.find_records(p_q text)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  me uuid := app.me();
  q text := btrim(coalesce(p_q, ''));
  pat text;
  apps text[];
  hr boolean; adm boolean;
  out jsonb := '[]'::jsonb;
begin
  if me is null then raise exception 'Sign in first.'; end if;
  if char_length(q) < 2 then return out; end if;
  q := left(q, 80);
  pat := '%' || replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  apps := app.licensed_apps();
  hr := app.is_hr(); adm := app.is_admin();

  -- People: yourself, your team, or everyone for HR
  if 'hr' = any(apps) then
    out := out || coalesce((select jsonb_agg(x) from (
      select jsonb_build_object('kind', 'person', 'id', e.id, 'label', e.full_name,
        'sub', concat_ws(' · ', e.employee_no, e.position, case when e.status = 'left' then 'left' end),
        'href', case when e.id = me then '/selfservice/#details' when hr then '/hr/#open=' || e.id else '/#team' end) x
      from people.employees e
      where (e.id = me or hr or e.supervisor_id = me)
        and (e.full_name ilike pat or e.full_name_th ilike pat or e.nickname ilike pat or e.employee_no ilike pat or e.email ilike pat)
      order by e.status = 'left', e.full_name limit 6) s), '[]');
  end if;

  -- Assets: your group's assets, or ones handed to you
  if 'assets' = any(apps) then
    out := out || coalesce((select jsonb_agg(x) from (
      select jsonb_build_object('kind', 'asset', 'id', a.id, 'label', a.code || ' · ' || a.name,
        'sub', concat_ws(' · ', nullif(concat_ws(' ', a.make, a.model), ''), a.location, a.status),
        'href', case when (app.in_group(a.group_id) or app.fac_group(a.group_id)) then '/assets/#open=' || a.id else '/selfservice/#myassets' end) x
      from ops.assets a
      where (app.in_group(a.group_id) or app.fac_group(a.group_id) or a.assigned_to = me)
        and (a.code ilike pat or a.name ilike pat or a.name_th ilike pat or a.serial_no ilike pat or a.accounting_no ilike pat)
      order by a.code limit 6) s), '[]');
  end if;

  -- Documents in force that you may read
  if 'documents' = any(apps) then
    out := out || coalesce((select jsonb_agg(x) from (
      select jsonb_build_object('kind', 'document', 'id', d.id, 'label', d.no || ' · ' || d.title,
        'sub', concat_ws(' · ', 'v' || d.version, d.status), 'href', '/documents/#open=' || d.id) x
      from dc.documents d
      where d.status in ('Effective', 'Under revision') and d.version is not null and app.dc_sees(d.id)
        and (d.no ilike pat or d.title ilike pat or d.title_th ilike pat)
      order by d.no limit 6) s), '[]');
  end if;

  -- Purchase requests and orders
  if 'procurement' = any(apps) then
    out := out || coalesce((select jsonb_agg(x) from (
      select jsonb_build_object('kind', 'request', 'id', r.id, 'label', r.ref,
        'sub', concat_ws(' · ', e.full_name, r.status, left(r.reason, 60)),
        'href', case when app.has_access('procurement') then '/procurement/#open=r:' || r.id
                     when r.employee_id = me then '/selfservice/#purchase' else '/#team' end) x
      from pc.requisitions r left join people.employees e on e.id = r.employee_id
      where (r.ref ilike pat or r.reason ilike pat) and app.pc_sees_req(r.id)
      order by r.created_at desc limit 6) s), '[]');
    out := out || coalesce((select jsonb_agg(x) from (
      select jsonb_build_object('kind', 'order', 'id', o.id, 'label', o.ref,
        'sub', concat_ws(' · ', sp.name, o.status), 'href', '/procurement/#open=o:' || o.id) x
      from pc.orders o left join srm.suppliers sp on sp.id = o.supplier_id
      where (o.ref ilike pat or sp.name ilike pat) and app.pc_sees_order(o.id)
      order by o.created_at desc limit 6) s), '[]');
  end if;

  -- Projects
  if 'projects' = any(apps) and app.pm_sees() then
    out := out || coalesce((select jsonb_agg(x) from (
      select jsonb_build_object('kind', 'project', 'id', p.id, 'label', concat_ws(' · ', p.code, p.name),
        'sub', concat_ws(' · ', p.customer_name, p.status), 'href', '/projects/#p-' || p.id) x
      from pm.projects p
      where p.code ilike pat or p.name ilike pat or p.customer_name ilike pat
      order by p.created_at desc limit 6) s), '[]');
  end if;

  -- Business Development: leads, customers, contracts
  if 'bizdev' = any(apps) then
    out := out || coalesce((select jsonb_agg(x) from (
      select jsonb_build_object('kind', 'lead', 'id', l.id, 'label', concat_ws(' · ', l.ref, l.title),
        'sub', concat_ws(' · ', c.name, l.stage), 'href', '/bizdev/#open=l:' || l.id) x
      from bd.leads l left join bd.customers c on c.id = l.customer_id
      where (app.bd_sees(l.owner_id) or l.created_by = me)
        and (l.ref ilike pat or l.title ilike pat or c.name ilike pat)
      order by l.created_at desc limit 6) s), '[]');
    if app.bd_role() is not null then
      out := out || coalesce((select jsonb_agg(x) from (
        select jsonb_build_object('kind', 'customer', 'id', c.id, 'label', concat_ws(' · ', c.code, c.name),
          'sub', concat_ws(' · ', c.name_th, c.status), 'href', '/bizdev/#open=c:' || c.id) x
        from bd.customers c
        where c.code ilike pat or c.name ilike pat or c.name_th ilike pat
        order by c.name limit 6) s), '[]');
    end if;
    out := out || coalesce((select jsonb_agg(x) from (
      select jsonb_build_object('kind', 'contract', 'id', k.id, 'label', concat_ws(' · ', k.ref, k.title),
        'sub', concat_ws(' · ', c.name, k.status), 'href', '/bizdev/#open=k:' || k.id) x
      from bd.contracts k left join bd.customers c on c.id = k.customer_id
      where (app.bd_sees(k.owner_id) or k.created_by = me or (app.can('bizdev', 'see.handover') and k.handover_at is not null))
        and (k.ref ilike pat or k.title ilike pat or k.customer_ref ilike pat or c.name ilike pat)
      order by k.created_at desc limit 6) s), '[]');
  end if;

  -- Suppliers
  if 'suppliers' = any(apps) and app.srm_role() is not null then
    out := out || coalesce((select jsonb_agg(x) from (
      select jsonb_build_object('kind', 'supplier', 'id', s2.id, 'label', concat_ws(' · ', s2.code, s2.name),
        'sub', concat_ws(' · ', s2.name_th, s2.status), 'href', '/suppliers/#s-' || s2.id) x
      from srm.suppliers s2
      where s2.code ilike pat or s2.name ilike pat or s2.name_th ilike pat or s2.reg_no ilike pat
      order by s2.name limit 6) s), '[]');
  end if;

  -- Support tickets: your own, or the company's for an Admin
  out := out || coalesce((select jsonb_agg(x) from (
    select jsonb_build_object('kind', 'ticket', 'id', t.id, 'label', concat_ws(' · ', t.no::text, t.subject),
      'sub', t.status, 'href', '/#more/info') x
    from vendor.tickets t
    where (t.raised_by = me or adm) and (t.no::text ilike pat or t.subject ilike pat)
    order by t.updated_at desc limit 6) s), '[]');

  return out;
end $function$;

revoke all on function public.find_records(text) from public, anon;
grant execute on function public.find_records(text) to authenticated;
