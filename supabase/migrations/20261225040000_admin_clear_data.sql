-- Admin > Clear data: remove day-to-day records by group, like eGRC's Clear data.
-- Kept always: people records and sign-ins, access, org units, sites, settings, leave types, holidays,
-- shifts, checklists templates for joining/leaving, devices, the audit log and the eGRC event log.
-- Every deleted row is still written to the audit log (old values), and one summary entry is added.

create or replace function app.clear_groups()
returns table (key text, area text, label text, label_th text, tables text[], needs text[], master boolean, ord int)
language sql immutable set search_path = '' as $$
  values
  ('attendance', 'People', 'Time attendance (clock in and out)', 'การลงเวลาเข้าออกงาน', array['ops.punches'], '{}'::text[], false, 1),
  ('leave', 'People', 'Leave requests', 'ใบลา', array['people.leave_requests'], '{}', false, 2),
  ('requests', 'People', 'Change requests and attendance fixes', 'คำขอแก้ไขข้อมูลและแก้ไขเวลา', array['people.change_requests'], '{}', false, 3),
  ('lifecycle', 'People', 'Joining and leaving checklist tasks', 'งานตามรายการตรวจเข้างานและออกงาน', array['people.lifecycle_tasks'], '{}', false, 4),
  ('field_log', 'Field app', 'Daily log, incidents and photos', 'บันทึกประจำวัน เหตุการณ์ และรูปถ่าย', array['ops.photos', 'ops.log_entries', 'ops.incidents'], '{}', false, 5),
  ('jobs', 'Maintenance', 'Maintenance jobs', 'งานซ่อมบำรุง', array['ops.work_orders'], '{}', false, 6),
  ('plans', 'Maintenance', 'Maintenance plans and checklists', 'แผนบำรุงรักษาและรายการตรวจ', array['ops.pm_plans', 'ops.checklists'], '{}', false, 7),
  ('asset_moves', 'Assets', 'Asset handovers and asset counts', 'การส่งมอบและการตรวจนับทรัพย์สิน', array['ops.asset_count_lines', 'ops.asset_counts', 'ops.asset_handovers'], '{}', false, 8),
  ('it_access', 'IT', 'Access requests, granted access and access reviews', 'คำขอสิทธิ์ สิทธิ์ที่ได้รับ และการทบทวนสิทธิ์', array['ops.access_review_items', 'ops.access_reviews', 'ops.system_access', 'ops.access_requests'], '{}', false, 9),
  ('visitors', 'Facility', 'Visitors', 'ผู้มาติดต่อ', array['ops.visitors'], '{}', false, 10),
  ('keys', 'Facility', 'Key cards and keys, with who held them', 'คีย์การ์ดและกุญแจ พร้อมประวัติผู้ถือ', array['ops.key_issues', 'ops.keys'], '{}', false, 11),
  ('patrols', 'Facility', 'Patrol checkpoints, routes and scans', 'จุดตรวจ เส้นทาง และการสแกนตรวจตรา', array['ops.patrol_scans', 'ops.patrol_routes', 'ops.checkpoints'], '{}', false, 12),
  ('assets', 'Master data', 'Asset register (equipment and systems)', 'ทะเบียนทรัพย์สิน (อุปกรณ์และระบบ)', array['ops.assets'], array['asset_moves', 'it_access', 'plans'], true, 13),
  ('asset_groups', 'Master data', 'Asset groups and their teams', 'กลุ่มทรัพย์สินและทีม', array['ops.asset_group_members', 'ops.asset_groups'], array['assets', 'asset_moves', 'it_access', 'plans'], true, 14)
$$;

-- order in which tables are emptied, so nothing still points at a removed row
create or replace function app.clear_order()
returns text[] language sql immutable set search_path = '' as $$
  select array['ops.punches', 'people.leave_requests', 'people.change_requests', 'people.lifecycle_tasks',
    'ops.photos', 'ops.log_entries', 'ops.incidents', 'ops.work_orders', 'ops.pm_plans', 'ops.checklists',
    'ops.asset_count_lines', 'ops.asset_counts', 'ops.asset_handovers',
    'ops.access_review_items', 'ops.access_reviews', 'ops.system_access', 'ops.access_requests',
    'ops.visitors', 'ops.key_issues', 'ops.keys', 'ops.patrol_scans', 'ops.patrol_routes', 'ops.checkpoints',
    'ops.assets', 'ops.asset_group_members', 'ops.asset_groups'];
$$;

-- the chosen groups plus every group they need
create or replace function app.clear_expand(p_groups text[])
returns text[] language plpgsql stable set search_path = '' as $$
declare cur text[] := coalesce(p_groups, '{}'); nxt text[];
begin
  if exists (select 1 from unnest(cur) g where g not in (select key from app.clear_groups())) then
    raise exception 'Unknown group to clear.';
  end if;
  loop
    select array(select distinct x from (select unnest(cur) x union select unnest(g.needs) from app.clear_groups() g where g.key = any (cur)) s order by 1) into nxt;
    exit when nxt = (select array(select distinct x from unnest(cur) x order by 1));
    cur := nxt;
  end loop;
  return nxt;
end $$;

create or replace function app.need_clear() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.is_admin() then raise exception 'Only an Admin can clear data.'; end if;
  perform app.need_mfa();
end $$;

-- what each group holds now
create or replace function public.admin_clear_counts()
returns table (key text, area text, label text, label_th text, needs text[], master boolean, rows bigint)
language plpgsql stable security definer set search_path = '' as $$
declare g record; n bigint; t text; tot bigint;
begin
  perform app.need_clear();
  for g in select * from app.clear_groups() order by ord loop
    tot := 0;
    foreach t in array g.tables loop execute format('select count(*) from %s', t) into n; tot := tot + n; end loop;
    key := g.key; area := g.area; label := g.label; label_th := g.label_th; needs := g.needs; master := g.master; rows := tot;
    return next;
  end loop;
end $$;

-- a copy of everything the clear would remove, for download before clearing
create or replace function public.admin_clear_backup(p_groups text[])
returns jsonb language plpgsql security definer set search_path = '' as $$
declare gs text[]; t text; out jsonb := '{}'; rws jsonb;
begin
  perform app.need_clear();
  gs := app.clear_expand(p_groups);
  for t in select x from unnest(app.clear_order()) with ordinality u(x, i)
           where x in (select unnest(g.tables) from app.clear_groups() g where g.key = any (gs)) order by i loop
    execute format('select coalesce(jsonb_agg(to_jsonb(r)), ''[]'') from %s r', t) into rws;
    out := out || jsonb_build_object(t, rws);
  end loop;
  perform audit.write('app.clear_data', 'backup', 'backup', null, jsonb_build_object('groups', gs));
  return jsonb_build_object('format', 'uinmgm-core-backup', 'version', 1, 'at', now(), 'groups', gs, 'tables', out);
end $$;

-- clears the chosen groups in one go: all of it or none of it
create or replace function public.admin_clear_data(p_groups text[], p_confirm text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare gs text[]; t text; n bigint; done jsonb := '{}'; total bigint := 0;
begin
  perform app.need_clear();
  if coalesce(p_confirm, '') <> 'DELETE' then raise exception 'Type DELETE to confirm.'; end if;
  if coalesce(array_length(p_groups, 1), 0) = 0 then raise exception 'Choose what to clear.'; end if;
  gs := app.clear_expand(p_groups);
  for t in select x from unnest(app.clear_order()) with ordinality u(x, i)
           where x in (select unnest(g.tables) from app.clear_groups() g where g.key = any (gs)) order by i loop
    execute format('delete from %s', t);
    get diagnostics n = row_count;
    done := done || jsonb_build_object(t, n); total := total + n;
  end loop;
  -- numbering starts again from 1 where its records are all gone
  if not exists (select 1 from ops.work_orders) then perform setval('ops.wo_seq', 1, false); end if;
  if not exists (select 1 from ops.incidents) then perform setval('ops.inc_seq', 1, false); end if;
  if not exists (select 1 from ops.access_requests) then perform setval('ops.access_request_no', 1, false); end if;
  if not exists (select 1 from ops.access_reviews) then perform setval('ops.access_review_no', 1, false); end if;
  if not exists (select 1 from ops.visitors) then perform setval('ops.visitor_no', 1, false); end if;
  perform audit.write('app.clear_data', 'clear', 'clear', null, jsonb_build_object('groups', gs, 'rows', done, 'total', total));
  return jsonb_build_object('groups', gs, 'rows', done, 'total', total);
end $$;

revoke execute on function app.clear_groups(), app.clear_order(), app.clear_expand(text[]), app.need_clear() from public, anon;
revoke execute on function public.admin_clear_counts(), public.admin_clear_backup(text[]), public.admin_clear_data(text[], text) from public, anon;
grant execute on function public.admin_clear_counts(), public.admin_clear_backup(text[]), public.admin_clear_data(text[], text) to authenticated;
grant execute on function app.clear_groups(), app.clear_order(), app.clear_expand(text[]), app.need_clear() to authenticated;
