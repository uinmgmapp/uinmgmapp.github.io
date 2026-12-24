-- The Employee portal shows your supervisor's name (you cannot read their staff record).
create or replace function public.my_supervisor() returns text
language sql stable security definer set search_path = '' as $$
  select s.full_name from people.employees e join people.employees s on s.id = e.supervisor_id where e.id = app.me();
$$;
revoke execute on function public.my_supervisor() from public, anon;
grant execute on function public.my_supervisor() to authenticated;
