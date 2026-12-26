-- Org units move from Admin to HR: HR (or an admin) saves them, with two-step sign-in. The to_egrc and audit triggers on
-- people.units are unchanged, so eGRC still gets every change straight away.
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
create or replace function public.admin_save_unit(p jsonb) returns jsonb
language sql security definer set search_path = '' as $$ select public.hr_save_unit(p); $$;
revoke all on function public.hr_save_unit(jsonb) from public, anon;
grant execute on function public.hr_save_unit(jsonb) to authenticated;
