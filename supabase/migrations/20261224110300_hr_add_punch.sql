-- Clock-in fixes: HR (or the person's supervisor) adds a missed clock-in or clock-out, with a reason.
create or replace function public.hr_add_punch(p_employee uuid, p_kind text, p_at timestamptz, p_site uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r ops.punches;
begin
  perform app.need_mfa();
  if me is null or not app.manages(p_employee) then raise exception 'Only HR or their supervisor can do this.' using errcode = '42501'; end if;
  if p_employee = me then raise exception 'You cannot add your own entry.' using errcode = '42501'; end if;
  if p_kind not in ('in', 'out') then raise exception 'Choose clock in or clock out.'; end if;
  if p_at is null or p_at > now() then raise exception 'Choose a time in the past.'; end if;
  if nullif(trim(p_reason), '') is null then raise exception 'Give a reason.'; end if;
  insert into ops.punches (id, employee_id, kind, site_id, method, device_time, note)
  values (gen_random_uuid(), p_employee, p_kind, p_site, 'none', p_at, left('Added by ' || app.person_name(me) || ': ' || trim(p_reason), 500))
  returning * into r;
  return to_jsonb(r) - 'lat' - 'lng';
end $$;
revoke execute on function public.hr_add_punch(uuid, text, timestamptz, uuid, text) from public, anon;
grant execute on function public.hr_add_punch(uuid, text, timestamptz, uuid, text) to authenticated;
