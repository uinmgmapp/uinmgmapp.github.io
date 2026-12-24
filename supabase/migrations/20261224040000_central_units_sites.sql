-- =====================================================================
-- Units and sites are managed here, in the Application Portal Admin page.
-- Every change is sent at once to eGRC (database function
-- egrc_core_sync there), signed with a shared secret kept in Vault on both
-- sides under the name core_sync_secret. A full resend runs every night,
-- so a missed send is repaired by the next morning.
--
-- Fields core owns and sends to eGRC
--   unit: code, name, parent, email, description, docCode
--   site: ref, name, stype, status, unit, address, province, postcode,
--         country, lat, lng
-- eGRC keeps editing its own fields (unit head, site criticality, lease...).
-- =====================================================================

create extension if not exists pg_net;

-- ---------- units ----------
alter table people.units
  add column egrc_id     text unique,
  add column email       text,
  add column description text,
  add column doc_code    text,
  add column updated_at  timestamptz not null default now();

-- ---------- sites ----------
alter table ops.sites
  add column egrc_id    text unique,
  add column unit_id    uuid references people.units(id) on delete set null,
  add column site_type  text,
  add column status     text not null default 'Active'
             check (status in ('Active', 'Planned', 'Under renovation', 'Closed')),
  add column address    text,
  add column province   text,
  add column postcode   text,
  add column country    text default 'Thailand',
  add column updated_at timestamptz not null default now();
create index on ops.sites (unit_id);

-- eGRC id for records made here, and active follows status for sites
create or replace function app.master_defaults() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.egrc_id is null then new.egrc_id := 'c' || replace(new.id::text, '-', ''); end if;
  if tg_table_name = 'sites' then new.active := new.status in ('Active', 'Under renovation'); end if;
  new.updated_at := now();
  return new;
end $$;
create trigger master_defaults before insert or update on people.units for each row execute function app.master_defaults();
create trigger master_defaults before insert or update on ops.sites   for each row execute function app.master_defaults();
create trigger track after insert or update or delete on people.units for each row execute function audit.track();

-- ---------- what eGRC receives ----------
create or replace function app.iso(t timestamptz) returns text
language sql immutable set search_path = '' as $$
  select to_char(t at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"');
$$;

create or replace function outbox.unit_record(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('kind', 'unit', 'id', u.egrc_id, 'core_at', app.iso(u.updated_at),
    'fields', jsonb_build_object('code', coalesce(u.code, ''), 'name', u.name, 'parent', coalesce(p.egrc_id, ''),
      'email', coalesce(u.email, ''), 'description', coalesce(u.description, ''), 'docCode', coalesce(u.doc_code, '')))
  from people.units u left join people.units p on p.id = u.parent_id where u.id = p_id;
$$;

create or replace function outbox.site_record(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('kind', 'site', 'id', s.egrc_id, 'core_at', app.iso(s.updated_at),
    'fields', jsonb_build_object('ref', s.code, 'name', s.name, 'stype', coalesce(s.site_type, ''), 'status', s.status,
      'unit', coalesce(u.name, ''), 'address', coalesce(s.address, ''), 'province', coalesce(s.province, ''),
      'postcode', coalesce(s.postcode, ''), 'country', coalesce(s.country, ''),
      'lat', coalesce(s.lat::text, ''), 'lng', coalesce(s.lng::text, '')))
  from ops.sites s left join people.units u on u.id = s.unit_id where s.id = p_id;
$$;

-- Sends records to eGRC. The request leaves only when this transaction commits.
create or replace function outbox.push_master(p_records jsonb) returns bigint
language plpgsql security definer set search_path = '' as $$
declare secret text; body text; rid bigint;
begin
  if p_records is null or jsonb_array_length(p_records) = 0 then return null; end if;
  select s.decrypted_secret into secret from vault.decrypted_secrets s where s.name = 'core_sync_secret';
  if secret is null then return null; end if;   -- not set up yet
  body := jsonb_build_object('ts', floor(extract(epoch from now()))::bigint, 'records', p_records)::text;
  select net.http_post(
    url := 'https://zvmqgtfsictryhihveta.supabase.co/rest/v1/rpc/egrc_core_sync',
    body := jsonb_build_object('p_body', body, 'p_sig', encode(extensions.hmac(body, secret, 'sha256'), 'hex')),
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'apikey', 'sb_publishable_3dF9bBAaI1UssXK_TlQBTQ_yq1yDYcf'),
    timeout_milliseconds := 10000) into rid;
  return rid;
end $$;

create or replace function outbox.on_master() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform outbox.push_master(jsonb_build_array(
    case when tg_table_name = 'units' then outbox.unit_record(new.id) else outbox.site_record(new.id) end));
  return null;
end $$;
create trigger to_egrc after insert or update on people.units for each row execute function outbox.on_master();
create trigger to_egrc after insert or update on ops.sites   for each row execute function outbox.on_master();

-- Sends every unit (parents first) and every site.
create or replace function outbox.push_all_master() returns integer
language plpgsql security definer set search_path = '' as $$
declare recs jsonb;
begin
  with recursive tree as (
    select u.id, 0 as depth from people.units u where u.parent_id is null
    union all select c.id, t.depth + 1 from people.units c join tree t on c.parent_id = t.id where t.depth < 20)
  select coalesce(jsonb_agg(outbox.unit_record(id) order by depth), '[]'::jsonb) into recs from tree;
  perform outbox.push_master(recs);
  select coalesce(jsonb_agg(outbox.site_record(id) order by code), '[]'::jsonb) into recs from ops.sites;
  perform outbox.push_master(recs);
  return (select count(*) from people.units) + (select count(*) from ops.sites);
end $$;

select cron.schedule('resend-units-sites-to-egrc', '30 22 * * *', $$select outbox.push_all_master()$$);  -- 05:30 Bangkok

-- ---------- views (new columns at the end) ----------
create or replace view public.units with (security_invoker = on) as
  select id, code, name, name_th, parent_id, active, email, description, doc_code, updated_at from people.units;
create or replace view public.sites with (security_invoker = on) as
  select id, code, name, name_th, lat, lng, radius_m, active, unit_id, site_type, status, address, province,
         postcode, country, updated_at from ops.sites;
grant select (id, code, name, name_th, lat, lng, radius_m, active, created_at, unit_id, site_type, status, address,
              province, postcode, country, updated_at) on ops.sites to authenticated;

-- ---------- admin functions ----------
create or replace function public.admin_save_unit(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r people.units; pid uuid := nullif(p->>'parent_id', '')::uuid; x uuid; n int := 0;
begin
  perform app.need_admin();
  if length(trim(coalesce(p->>'name', ''))) = 0 then raise exception 'Give the unit a name.'; end if;
  if length(trim(coalesce(p->>'code', ''))) = 0 then raise exception 'Give the unit a code.'; end if;
  -- a unit cannot sit under itself
  x := pid;
  while x is not null and n < 50 loop
    if x = nullif(p->>'id', '')::uuid then raise exception 'A unit cannot be placed under itself.'; end if;
    select parent_id into x from people.units where id = x; n := n + 1;
  end loop;
  insert into people.units (id, code, name, name_th, parent_id, active, email, description, doc_code)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), trim(p->>'code'), trim(p->>'name'), nullif(p->>'name_th', ''),
          pid, coalesce((p->>'active')::boolean, true), nullif(trim(p->>'email'), ''), nullif(p->>'description', ''),
          nullif(trim(p->>'doc_code'), ''))
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th,
    parent_id = excluded.parent_id, active = excluded.active, email = excluded.email,
    description = excluded.description, doc_code = excluded.doc_code
  returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.admin_save_site(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r ops.sites;
begin
  perform app.need_admin();
  if length(trim(coalesce(p->>'name', ''))) = 0 then raise exception 'Give the site a name.'; end if;
  insert into ops.sites (id, code, name, name_th, lat, lng, radius_m, unit_id, site_type, status, address, province,
                         postcode, country)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()),
          coalesce(nullif(upper(trim(p->>'code')), ''),
                   'SITE-' || lpad((coalesce((select max(substring(code from '^SITE-(\d+)$')::int) from ops.sites), 0) + 1)::text, 3, '0')),
          trim(p->>'name'), nullif(p->>'name_th', ''),
          nullif(p->>'lat', '')::double precision, nullif(p->>'lng', '')::double precision,
          coalesce(nullif(p->>'radius_m', '')::integer, 150), nullif(p->>'unit_id', '')::uuid,
          nullif(p->>'site_type', ''), coalesce(nullif(p->>'status', ''), 'Active'), nullif(p->>'address', ''),
          nullif(p->>'province', ''), nullif(p->>'postcode', ''), coalesce(nullif(p->>'country', ''), 'Thailand'))
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th,
    lat = excluded.lat, lng = excluded.lng, radius_m = excluded.radius_m, unit_id = excluded.unit_id,
    site_type = excluded.site_type, status = excluded.status, address = excluded.address,
    province = excluded.province, postcode = excluded.postcode, country = excluded.country
  returning * into r;
  return to_jsonb(r) - 'gate_code';
end $$;

-- Resend everything now, and see how recent sends went.
create or replace function public.admin_resend_to_egrc() returns integer
language plpgsql security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return outbox.push_all_master();
end $$;

create or replace function public.admin_egrc_sync_status() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return (select jsonb_build_object(
    'sent', count(*),
    'failed', count(*) filter (where r.status_code is distinct from 200),
    'last_at', max(r.created),
    'last_error', (select coalesce(x.error_msg, left(x.content, 300)) from net._http_response x
                    where x.status_code is distinct from 200 order by x.created desc limit 1))
    from net._http_response r where r.created > now() - interval '6 hours');
end $$;

revoke execute on function app.master_defaults(), app.iso(timestamptz), outbox.unit_record(uuid), outbox.site_record(uuid),
  outbox.push_master(jsonb), outbox.on_master(), outbox.push_all_master() from public, anon, authenticated;
revoke execute on function public.admin_resend_to_egrc(), public.admin_egrc_sync_status() from public, anon;
grant execute on function public.admin_resend_to_egrc(), public.admin_egrc_sync_status() to authenticated;
