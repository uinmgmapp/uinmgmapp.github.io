-- Purchase requests: cost centers (one or more units, % split), related project, and the approval chain
-- supervisor -> IT division manager (IT items) [+ GA check, same step] -> Accounting -> Managing Director (final).

alter table pc.requisitions add column if not exists project_id uuid references pm.projects(id) on delete set null;

create table if not exists pc.req_cost_centers (
  req_id uuid not null references pc.requisitions(id) on delete cascade,
  unit_id uuid not null references people.units(id),
  pct numeric(5,2) not null check (pct > 0 and pct <= 100),
  primary key (req_id, unit_id)
);
alter table pc.req_cost_centers enable row level security;
drop policy if exists read_req_costs on pc.req_cost_centers;
create policy read_req_costs on pc.req_cost_centers for select to authenticated using ((select app.pc_sees_req(req_id)));
grant select on pc.req_cost_centers to authenticated;
create index if not exists req_cost_centers_unit on pc.req_cost_centers(unit_id);

-- labels readable by anyone who sees the request (Project Management itself stays closed to them)
create or replace function app.pc_req_extras(p_req uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'cost_centers', coalesce((select jsonb_agg(jsonb_build_object('unit_id', c.unit_id, 'name', u.name, 'name_th', u.name_th, 'code', u.code, 'pct', c.pct) order by c.pct desc, u.name)
                              from pc.req_cost_centers c join people.units u on u.id = c.unit_id where c.req_id = p_req), '[]'::jsonb),
    'project', (select jsonb_build_object('id', p.id, 'code', p.code, 'name', p.name) from pc.requisitions r join pm.projects p on p.id = r.project_id where r.id = p_req))
  where app.pc_sees_req(p_req);
$$;
revoke all on function app.pc_req_extras(uuid) from public, anon;
grant execute on function app.pc_req_extras(uuid) to authenticated;

create or replace view public.pc_requisitions with (security_invoker = true) as
 SELECT r.id, r.ref, r.employee_id, r.unit_id, r.site_id, r.needed_by, r.reason, r.supplier_hint, r.files, r.total, r.status, r.decided_at, r.note, r.created_at, r.updated_at,
    app.person_name(r.employee_id) AS employee_name, u.name AS unit_name, st.code AS site_code, st.name AS site_name,
    ((SELECT count(*) FROM pc.req_lines l WHERE l.req_id = r.id))::integer AS lines_n,
    (SELECT a.label FROM pc.approvals a WHERE a.req_id = r.id AND a.status = 'pending' ORDER BY a.step LIMIT 1) AS waiting_on,
    (EXISTS (SELECT 1 FROM pc.approvals a WHERE a.req_id = r.id AND app.pc_can_decide(a.*, r.employee_id))) AS can_decide,
    (EXISTS (SELECT 1 FROM pc.approvals a WHERE a.req_id = r.id AND a.self_approved)) AS self_approved,
    r.project_id,
    (app.pc_req_extras(r.id) -> 'project') AS project,
    coalesce(app.pc_req_extras(r.id) -> 'cost_centers', '[]'::jsonb) AS cost_centers
   FROM pc.requisitions r
     LEFT JOIN people.units u ON u.id = r.unit_id
     LEFT JOIN ops.sites st ON st.id = r.site_id;

-- what the request form needs: active units and live projects
create or replace function public.pc_form_lists()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'my_unit', (select e.unit_id from people.employees e where e.id = app.me()),
    'units', coalesce((select jsonb_agg(jsonb_build_object('id', u.id, 'code', u.code, 'name', u.name, 'name_th', u.name_th) order by u.code, u.name) from people.units u where u.active), '[]'::jsonb),
    'projects', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'code', p.code, 'name', p.name) order by p.code) from pm.projects p where p.status in ('in_review', 'approved', 'commenced')), '[]'::jsonb))
  where app.me() is not null;
$$;
revoke all on function public.pc_form_lists() from public, anon;
grant execute on function public.pc_form_lists() to authenticated;

-- named approver steps (supervisor, IT division manager, Accounting, MD, older ladder steps) go to the named person or delegate;
-- with nobody named, holders of "Approve steps that have no approver set" decide. Checks (IT/GA) stay role-based.
create or replace function app.pc_can_decide(a pc.approvals, p_requester uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.me() is not null and app.me() <> p_requester and a.status = 'pending' and (
      (a.kind = 'it' and app.can('it', 'purchase.check')) or (a.kind = 'facility' and app.can('facility', 'purchase.check'))
   or (a.kind in ('supervisor', 'ladder', 'it_mgr', 'accounting', 'md') and app.me() in (a.approver_id, a.backup_id))
   or (a.kind in ('supervisor', 'ladder', 'it_mgr', 'accounting', 'md') and app.can('procurement', 'approve.unassigned')
       and (a.approver_id is null or a.approver_id = p_requester) and (a.backup_id is null or a.backup_id = p_requester)));
$$;

create or replace function public.pc_settings()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'ladder', '[]'::jsonb,
    'it_mgr_id', null, 'it_mgr_backup_id', null, 'acct_id', null, 'acct_backup_id', null, 'md_id', null, 'md_backup_id', null, 'md_above', 50000,
    'quotes_above', 100000, 'quotes_min', 3, 'single_source', true,
    'review_rule', 'block', 'it_check', true, 'ga_check', true, 'vat_pct', 7,
    'po_terms', 'Please quote our PO number on the delivery note. Goods are checked on arrival.',
    'po_terms_th', 'กรุณาระบุเลขที่ใบสั่งซื้อในใบส่งของ สินค้าจะได้รับการตรวจสอบเมื่อส่งถึง',
    'categories', jsonb_build_array(
      jsonb_build_object('key', 'stock', 'en', 'Supplies (Facility stock)', 'th', 'วัสดุสิ้นเปลือง (สต็อก)'),
      jsonb_build_object('key', 'it', 'en', 'IT equipment and software', 'th', 'อุปกรณ์และซอฟต์แวร์ไอที'),
      jsonb_build_object('key', 'facility', 'en', 'Furniture and building equipment', 'th', 'เฟอร์นิเจอร์และอุปกรณ์อาคาร'),
      jsonb_build_object('key', 'service', 'en', 'Services', 'th', 'บริการ'),
      jsonb_build_object('key', 'other', 'en', 'Other', 'th', 'อื่นๆ')))
    || coalesce((select s.data from pc.settings s where s.id = 1), '{}') where app.me() is not null;
$$;

create or replace function public.pc_settings_save(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_right_mfa('procurement', 'settings'); k text;
begin
  foreach k in array array['it_mgr', 'acct', 'md'] loop
    if nullif(p->>(k || '_id'), '') is not null and p->>(k || '_id') = p->>(k || '_backup_id') then
      raise exception 'The acting or delegate must be someone other than the approver.';
    end if;
  end loop;
  if coalesce(nullif(p->>'md_above', '')::numeric, 0) < 0 then raise exception 'The Managing Director amount cannot be negative.'; end if;
  if coalesce(p->>'review_rule', 'block') not in ('block', 'warn', 'off') then raise exception 'Unknown supplier review rule.'; end if;
  update pc.settings set data = (select jsonb_object_agg(k2, case when v = '""'::jsonb then 'null'::jsonb else v end) from jsonb_each(p) as t(k2, v)
     where k2 in ('it_mgr_id', 'it_mgr_backup_id', 'acct_id', 'acct_backup_id', 'md_id', 'md_backup_id', 'md_above',
                  'quotes_above', 'quotes_min', 'single_source', 'review_rule', 'it_check', 'ga_check', 'vat_pct', 'po_terms', 'po_terms_th', 'categories')), updated_at = now()
   where id = 1;
  return public.pc_settings();
end $$;

create or replace function public.pc_requisition_submit(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); e people.employees; r pc.requisitions; s jsonb := public.pc_settings(); ln jsonb; cc jsonb; i int := 0; tot numeric := 0; pct_sum numeric := 0;
  cats text[]; has_it boolean := false; has_ga boolean := false; stp int := 1; it_on boolean; ga_on boolean; md_above numeric;
  proj uuid := nullif(p->>'project_id', '')::uuid; rid uuid := coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid());
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if coalesce(trim(p->>'reason'), '') = '' then raise exception 'Say why it is needed.'; end if;
  if jsonb_typeof(p->'lines') <> 'array' or jsonb_array_length(p->'lines') = 0 then raise exception 'Add at least one item.'; end if;
  if jsonb_array_length(p->'lines') > 50 then raise exception 'Up to 50 items per requisition.'; end if;
  if exists (select 1 from pc.requisitions x where x.id = rid) then return (select to_jsonb(x) from pc.requisitions x where x.id = rid); end if;  -- sent twice
  select * into e from people.employees where id = me;
  if proj is not null and not exists (select 1 from pm.projects x where x.id = proj and x.status in ('in_review', 'approved', 'commenced')) then
    raise exception 'Pick a project that is still running, or None.';
  end if;
  select array_agg(c ->> 'key') into cats from jsonb_array_elements(s -> 'categories') c;
  insert into pc.requisitions (id, ref, employee_id, unit_id, site_id, needed_by, reason, supplier_hint, files, project_id)
  values (rid, app.pc_next('PR'), me, e.unit_id, coalesce(nullif(p->>'site_id', '')::uuid, e.site_id), nullif(p->>'needed_by', '')::date, trim(p->>'reason'),
    nullif(trim(p->>'supplier_hint'), ''), coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(p->'files', '[]')) x where x like 'req/' || rid || '/%'), '{}'), proj)
  returning * into r;
  -- cost centers: units that absorb the cost, as % shares adding up to 100; none given = the requester's own unit
  if jsonb_typeof(p->'cost_centers') = 'array' and jsonb_array_length(p->'cost_centers') > 0 then
    if jsonb_array_length(p->'cost_centers') > 20 then raise exception 'Up to 20 cost centers per requisition.'; end if;
    for cc in select * from jsonb_array_elements(p->'cost_centers') loop
      if not exists (select 1 from people.units u where u.id = nullif(cc->>'unit_id', '')::uuid and u.active) then raise exception 'Pick a unit for each cost center.'; end if;
      if coalesce(nullif(cc->>'pct', '')::numeric, 0) <= 0 then raise exception 'Each cost center needs a share above 0%%.'; end if;
      if exists (select 1 from pc.req_cost_centers x where x.req_id = r.id and x.unit_id = (cc->>'unit_id')::uuid) then raise exception 'Each unit can appear once as a cost center.'; end if;
      insert into pc.req_cost_centers (req_id, unit_id, pct) values (r.id, (cc->>'unit_id')::uuid, round((cc->>'pct')::numeric, 2));
      pct_sum := pct_sum + round((cc->>'pct')::numeric, 2);
    end loop;
    if pct_sum <> 100 then raise exception 'Cost center shares must add up to 100%% (now %).', pct_sum::text || '%'; end if;
  elsif e.unit_id is not null then
    insert into pc.req_cost_centers (req_id, unit_id, pct) values (r.id, e.unit_id, 100);
  else
    raise exception 'Pick the unit that pays for this (cost center).';
  end if;
  for ln in select * from jsonb_array_elements(p->'lines') loop
    i := i + 1;
    if coalesce(trim(ln->>'description'), '') = '' then raise exception 'Item % needs a description.', i; end if;
    if coalesce((ln->>'qty')::numeric, 0) <= 0 then raise exception 'Item % needs a quantity.', i; end if;
    if coalesce(ln->>'category', 'other') <> all (cats) then raise exception 'Item % has an unknown category.', i; end if;
    insert into pc.req_lines (req_id, line_no, description, category, stock_item_id, is_asset, qty, unit, est_price)
    values (r.id, i, trim(ln->>'description'), coalesce(ln->>'category', 'other'), case when ln->>'category' = 'stock' then nullif(ln->>'stock_item_id', '')::uuid end,
      coalesce((ln->>'is_asset')::boolean, false) and ln->>'category' in ('it', 'facility'),
      (ln->>'qty')::numeric, coalesce(nullif(trim(ln->>'unit'), ''), 'pcs'), coalesce(nullif(ln->>'est_price', '')::numeric, 0));
    tot := tot + (ln->>'qty')::numeric * coalesce(nullif(ln->>'est_price', '')::numeric, 0);
    has_it := has_it or ln->>'category' = 'it';
    has_ga := has_ga or ln->>'category' in ('facility', 'stock');
  end loop;
  update pc.requisitions set total = tot where id = r.id returning * into r;
  -- 1 supervisor
  insert into pc.approvals (req_id, step, kind, label, label_th, approver_id) values (r.id, stp, 'supervisor', 'Supervisor', 'หัวหน้างาน', e.supervisor_id);
  -- 2 IT division manager for IT items, with the GA check on the same step when there are building items or supplies
  it_on := has_it and coalesce((s->>'it_check')::boolean, true);
  ga_on := has_ga and coalesce((s->>'ga_check')::boolean, true);
  if it_on or ga_on then
    stp := stp + 1;
    if it_on then insert into pc.approvals (req_id, step, kind, label, label_th, approver_id, backup_id)
      values (r.id, stp, 'it_mgr', 'IT division manager', 'ผู้จัดการฝ่ายไอที', nullif(s->>'it_mgr_id', '')::uuid, nullif(s->>'it_mgr_backup_id', '')::uuid); end if;
    if ga_on then insert into pc.approvals (req_id, step, kind, label, label_th) values (r.id, stp, 'facility', 'GA check', 'ฝ่ายธุรการตรวจสอบ'); end if;
  end if;
  -- 3 Accounting
  stp := stp + 1;
  insert into pc.approvals (req_id, step, kind, label, label_th, approver_id, backup_id)
  values (r.id, stp, 'accounting', 'Accounting', 'ฝ่ายบัญชี', nullif(s->>'acct_id', '')::uuid, nullif(s->>'acct_backup_id', '')::uuid);
  -- 4 Managing Director, final: requests above the amount in settings; 0 sends every request
  md_above := coalesce(nullif(s->>'md_above', '')::numeric, 0);
  if md_above <= 0 or tot > md_above then
    stp := stp + 1;
    insert into pc.approvals (req_id, step, kind, label, label_th, approver_id, backup_id)
    values (r.id, stp, 'md', 'Managing Director', 'กรรมการผู้จัดการ', nullif(s->>'md_id', '')::uuid, nullif(s->>'md_backup_id', '')::uuid);
  end if;
  update pc.approvals set status = 'pending' where req_id = r.id and pc.approvals.step = 1;
  return to_jsonb(r);
end $$;

-- the old ladder (MD above 50,000) becomes the MD setting: same amount and people
update pc.settings set data = (data - 'ladder') || jsonb_build_object(
    'md_above', coalesce((data->'ladder'->0->>'above')::numeric, 50000),
    'md_id', data->'ladder'->0->'approver_id', 'md_backup_id', data->'ladder'->0->'backup_id'), updated_at = now()
  where id = 1 and data ? 'ladder';

-- new step kinds (applied live as pc_approval_kinds)
alter table pc.approvals drop constraint approvals_kind_check;
alter table pc.approvals add constraint approvals_kind_check check (kind in ('supervisor', 'it', 'facility', 'ladder', 'it_mgr', 'accounting', 'md'));
