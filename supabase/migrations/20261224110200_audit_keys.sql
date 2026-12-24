-- audit trail key for tables without an id column (holidays by day, allowances by person/year/type)
create or replace function audit.track() returns trigger
language plpgsql security definer set search_path = '' as $$
declare j jsonb; k text;
begin
  j := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
  k := case
    when tg_table_name = 'access' then (j ->> 'employee_id') || '/' || (j ->> 'platform')
    when tg_table_name = 'leave_allowances' then (j ->> 'employee_id') || '/' || (j ->> 'year') || '/' || (j ->> 'leave_type')
    else coalesce(j ->> 'id', j ->> 'key', j ->> 'day', j ->> 'code') end;
  perform audit.write(tg_table_schema || '.' || tg_table_name, k, lower(tg_op),
    case when tg_op = 'INSERT' then null else to_jsonb(old) end,
    case when tg_op = 'DELETE' then null else to_jsonb(new) end);
  return coalesce(new, old);
end $$;
