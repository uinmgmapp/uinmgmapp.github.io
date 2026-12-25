-- Platform access: allow the Training and Project Management platforms (Training was missing, so its roles could not be given).
alter table people.access drop constraint access_platform_check;
alter table people.access add constraint access_platform_check check (platform = any (array['portal', 'field', 'assets', 'it', 'procurement', 'bizdev', 'admin', 'hr', 'employee', 'facility', 'training', 'projects']));
