-- Each unit's document code (DEPT in document numbers, e.g. MAD in CP-MAD-01) moves from HR > Units to
-- Document Center > Settings (user, 26 Dec 2026): HR manages only the org units and chart. The code still lives on
-- people.units, so eGRC keeps getting it through the existing units trigger, and existing numbers do not change.
create or replace function public.dc_unit_codes_save(p jsonb) returns void language plpgsql security definer set search_path = '' as $$
declare x jsonb; c text;
begin
  if not app.dc_admin() then raise exception 'Only a Document Center admin can change document codes.' using errcode = '42501'; end if;
  perform app.need_mfa();
  for x in select * from jsonb_array_elements(coalesce(p, '[]')) loop
    c := nullif(upper(trim(x ->> 'doc_code')), '');
    if c is not null and c !~ '^[A-Z0-9]{1,10}$' then raise exception 'A document code is up to 10 capital letters or numbers (%).', c; end if;
    update people.units set doc_code = c where id = (x ->> 'unit_id')::uuid and doc_code is distinct from c;
  end loop;
  perform audit.write('people.units', 'doc_codes', 'document codes saved', null, p);
end $$;
revoke all on function public.dc_unit_codes_save(jsonb) from public, anon;
grant execute on function public.dc_unit_codes_save(jsonb) to authenticated;

-- HR saves units without touching the document code (a new unit starts with none).
create or replace function public.hr_save_unit(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r people.units; pid uuid := nullif(p->>'parent_id', '')::uuid; x uuid; n int := 0;
begin
  perform app.need_hr();
  if length(trim(coalesce(p->>'name', ''))) = 0 then raise exception 'Give the unit a name.'; end if;
  if length(trim(coalesce(p->>'code', ''))) = 0 then raise exception 'Give the unit a code.'; end if;
  x := pid;
  while x is not null and n < 50 loop
    if x = nullif(p->>'id', '')::uuid then raise exception 'A unit cannot be placed under itself.'; end if;
    select parent_id into x from people.units where id = x; n := n + 1;
  end loop;
  insert into people.units (id, code, name, name_th, parent_id, active, email, description)
  values (coalesce(nullif(p->>'id', '')::uuid, gen_random_uuid()), trim(p->>'code'), trim(p->>'name'), nullif(p->>'name_th', ''),
          pid, coalesce((p->>'active')::boolean, true), nullif(trim(p->>'email'), ''), nullif(p->>'description', ''))
  on conflict (id) do update set code = excluded.code, name = excluded.name, name_th = excluded.name_th,
    parent_id = excluded.parent_id, active = excluded.active, email = excluded.email, description = excluded.description
  returning * into r;
  return to_jsonb(r);
end $$;
