-- HR > Settings: probation length (days), used to fill Probation ends from Start date.
create or replace function public.hr_settings() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when not app.is_hr() then '{}'::jsonb else
    jsonb_build_object('hr.probation_days', 119)
    || coalesce((select jsonb_object_agg(s.key, s.value) from app.settings s where s.key like 'hr.%'), '{}'::jsonb) end;
$$;

create or replace function public.hr_settings_save(p_key text, p_value jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr(); v jsonb;
begin
  if p_key = 'hr.probation_days' then
    if jsonb_typeof(p_value) <> 'number' or (p_value::text)::int not between 1 and 365 then raise exception 'Probation must be 1 to 365 days.'; end if;
    v := to_jsonb((p_value::text)::int);
  else
    raise exception 'Unknown setting.';
  end if;
  insert into app.settings (key, value, updated_by) values (p_key, v, me)
  on conflict (key) do update set value = excluded.value, updated_by = me, updated_at = now();
  return public.hr_settings();
end $$;

revoke execute on function public.hr_settings(), public.hr_settings_save(text, jsonb) from public, anon;
grant execute on function public.hr_settings(), public.hr_settings_save(text, jsonb) to authenticated;

-- dates on a person record must have a real year (a half-typed year like 0002 is refused)
alter table people.employees add constraint employee_dates_have_real_year check (
  (joined_on is null or joined_on between '1950-01-01' and '2200-12-31') and
  (probation_end is null or probation_end between '1950-01-01' and '2200-12-31') and
  (contract_end is null or contract_end between '1950-01-01' and '2200-12-31') and
  (left_on is null or left_on between '1950-01-01' and '2200-12-31'));
