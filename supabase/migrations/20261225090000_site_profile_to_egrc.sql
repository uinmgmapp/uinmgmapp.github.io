-- Facility owns the site details (user, 25 Dec): they go to eGRC with the shared site fields, read-only there.
-- Kept in eGRC: landlord (a link to eGRC's third-party register), business processes, and the IS risk on eGRC's map.
create or replace function outbox.site_record(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('kind', 'site', 'id', s.egrc_id, 'core_at', app.iso(greatest(s.updated_at, p.updated_at)),
    'fields', jsonb_build_object('ref', s.code, 'name', s.name, 'stype', coalesce(s.site_type, ''), 'status', s.status,
      'unit', coalesce(u.name, ''), 'address', coalesce(s.address, ''), 'province', coalesce(s.province, ''),
      'postcode', coalesce(s.postcode, ''), 'country', coalesce(s.country, ''),
      'lat', coalesce(s.lat::text, ''), 'lng', coalesce(s.lng::text, ''),
      'criticality', coalesce(p.criticality, ''), 'manager', '', 'description', coalesce(p.description, ''), 'ownership', coalesce(p.ownership, ''),
      'leaseEnd', coalesce(p.lease_end::text, ''), 'area', coalesce(p.floor_area::text, ''), 'floors', coalesce(p.floors, ''),
      'people', coalesce(p.people_count::text, ''), 'hours', coalesce(p.hours, ''), 'measures', to_jsonb(coalesce(p.measures, '{}')),
      'lastDrill', coalesce(p.last_drill::text, ''), 'lastInspection', coalesce(p.last_inspection::text, ''),
      'contacts', coalesce(p.contacts, '[]'), 'notes', coalesce(p.notes, '')),
    'people', case when p.manager_id is null then '{}'::jsonb else jsonb_build_object('manager', outbox.person(p.manager_id)) end)
  from ops.sites s left join people.units u on u.id = s.unit_id left join ops.site_profiles p on p.site_id = s.id where s.id = p_id;
$$;

create or replace function outbox.on_site_profile() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform outbox.push_master(jsonb_build_array(outbox.site_record(new.site_id)));
  return null;
end $$;
create trigger to_egrc after insert or update on ops.site_profiles for each row execute function outbox.on_site_profile();
