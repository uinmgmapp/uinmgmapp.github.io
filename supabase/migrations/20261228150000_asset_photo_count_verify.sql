-- Asset picture, and the asset count's verify step: condition, comment and "wrong location" on each scan.
alter table ops.assets add column if not exists photo_path text;
alter table ops.asset_count_lines add column if not exists wrong_location boolean not null default false;

create or replace view public.assets with (security_invoker = on) as
 select a.id, a.code, a.name, a.name_th, a.category, a.site_id, s.name as site_name, a.location, a.make, a.model, a.serial_no,
    a.installed_on, a.criticality, a.status, a.notes, a.updated_at, a.group_id, g.code as group_code, g.name as group_name,
    a.asset_type, a.unit_id, u.name as unit_name, a.responsible_id, app.person_name(a.responsible_id) as responsible_name,
    a.assigned_to, app.person_name(a.assigned_to) as assigned_name, a.details, a.holds_pd, a.accounting_no, a.photo_path
   from ops.assets a
     join ops.asset_groups g on g.id = a.group_id
     left join ops.sites s on s.id = a.site_id
     left join people.units u on u.id = a.unit_id;

create or replace view public.asset_count_lines with (security_invoker = true) as
 select l.count_id, l.asset_id, a.code as asset_code, a.name as asset_name, l.found, l.condition, l.note,
    app.person_name(l.by_id) as by_name, l.at, l.unexpected, l.wrong_location
   from ops.asset_count_lines l join ops.assets a on a.id = l.asset_id;

-- pictures: private bucket, one folder per asset group; group managers add and replace them, anyone signed in sees them
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('asset-photos', 'asset-photos', false, 5242880, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;
create policy asset_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'asset-photos' and (select app.me()) is not null);
create policy asset_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'asset-photos' and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
              and app.manages_group(((storage.foldername(name))[1])::uuid) and (select app.aal2()));
create policy asset_photos_update on storage.objects for update to authenticated
  using (bucket_id = 'asset-photos' and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
         and app.manages_group(((storage.foldername(name))[1])::uuid) and (select app.aal2()));
create policy asset_photos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'asset-photos' and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
         and app.manages_group(((storage.foldername(name))[1])::uuid) and (select app.aal2()));

create or replace function public.asset_set_photo(p_asset uuid, p_path text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a ops.assets;
begin
  select * into a from ops.assets where id = p_asset for update;
  if not found or app.me() is null then raise exception 'Asset not found.'; end if;
  if not app.manages_group(a.group_id) then raise exception 'Only a manager of this asset''s group can change its picture.' using errcode = '42501'; end if;
  if p_path is not null and (p_path not like a.group_id::text || '/%' or p_path like '%..%') then raise exception 'Bad picture path.'; end if;
  update ops.assets set photo_path = p_path where id = p_asset returning * into a;
  return jsonb_build_object('id', a.id, 'photo_path', a.photo_path);
end $$;
revoke all on function public.asset_set_photo(uuid, text) from public, anon;
grant execute on function public.asset_set_photo(uuid, text) to authenticated;

drop function if exists public.count_mark(uuid, text, boolean, text, text);
create function public.count_mark(p_count uuid, p_asset_code text, p_found boolean default true, p_condition text default null,
  p_note text default null, p_wrong_location boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c ops.asset_counts; a ops.assets; v_code text := upper(trim(p_asset_code)); extra boolean;
begin
  select * into c from ops.asset_counts where id = p_count for update;
  if not found or not app.in_group(c.group_id) then raise exception 'Count not found.'; end if;
  if not ((app.in_group(c.group_id) and app.can('field', 'count.do')) or app.can_run_count(c.group_id)) then
    raise exception 'You can see this count but not scan in it.' using errcode = '42501';
  end if;
  if c.status <> 'open' then raise exception 'This count is closed.'; end if;
  if coalesce(v_code, '') = '' then raise exception 'Scan or type an asset code.'; end if;
  select * into a from ops.assets x where upper(x.code) = v_code;
  if not found then
    if not v_code = any (c.unknown_codes) and cardinality(c.unknown_codes) < 500 then
      update ops.asset_counts set unknown_codes = unknown_codes || left(v_code, 60) where id = c.id;
    end if;
    return jsonb_build_object('asset', v_code, 'unknown', true);
  end if;
  extra := not (a.id = any (c.scope));
  insert into ops.asset_count_lines (count_id, asset_id, found, condition, note, by_id, unexpected, wrong_location)
  values (p_count, a.id, coalesce(p_found, true) or extra, nullif(p_condition, ''), left(nullif(trim(p_note), ''), 500), app.me(), extra,
          coalesce(p_wrong_location, false))
  on conflict (count_id, asset_id) do update set found = excluded.found, condition = excluded.condition, note = excluded.note,
    by_id = excluded.by_id, at = now(), unexpected = excluded.unexpected, wrong_location = excluded.wrong_location;
  return jsonb_build_object('asset', a.code, 'name', a.name, 'found', coalesce(p_found, true), 'unexpected', extra);
end $$;
revoke all on function public.count_mark(uuid, text, boolean, text, text, boolean) from public, anon;
grant execute on function public.count_mark(uuid, text, boolean, text, text, boolean) to authenticated;

create or replace function public.count_detail(p_count uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c ops.asset_counts;
begin
  select * into c from ops.asset_counts where id = p_count;
  if not found or not (app.in_group(c.group_id) or app.can('field', 'count.view')) then raise exception 'Count not found.'; end if;
  return jsonb_build_object(
    'id', c.id, 'ref', c.ref, 'title', c.title, 'status', c.status, 'unknown', to_jsonb(c.unknown_codes),
    'can_scan', app.in_group(c.group_id) and app.can('field', 'count.do'), 'can_close', app.can_run_count(c.group_id),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name, 'location', a.location,
        'make', a.make, 'model', a.model, 'serial_no', a.serial_no, 'photo_path', a.photo_path, 'site_name', s.name,
        'found', l.found, 'at', l.at, 'condition', l.condition, 'note', l.note, 'wrong_location', coalesce(l.wrong_location, false))
        order by a.location nulls last, a.code), '[]'::jsonb)
      from ops.assets a left join ops.sites s on s.id = a.site_id
      left join ops.asset_count_lines l on l.count_id = c.id and l.asset_id = a.id where a.id = any (c.scope)),
    'extra', (select coalesce(jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name, 'location', a.location,
        'make', a.make, 'model', a.model, 'serial_no', a.serial_no, 'photo_path', a.photo_path, 'site_name', s.name,
        'at', l.at, 'condition', l.condition, 'note', l.note, 'wrong_location', l.wrong_location) order by l.at), '[]'::jsonb)
      from ops.asset_count_lines l join ops.assets a on a.id = l.asset_id left join ops.sites s on s.id = a.site_id
      where l.count_id = c.id and l.unexpected));
end $$;
