-- Asset tag stickers as eGRC drew them (user, Dec 24 22:02 Bangkok: "Bring back the asset tag settings (and design)
-- to core asset module"). Two stickers: the asset tag (asset number) and the accounting tag (accounting number,
-- a new field). Design in app.settings 'assets.label': logo (standard or an uploaded picture), company name, QR code,
-- and a coloured band with text on each sticker. The QR code holds only the number, like the stickers on devices.

alter table ops.assets add column if not exists accounting_no text;
create index if not exists assets_accounting_no on ops.assets (upper(accounting_no)) where accounting_no is not null;

create or replace view public.assets with (security_invoker = on) as
  select a.id, a.code, a.name, a.name_th, a.category, a.site_id, s.name as site_name, a.location, a.make, a.model, a.serial_no,
         a.installed_on, a.criticality, a.status, a.notes, a.updated_at, a.group_id, g.code as group_code, g.name as group_name,
         a.asset_type, a.unit_id, u.name as unit_name, a.responsible_id, app.person_name(a.responsible_id) as responsible_name,
         a.assigned_to, app.person_name(a.assigned_to) as assigned_name, a.details, a.holds_pd, a.accounting_no
  from ops.assets a join ops.asset_groups g on g.id = a.group_id
  left join ops.sites s on s.id = a.site_id left join people.units u on u.id = a.unit_id;

-- accounting number saved with the rest of the asset
create or replace function public.asset_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r ops.assets; old ops.assets; g ops.asset_groups; d jsonb := '{}'::jsonb; f jsonb; v jsonb; c text; acc text;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  select * into g from ops.asset_groups where id = (p->>'group_id')::uuid and active;
  if not found then raise exception 'Choose an asset group.'; end if;
  if not app.manages_group(g.id) then raise exception 'Only a manager of % can add or change its assets.', g.name using errcode = '42501'; end if;
  if nullif(p->>'id', '') is not null then
    select * into old from ops.assets where id = (p->>'id')::uuid for update;
    if found and not app.manages_group(old.group_id) then raise exception 'This asset belongs to another team.' using errcode = '42501'; end if;
  end if;
  for f in select * from jsonb_array_elements(g.fields) loop
    v := (p->'details') -> (f->>'key');
    if v is not null and v <> 'null'::jsonb and v <> '""'::jsonb then d := d || jsonb_build_object(f->>'key', v); end if;
  end loop;
  acc := nullif(upper(trim(coalesce(p->>'accounting_no', ''))), '');
  if acc is not null and length(acc) > 40 then raise exception 'The accounting number has 40 characters at most.'; end if;
  c := upper(trim(coalesce(p->>'code', '')));
  if c = '' and old.id is not null then c := old.code; end if;
  if c = '' then
    perform pg_advisory_xact_lock(hashtext('asset-code'));
    c := app.next_asset_code(g.id, nullif(p->>'asset_type', ''), nullif(p->>'unit_id', '')::uuid);
  end if;
  insert into ops.assets (id, code, name, name_th, category, group_id, asset_type, site_id, unit_id, location, make, model, serial_no,
                          installed_on, criticality, status, notes, responsible_id, details, holds_pd, accounting_no)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), c, trim(p->>'name'), nullif(p->>'name_th', ''),
          coalesce(nullif(p->>'asset_type', ''), 'General'), g.id, nullif(p->>'asset_type', ''), nullif(p->>'site_id', '')::uuid,
          nullif(p->>'unit_id', '')::uuid, nullif(p->>'location', ''), nullif(p->>'make', ''), nullif(p->>'model', ''),
          nullif(p->>'serial_no', ''), nullif(p->>'installed_on', '')::date, coalesce(nullif(p->>'criticality', ''), 'medium'),
          coalesce(nullif(p->>'status', ''), 'active'), nullif(p->>'notes', ''), nullif(p->>'responsible_id', '')::uuid, d,
          coalesce((p->>'holds_pd')::boolean, false), acc)
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th, category = excluded.category,
    group_id = excluded.group_id, asset_type = excluded.asset_type, site_id = excluded.site_id, unit_id = excluded.unit_id,
    location = excluded.location, make = excluded.make, model = excluded.model, serial_no = excluded.serial_no,
    installed_on = excluded.installed_on, criticality = excluded.criticality, status = excluded.status, notes = excluded.notes,
    responsible_id = excluded.responsible_id, details = excluded.details, holds_pd = excluded.holds_pd, accounting_no = excluded.accounting_no
  returning * into r;
  return to_jsonb(r);
end $$;

-- scanning either sticker finds the asset
create or replace function public.asset_lookup(p_code text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare a ops.assets; s ops.sites;
begin
  if app.me() is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  select * into a from ops.assets where upper(code) = upper(trim(p_code));
  if not found then
    select * into a from ops.assets where upper(accounting_no) = upper(trim(p_code)) order by status = 'retired', updated_at desc limit 1;
  end if;
  if a.id is null then return null; end if;
  select * into s from ops.sites where id = a.site_id;
  return jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name, 'name_th', a.name_th, 'site_id', a.site_id,
    'site_name', s.name, 'mine', app.in_group(a.group_id) or coalesce(a.assigned_to = app.me(), false), 'status', a.status);
end $$;

-- the sticker design
create or replace function public.assets_settings_save(p_key text, p_value jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); v jsonb; b text;
begin
  if p_key = 'assets.classes' then
    if jsonb_typeof(p_value) <> 'array' then raise exception 'Classes must be a list.'; end if;
    select jsonb_agg(distinct x) into v from (select trim(x) x from jsonb_array_elements_text(p_value) x where trim(x) <> ''
                                              union select 'Other') s;
  elsif p_key = 'assets.handover' then
    if coalesce((p_value->>'days')::int, 0) not between 1 and 90 then raise exception 'Days to answer must be 1 to 90.'; end if;
    if coalesce(p_value->>'policy_url', '') <> '' and p_value->>'policy_url' !~ '^https://' then raise exception 'The policy link must start with https://'; end if;
    if coalesce(trim(p_value->>'statement'), '') = '' then raise exception 'Write what people confirm.'; end if;
    v := jsonb_build_object('on', coalesce((p_value->>'on')::boolean, true), 'days', (p_value->>'days')::int,
      'policy_url', coalesce(p_value->>'policy_url', ''), 'statement', trim(p_value->>'statement'),
      'statement_th', coalesce(trim(p_value->>'statement_th'), ''));
  elsif p_key = 'assets.label' then
    foreach b in array array['band_color', 'acc_color'] loop
      if coalesce(p_value->>b, '#000000') !~ '^#[0-9a-fA-F]{6}$' then raise exception 'Choose a colour like #000000.'; end if;
    end loop;
    if coalesce(p_value->>'logo_img', '') <> '' and (p_value->>'logo_img' !~ '^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/=]+$' or length(p_value->>'logo_img') > 92000) then
      raise exception 'The logo picture could not be used. Choose a PNG, JPG or SVG file.'; end if;
    if length(coalesce(p_value->>'band_text', '')) > 10 or length(coalesce(p_value->>'acc_text', '')) > 10 then
      raise exception 'The text on a band has 10 characters at most.'; end if;
    v := jsonb_build_object(
      'logo', coalesce((p_value->>'logo')::boolean, true), 'logo_img', coalesce(p_value->>'logo_img', ''),
      'org', coalesce((p_value->>'org')::boolean, true), 'org_text', left(coalesce(trim(p_value->>'org_text'), ''), 40),
      'qr', coalesce((p_value->>'qr')::boolean, true),
      'band', coalesce((p_value->>'band')::boolean, true), 'band_text', coalesce(trim(p_value->>'band_text'), ''),
      'band_color', coalesce(p_value->>'band_color', '#000000'),
      'acc_band', coalesce((p_value->>'acc_band')::boolean, false), 'acc_text', coalesce(trim(p_value->>'acc_text'), 'ACC'),
      'acc_color', coalesce(p_value->>'acc_color', '#000000'));
  else
    raise exception 'Unknown setting.';
  end if;
  insert into app.settings (key, value, updated_by) values (p_key, v, me)
  on conflict (key) do update set value = excluded.value, updated_by = me, updated_at = now();
  return public.assets_settings();
end $$;
