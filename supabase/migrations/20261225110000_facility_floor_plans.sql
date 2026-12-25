-- Facility part 5: floor plans. One picture per floor of a site, with pins for equipment, patrol checkpoints and notes.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('floor-plans', 'floor-plans', false, 10485760, array['image/png', 'image/jpeg', 'image/webp'])
on conflict (id) do nothing;

create policy floor_plans_read on storage.objects for select to authenticated
  using (bucket_id = 'floor-plans' and (select app.is_fac()));
create policy floor_plans_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'floor-plans' and (select app.is_fac()) and (select app.aal2()));
create policy floor_plans_update on storage.objects for update to authenticated
  using (bucket_id = 'floor-plans' and (select app.is_fac()) and (select app.aal2()));
create policy floor_plans_delete on storage.objects for delete to authenticated
  using (bucket_id = 'floor-plans' and (select app.is_fac()) and (select app.aal2()));

create table ops.floor_plans (
  id         uuid primary key default gen_random_uuid(),
  site_id    uuid not null references ops.sites(id) on delete cascade,
  name       text not null,
  level      integer not null default 0,
  image_path text,
  width      integer,
  height     integer,
  note       text,
  created_by uuid not null references people.employees(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index on ops.floor_plans (site_id, level);

create table ops.floor_pins (
  id            uuid primary key default gen_random_uuid(),
  plan_id       uuid not null references ops.floor_plans(id) on delete cascade,
  kind          text not null check (kind in ('asset', 'checkpoint', 'note')),
  asset_id      uuid references ops.assets(id) on delete cascade,
  checkpoint_id uuid references ops.checkpoints(id) on delete cascade,
  label         text,
  x             numeric not null check (x between 0 and 1),
  y             numeric not null check (y between 0 and 1),
  created_at    timestamptz not null default now(),
  check ((kind = 'asset') = (asset_id is not null) and (kind = 'checkpoint') = (checkpoint_id is not null) and (kind <> 'note' or coalesce(trim(label), '') <> ''))
);
create index on ops.floor_pins (plan_id);
create unique index floor_pin_one_asset on ops.floor_pins (asset_id) where asset_id is not null;
create unique index floor_pin_one_checkpoint on ops.floor_pins (checkpoint_id) where checkpoint_id is not null;

alter table ops.floor_plans enable row level security;
alter table ops.floor_pins enable row level security;
create policy read_plans on ops.floor_plans for select to authenticated using ((select app.is_fac()));
create policy read_pins on ops.floor_pins for select to authenticated using ((select app.is_fac()));
grant select on ops.floor_plans, ops.floor_pins to authenticated;
create trigger track after insert or update or delete on ops.floor_plans for each row execute function audit.track();
create trigger track after insert or update or delete on ops.floor_pins for each row execute function audit.track();
create trigger touch before update on ops.floor_plans for each row execute function app.touch();

create view public.floor_plans with (security_invoker = true) as
  select p.*, s.code site_code, (select count(*) from ops.floor_pins x where x.plan_id = p.id)::int pins from ops.floor_plans p join ops.sites s on s.id = p.site_id;
create view public.floor_pins with (security_invoker = true) as
  select x.*, a.code asset_code, a.name asset_name, a.status asset_status, c.code checkpoint_code, c.name checkpoint_name
  from ops.floor_pins x left join ops.assets a on a.id = x.asset_id left join ops.checkpoints c on c.id = x.checkpoint_id;
grant select on public.floor_plans, public.floor_pins to authenticated;

create or replace function public.plan_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); r ops.floor_plans; pid uuid := nullif(p->>'id', '')::uuid;
begin
  if coalesce(trim(p->>'name'), '') = '' then raise exception 'Give the floor a name, for example Floor 3.'; end if;
  if coalesce(p->>'image_path', '') <> '' and p->>'image_path' !~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(png|jpg|webp)$' then raise exception 'The picture could not be used.'; end if;
  if pid is null then
    insert into ops.floor_plans (site_id, name, level, image_path, width, height, note, created_by)
    values ((p->>'site_id')::uuid, trim(p->>'name'), coalesce(nullif(p->>'level', '')::int, 0), nullif(p->>'image_path', ''),
      nullif(p->>'width', '')::int, nullif(p->>'height', '')::int, nullif(trim(p->>'note'), ''), me) returning * into r;
  else
    update ops.floor_plans set name = trim(p->>'name'), level = coalesce(nullif(p->>'level', '')::int, 0),
      image_path = coalesce(nullif(p->>'image_path', ''), image_path), width = coalesce(nullif(p->>'width', '')::int, width),
      height = coalesce(nullif(p->>'height', '')::int, height), note = nullif(trim(p->>'note'), '') where id = pid returning * into r;
    if r.id is null then raise exception 'Floor plan not found.'; end if;
  end if;
  return to_jsonb(r);
end $$;

-- removes the plan and its pins; returns the picture's path so the page can remove the file too
create or replace function public.plan_delete(p_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); path text;
begin
  delete from ops.floor_plans where id = p_id returning image_path into path;
  return path;
end $$;

create or replace function public.pin_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac(); r ops.floor_pins; pl ops.floor_plans; k text := p->>'kind';
begin
  select * into pl from ops.floor_plans where id = (p->>'plan_id')::uuid;
  if pl.id is null then raise exception 'Floor plan not found.'; end if;
  if k = 'asset' and not exists (select 1 from ops.assets a where a.id = (p->>'asset_id')::uuid and (a.site_id = pl.site_id or a.site_id is null)) then
    raise exception 'Choose equipment at this site.'; end if;
  if k = 'checkpoint' and not exists (select 1 from ops.checkpoints c where c.id = (p->>'checkpoint_id')::uuid and c.site_id = pl.site_id) then
    raise exception 'Choose a checkpoint at this site.'; end if;
  if nullif(p->>'id', '') is null then
    -- placing equipment or a checkpoint again moves its pin here
    delete from ops.floor_pins where (k = 'asset' and asset_id = (p->>'asset_id')::uuid) or (k = 'checkpoint' and checkpoint_id = (p->>'checkpoint_id')::uuid);
    insert into ops.floor_pins (plan_id, kind, asset_id, checkpoint_id, label, x, y)
    values (pl.id, k, case when k = 'asset' then (p->>'asset_id')::uuid end, case when k = 'checkpoint' then (p->>'checkpoint_id')::uuid end,
      nullif(trim(p->>'label'), ''), (p->>'x')::numeric, (p->>'y')::numeric) returning * into r;
  else
    update ops.floor_pins set x = (p->>'x')::numeric, y = (p->>'y')::numeric, label = coalesce(nullif(trim(p->>'label'), ''), label)
     where id = (p->>'id')::uuid and plan_id = pl.id returning * into r;
    if r.id is null then raise exception 'Pin not found.'; end if;
  end if;
  return to_jsonb(r);
end $$;

create or replace function public.pin_delete(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_fac();
begin
  delete from ops.floor_pins where id = p_id;
end $$;

revoke execute on function public.plan_save(jsonb), public.plan_delete(uuid), public.pin_save(jsonb), public.pin_delete(uuid) from public, anon;
grant execute on function public.plan_save(jsonb), public.plan_delete(uuid), public.pin_save(jsonb), public.pin_delete(uuid) to authenticated;

-- Admin > Clear data covers floor plans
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
  ('stock', 'Facility', 'Stock requests and stock in and out (balances go to 0)', 'คำขอเบิกและการรับจ่ายพัสดุ (ยอดคงเหลือเป็น 0)', array['ops.stock_moves', 'ops.stock_request_lines', 'ops.stock_requests'], '{}', false, 13),
  ('archive', 'Facility', 'Archive boxes, loans and destruction records', 'กล่องเอกสาร การยืม และบันทึกการทำลาย', array['ops.archive_loans', 'ops.archive_destroy', 'ops.archive_boxes'], '{}', false, 14),
  ('floorplans', 'Facility', 'Floor plans and their pins (picture files stay in storage)', 'แผนผังชั้นและหมุด (ไฟล์รูปยังอยู่ในที่เก็บ)', array['ops.floor_pins', 'ops.floor_plans'], '{}', false, 15),
  ('stock_items', 'Master data', 'Stock items (polo shirts, stationery and others)', 'รายการพัสดุ (เสื้อโปโล เครื่องเขียน และอื่นๆ)', array['ops.stock_items'], array['stock'], true, 16),
  ('assets', 'Master data', 'Asset register (equipment and systems)', 'ทะเบียนทรัพย์สิน (อุปกรณ์และระบบ)', array['ops.assets'], array['asset_moves', 'it_access', 'plans'], true, 17),
  ('asset_groups', 'Master data', 'Asset groups and their teams', 'กลุ่มทรัพย์สินและทีม', array['ops.asset_group_members', 'ops.asset_groups'], array['assets', 'asset_moves', 'it_access', 'plans'], true, 18)
$$;

create or replace function app.clear_order()
returns text[] language sql immutable set search_path = '' as $$
  select array['ops.punches', 'people.leave_requests', 'people.change_requests', 'people.lifecycle_tasks',
    'ops.photos', 'ops.log_entries', 'ops.incidents', 'ops.work_orders', 'ops.pm_plans', 'ops.checklists',
    'ops.asset_count_lines', 'ops.asset_counts', 'ops.asset_handovers',
    'ops.access_review_items', 'ops.access_reviews', 'ops.system_access', 'ops.access_requests',
    'ops.visitors', 'ops.key_issues', 'ops.keys', 'ops.patrol_scans', 'ops.patrol_routes', 'ops.checkpoints',
    'ops.stock_moves', 'ops.stock_request_lines', 'ops.stock_requests', 'ops.stock_items',
    'ops.archive_loans', 'ops.archive_destroy', 'ops.archive_boxes', 'ops.floor_pins', 'ops.floor_plans',
    'ops.assets', 'ops.asset_group_members', 'ops.asset_groups'];
$$;

