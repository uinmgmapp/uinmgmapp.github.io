-- Staff photos for the employee ID card. Private bucket; HR uploads (with two-step sign-in),
-- each person can read only their own photo, HR can read all. File name: <employee id>.jpg
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('staff-photos', 'staff-photos', false, 2097152, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;

create policy staff_photos_read on storage.objects for select to authenticated using (
  bucket_id = 'staff-photos' and (split_part(name, '.', 1) = (select app.me())::text or (select app.is_hr())));
create policy staff_photos_insert on storage.objects for insert to authenticated with check (
  bucket_id = 'staff-photos' and (select app.is_hr()) and (select app.aal2()));
create policy staff_photos_update on storage.objects for update to authenticated using (
  bucket_id = 'staff-photos' and (select app.is_hr()) and (select app.aal2()));
create policy staff_photos_delete on storage.objects for delete to authenticated using (
  bucket_id = 'staff-photos' and (select app.is_hr()) and (select app.aal2()));

alter table people.employees add column photo_path text;

create or replace view public.employees with (security_invoker = on) as
  select id, employee_no, full_name, full_name_th, email, phone, unit_id, "position", supervisor_id, status, joined_on, left_on,
         (user_id is not null) as has_account, employment_type, probation_end, contract_end, site_id, nickname, photo_path
  from people.employees e;

-- HR records (or clears) the photo after uploading it
create or replace function public.hr_set_photo(p_employee uuid, p_path text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_hr();
begin
  if p_path is not null and p_path <> p_employee::text || '.jpg' then raise exception 'Unexpected photo name.'; end if;
  update people.employees set photo_path = p_path where id = p_employee;
end $$;
revoke execute on function public.hr_set_photo(uuid, text) from public, anon;
grant execute on function public.hr_set_photo(uuid, text) to authenticated;
