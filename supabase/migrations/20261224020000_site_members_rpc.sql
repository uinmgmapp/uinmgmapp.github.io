-- Admin: list who is assigned to a site.
create or replace function public.admin_site_members(p_site uuid) returns table (employee_id uuid)
language plpgsql security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return query select m.employee_id from ops.site_members m where m.site_id = p_site;
end $$;
revoke execute on function public.admin_site_members(uuid) from public, anon;
grant execute on function public.admin_site_members(uuid) to authenticated;
