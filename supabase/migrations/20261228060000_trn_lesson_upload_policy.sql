-- Lesson pictures: the upload rule checked only a code sign-in, so people whose second step was a passkey or phone approval were refused.
-- Use the same second-step check as every other upload (app.aal2: code, passkey or phone approval).
drop policy if exists trn_lesson_insert on storage.objects;
create policy trn_lesson_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'trn-lessons' and (select app.can('training', 'lesson.edit')) and (select app.aal2()));
