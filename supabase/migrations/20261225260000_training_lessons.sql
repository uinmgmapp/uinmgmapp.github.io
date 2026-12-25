-- Training: lessons. The Training Team builds a course's lesson in sections. Each section has slides (heading, points, an optional picture,
-- and a Thai and English script that is read out), or the lesson is an uploaded video with a stop time per section.
-- A section's quiz questions are a quiz stop: people must answer them right before the lesson goes on. Questions with no section are the final test,
-- which opens only once every quiz stop is passed. The server keeps the right answers; the browser never gets them.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('trn-lessons', 'trn-lessons', false, 52428800,
  array['image/png', 'image/jpeg', 'image/webp', 'audio/mpeg', 'audio/mp4', 'audio/x-m4a', 'audio/wav', 'audio/webm', 'audio/ogg', 'video/mp4', 'video/webm'])
on conflict (id) do nothing;
create policy trn_lesson_read on storage.objects for select to authenticated using (bucket_id = 'trn-lessons' and (select app.me()) is not null);
create policy trn_lesson_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'trn-lessons' and (select app.trn_role()) = 'admin' and coalesce((select auth.jwt()->>'aal'), '') = 'aal2');

create table trn.lessons (
  course_id  uuid primary key references trn.courses(id) on delete cascade,
  id         uuid not null unique default gen_random_uuid(), -- for the audit trail
  mode       text not null default 'slides' check (mode in ('slides', 'video')),
  video_en   text check (video_en ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(mp4|webm)$'),
  video_th   text check (video_th ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(mp4|webm)$'),
  voice_en   boolean not null default true,  -- read the script with the device's voice when a slide has no audio
  voice_th   boolean not null default true,
  updated_by uuid not null references people.employees(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table trn.lesson_sections (
  id         uuid primary key default gen_random_uuid(),
  course_id  uuid not null references trn.lessons(course_id) on delete cascade,
  sort       int not null default 0,
  title      text not null,
  title_th   text,
  stop_en    numeric check (stop_en is null or stop_en >= 0), -- video lessons: seconds into the English video where this section ends
  stop_th    numeric check (stop_th is null or stop_th >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index on trn.lesson_sections (course_id, sort);
create table trn.lesson_slides (
  id         uuid primary key default gen_random_uuid(),
  section_id uuid not null references trn.lesson_sections(id) on delete cascade,
  sort       int not null default 0,
  layout     text not null default 'points' check (layout in ('title', 'points', 'picture', 'quote')),
  heading    text not null default '',
  heading_th text,
  body       text,  -- one point per line
  body_th    text,
  script     text,  -- what is read out
  script_th  text,
  image_path text check (image_path ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(png|jpg|jpeg|webp)$'),
  audio_en   text check (audio_en ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(mp3|m4a|wav|webm|ogg)$'),
  audio_th   text check (audio_th ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(mp3|m4a|wav|webm|ogg)$'),
  audio_en_for text, -- md5 of the script the audio was made for, so the editor can say when the script changed since
  audio_th_for text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index on trn.lesson_slides (section_id, sort);
create table trn.lesson_passes (
  employee_id uuid not null references people.employees(id) on delete cascade,
  section_id  uuid not null references trn.lesson_sections(id) on delete cascade,
  tries       int not null default 1,
  passed_at   timestamptz not null default now(),
  primary key (employee_id, section_id)
);
create table trn.stop_tries (
  employee_id uuid not null references people.employees(id) on delete cascade,
  section_id  uuid not null references trn.lesson_sections(id) on delete cascade,
  tries       int not null default 0,
  primary key (employee_id, section_id)
);

alter table trn.questions add column section_id uuid references trn.lesson_sections(id) on delete set null;
create index on trn.questions (section_id);

create trigger touch before update on trn.lessons for each row execute function app.touch();
create trigger touch before update on trn.lesson_sections for each row execute function app.touch();
create trigger touch before update on trn.lesson_slides for each row execute function app.touch();
create trigger track after insert or update or delete on trn.lessons for each row execute function audit.track();
create trigger track after insert or update or delete on trn.lesson_sections for each row execute function audit.track();
create trigger track after insert or update or delete on trn.lesson_slides for each row execute function audit.track();

alter table trn.lessons enable row level security;
alter table trn.lesson_sections enable row level security;
alter table trn.lesson_slides enable row level security;
alter table trn.lesson_passes enable row level security;
alter table trn.stop_tries enable row level security;
create policy read_lessons on trn.lessons for select to authenticated using ((select app.me()) is not null);
create policy read_lesson_sections on trn.lesson_sections for select to authenticated using ((select app.me()) is not null);
create policy read_lesson_slides on trn.lesson_slides for select to authenticated using ((select app.me()) is not null);
create policy read_lesson_passes on trn.lesson_passes for select to authenticated using (app.trn_sees(employee_id));
grant select on trn.lessons, trn.lesson_sections, trn.lesson_slides, trn.lesson_passes to authenticated;

-- which courses have a lesson, for the course list and the learner's buttons
create view public.trn_lessons with (security_invoker = true) as
  select l.course_id, l.mode,
    (select count(*) from trn.lesson_sections s where s.course_id = l.course_id)::int sections_n,
    (select count(*) from trn.lesson_slides x join trn.lesson_sections s on s.id = x.section_id where s.course_id = l.course_id)::int slides_n,
    (select count(*) from trn.questions q join trn.lesson_sections s on s.id = q.section_id where s.course_id = l.course_id and q.active)::int stop_questions_n,
    l.updated_at
  from trn.lessons l;
grant select on public.trn_lessons to authenticated;

-- the final test counts only questions outside the quiz stops
create or replace function app.trn_question_count(p_course uuid) returns int
language sql stable security definer set search_path = '' as $$ select count(*)::int from trn.questions where course_id = p_course and active and section_id is null; $$;

-- the admin view is re-made so it shows the new column
drop view public.trn_questions_admin;
create view public.trn_questions_admin with (security_invoker = true) as select * from trn.questions;
grant select on public.trn_questions_admin to authenticated;

-- quiz stops the person still has to pass before the final test
create or replace function app.trn_stops_left(p_course uuid, p_emp uuid) returns int
language sql stable security definer set search_path = '' as $$
  select count(*)::int from trn.lesson_sections s
   where s.course_id = p_course and exists (select 1 from trn.questions q where q.section_id = s.id and q.active)
     and not exists (select 1 from trn.lesson_passes p where p.section_id = s.id and p.employee_id = p_emp);
$$;
revoke execute on function app.trn_stops_left(uuid, uuid) from public, anon;

-- may this person open the course's lesson
create or replace function app.trn_may_learn(p_course uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.me() is not null and (app.trn_role() is not null or exists (select 1 from trn.courses c where c.id = p_course and c.active
    and (c.self_paced or exists (select 1 from trn.assignments a where a.course_id = c.id and a.employee_id = app.me()))));
$$;
revoke execute on function app.trn_may_learn(uuid) from public, anon;

-- The lesson as the learner sees it: sections with their slides, how many quiz stop questions each has and whether the person passed it.
create or replace function public.trn_lesson(p_course uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.me(); l trn.lessons;
begin
  if not app.trn_may_learn(p_course) then raise exception 'This lesson is not available to you.'; end if;
  select * into l from trn.lessons where course_id = p_course;
  if l.course_id is null then return null; end if;
  return jsonb_build_object('course_id', l.course_id, 'mode', l.mode, 'video_en', l.video_en, 'video_th', l.video_th, 'voice_en', l.voice_en, 'voice_th', l.voice_th,
    'final_n', app.trn_question_count(p_course), 'updated_at', l.updated_at,
    'sections', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'sort', s.sort, 'title', s.title, 'title_th', s.title_th, 'stop_en', s.stop_en, 'stop_th', s.stop_th,
        'questions_n', (select count(*) from trn.questions q where q.section_id = s.id and q.active),
        'passed', exists (select 1 from trn.lesson_passes p where p.section_id = s.id and p.employee_id = me),
        'slides', coalesce((select jsonb_agg(to_jsonb(x) - 'section_id' - 'created_at' - 'updated_at' order by x.sort) from trn.lesson_slides x where x.section_id = s.id), '[]'::jsonb))
      order by s.sort) from trn.lesson_sections s where s.course_id = p_course), '[]'::jsonb));
end $$;

-- A quiz stop's questions, without the right answers.
create or replace function public.trn_stop_questions(p_section uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare cid uuid;
begin
  select course_id into cid from trn.lesson_sections where id = p_section;
  if cid is null or not app.trn_may_learn(cid) then raise exception 'This lesson is not available to you.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'text', q.text, 'text_th', q.text_th, 'multi', q.multi,
      'options', (select jsonb_agg(jsonb_build_object('key', o->>'key', 'en', o->>'en', 'th', o->>'th')) from jsonb_array_elements(q.options) o)) order by q.sort)
    from trn.questions q where q.section_id = p_section and q.active), '[]'::jsonb);
end $$;

-- Check a quiz stop. Every question must be right to pass; the answer says which were wrong (never the right answers), so people can look again.
create or replace function public.trn_stop_check(p_section uuid, p_answers jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); cid uuid; q trn.questions; given text[]; wrong uuid[] := '{}'; n int := 0; t int;
begin
  select course_id into cid from trn.lesson_sections where id = p_section;
  if cid is null or not app.trn_may_learn(cid) then raise exception 'This lesson is not available to you.'; end if;
  for q in select * from trn.questions where section_id = p_section and active loop
    n := n + 1;
    select coalesce(array_agg(distinct x order by x), '{}') into given from jsonb_array_elements_text(coalesce(p_answers->(q.id::text), '[]'::jsonb)) x;
    if given is distinct from (select array_agg(distinct y order by y) from unnest(q.answer) y) then wrong := wrong || q.id; end if;
  end loop;
  insert into trn.stop_tries (employee_id, section_id, tries) values (me, p_section, 1)
    on conflict (employee_id, section_id) do update set tries = trn.stop_tries.tries + 1 returning tries into t;
  if cardinality(wrong) = 0 then
    insert into trn.lesson_passes (employee_id, section_id, tries) values (me, p_section, t) on conflict do nothing;
  end if;
  return jsonb_build_object('passed', cardinality(wrong) = 0, 'wrong', to_jsonb(wrong), 'total', n, 'stops_left', app.trn_stops_left(cid, me));
end $$;

-- Save a whole lesson: the mode, video files, sections and slides. Sections and slides missing from the list are removed;
-- a removed section's questions are removed too (switched off when someone already answered them in a final test).
create or replace function public.trn_lesson_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(); cid uuid := (p->>'course_id')::uuid; s jsonb; x jsonb; sid uuid; xid uuid; si int := 0; xi int; keep_s uuid[] := '{}'; keep_x uuid[] := '{}';
  pre text := cid::text || '/';
begin
  if not exists (select 1 from trn.courses where id = cid) then raise exception 'Course not found.'; end if;
  if jsonb_typeof(coalesce(p->'sections', '[]'::jsonb)) <> 'array' then raise exception 'Sections must be a list.'; end if;
  if coalesce(p->>'mode', 'slides') not in ('slides', 'video') then raise exception 'Pick slides or video.'; end if;
  if (nullif(p->>'video_en', '') is not null and left(p->>'video_en', length(pre)) <> pre) or (nullif(p->>'video_th', '') is not null and left(p->>'video_th', length(pre)) <> pre) then
    raise exception 'The video file belongs to another course.'; end if;
  insert into trn.lessons (course_id, mode, video_en, video_th, voice_en, voice_th, updated_by)
  values (cid, coalesce(p->>'mode', 'slides'), nullif(p->>'video_en', ''), nullif(p->>'video_th', ''), coalesce((p->>'voice_en')::boolean, true), coalesce((p->>'voice_th')::boolean, true), me)
  on conflict (course_id) do update set mode = excluded.mode, video_en = excluded.video_en, video_th = excluded.video_th, voice_en = excluded.voice_en, voice_th = excluded.voice_th, updated_by = me;
  for s in select * from jsonb_array_elements(coalesce(p->'sections', '[]'::jsonb)) loop
    si := si + 1;
    if coalesce(trim(s->>'title'), '') = '' then raise exception 'Section % needs a title.', si; end if;
    sid := coalesce(nullif(s->>'id', '')::uuid, gen_random_uuid());
    if exists (select 1 from trn.lesson_sections where id = sid and course_id <> cid) then raise exception 'Section % belongs to another course.', si; end if;
    insert into trn.lesson_sections (id, course_id, sort, title, title_th, stop_en, stop_th)
    values (sid, cid, si, trim(s->>'title'), nullif(trim(s->>'title_th'), ''), nullif(s->>'stop_en', '')::numeric, nullif(s->>'stop_th', '')::numeric)
    on conflict (id) do update set sort = excluded.sort, title = excluded.title, title_th = excluded.title_th, stop_en = excluded.stop_en, stop_th = excluded.stop_th;
    keep_s := keep_s || sid; xi := 0;
    for x in select * from jsonb_array_elements(coalesce(s->'slides', '[]'::jsonb)) loop
      xi := xi + 1;
      xid := coalesce(nullif(x->>'id', '')::uuid, gen_random_uuid());
      if exists (select 1 from trn.lesson_slides sl join trn.lesson_sections ss on ss.id = sl.section_id where sl.id = xid and ss.course_id <> cid) then
        raise exception 'Slide % of section % belongs to another course.', xi, si; end if;
      if exists (select 1 from (values (x->>'image_path'), (x->>'audio_en'), (x->>'audio_th')) v(f) where nullif(f, '') is not null and left(f, length(pre)) <> pre) then
        raise exception 'A file on slide % of section % belongs to another course.', xi, si; end if;
      insert into trn.lesson_slides (id, section_id, sort, layout, heading, heading_th, body, body_th, script, script_th, image_path, audio_en, audio_th, audio_en_for, audio_th_for)
      values (xid, sid, xi, coalesce(nullif(x->>'layout', ''), 'points'), coalesce(trim(x->>'heading'), ''), nullif(trim(x->>'heading_th'), ''),
        nullif(trim(x->>'body'), ''), nullif(trim(x->>'body_th'), ''), nullif(trim(x->>'script'), ''), nullif(trim(x->>'script_th'), ''),
        nullif(x->>'image_path', ''), nullif(x->>'audio_en', ''), nullif(x->>'audio_th', ''), nullif(x->>'audio_en_for', ''), nullif(x->>'audio_th_for', ''))
      on conflict (id) do update set section_id = excluded.section_id, sort = excluded.sort, layout = excluded.layout, heading = excluded.heading, heading_th = excluded.heading_th,
        body = excluded.body, body_th = excluded.body_th, script = excluded.script, script_th = excluded.script_th, image_path = excluded.image_path,
        audio_en = excluded.audio_en, audio_th = excluded.audio_th, audio_en_for = excluded.audio_en_for, audio_th_for = excluded.audio_th_for;
      keep_x := keep_x || xid;
    end loop;
  end loop;
  delete from trn.lesson_slides sl using trn.lesson_sections ss where ss.id = sl.section_id and ss.course_id = cid and not (sl.id = any (keep_x));
  update trn.questions q set active = false, section_id = null from trn.lesson_sections ss
   where ss.id = q.section_id and ss.course_id = cid and not (ss.id = any (keep_s)) and exists (select 1 from trn.attempts a where q.id = any (a.question_ids));
  delete from trn.questions q using trn.lesson_sections ss where ss.id = q.section_id and ss.course_id = cid and not (ss.id = any (keep_s));
  delete from trn.lesson_sections where course_id = cid and not (id = any (keep_s));
  return public.trn_lesson(cid);
end $$;

-- Remove a course's lesson (its stop questions go with it, or are switched off when used in a final test).
create or replace function public.trn_lesson_delete(p_course uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn();
begin
  update trn.questions q set active = false, section_id = null from trn.lesson_sections ss
   where ss.id = q.section_id and ss.course_id = p_course and exists (select 1 from trn.attempts a where q.id = any (a.question_ids));
  delete from trn.questions q using trn.lesson_sections ss where ss.id = q.section_id and ss.course_id = p_course;
  delete from trn.lessons where course_id = p_course;
end $$;

-- questions can belong to a section (a quiz stop) of the same course
create or replace function public.trn_question_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(); q trn.questions; qid uuid := nullif(p->>'id', '')::uuid; opts jsonb := p->'options'; ans text[]; keys text[];
  sec uuid := nullif(p->>'section_id', '')::uuid;
begin
  if not exists (select 1 from trn.courses where id = (p->>'course_id')::uuid) then raise exception 'Course not found.'; end if;
  if sec is not null and not exists (select 1 from trn.lesson_sections where id = sec and course_id = (p->>'course_id')::uuid) then raise exception 'Save the lesson first, then add its quiz stop questions.'; end if;
  if coalesce(trim(p->>'text'), '') = '' then raise exception 'Write the question.'; end if;
  if jsonb_typeof(opts) <> 'array' or jsonb_array_length(opts) < 2 or jsonb_array_length(opts) > 8 then raise exception 'Give 2 to 8 answers to choose from.'; end if;
  if exists (select 1 from jsonb_array_elements(opts) o where coalesce(trim(o->>'en'), '') = '' or coalesce(o->>'key', '') = '') then raise exception 'Every answer needs its text.'; end if;
  select array_agg(o->>'key') into keys from jsonb_array_elements(opts) o;
  select array_agg(distinct x) into ans from jsonb_array_elements_text(coalesce(p->'answer', '[]'::jsonb)) x;
  if coalesce(cardinality(ans), 0) = 0 then raise exception 'Tick the right answer.'; end if;
  if not ans <@ keys then raise exception 'The right answer must be one of the answers.'; end if;
  if not coalesce((p->>'multi')::boolean, false) and cardinality(ans) > 1 then raise exception 'Tick one right answer, or allow more than one.'; end if;
  if qid is null then
    insert into trn.questions (course_id, section_id, sort, text, text_th, multi, options, answer, created_by)
    values ((p->>'course_id')::uuid, sec, coalesce(nullif(p->>'sort', '')::int, (select coalesce(max(sort), 0) + 1 from trn.questions where course_id = (p->>'course_id')::uuid)),
      trim(p->>'text'), nullif(trim(p->>'text_th'), ''), coalesce((p->>'multi')::boolean, false), opts, ans, me) returning * into q;
  else
    update trn.questions set text = trim(p->>'text'), text_th = nullif(trim(p->>'text_th'), ''), multi = coalesce((p->>'multi')::boolean, false), options = opts, answer = ans,
      section_id = case when p ? 'section_id' then sec else section_id end,
      sort = coalesce(nullif(p->>'sort', '')::int, sort), active = coalesce((p->>'active')::boolean, active) where id = qid returning * into q;
    if q.id is null then raise exception 'Question not found.'; end if;
  end if;
  return to_jsonb(q);
end $$;

-- The final test uses only questions outside the quiz stops, and opens once every quiz stop of the lesson is passed.
create or replace function public.trn_quiz_start(p_course uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); c trn.courses; a trn.attempts; open_a trn.assignments; used int; qs uuid[]; left_n int;
begin
  if me is null then raise exception 'Sign in first.'; end if;
  select * into c from trn.courses where id = p_course;
  if c.id is null or not c.active then raise exception 'This course is not available.'; end if;
  if app.trn_question_count(c.id) = 0 then raise exception 'This course has no quiz yet.'; end if;
  select * into open_a from trn.assignments where course_id = c.id and employee_id = me and status = 'assigned';
  if open_a.id is null and not c.self_paced then raise exception 'This quiz is only for people who have the course to do.'; end if;
  left_n := app.trn_stops_left(c.id, me);
  if left_n > 0 then raise exception 'Finish the lesson first: % quiz stop(s) still to answer.', left_n; end if;
  select * into a from trn.attempts where course_id = c.id and employee_id = me and submitted_at is null and started_at > now() - interval '2 hours' order by started_at desc limit 1;
  if a.id is null then
    select count(*) into used from trn.attempts where course_id = c.id and employee_id = me and submitted_at is not null and started_at >= coalesce(open_a.created_at, '-infinity');
    if c.max_attempts is not null and used >= c.max_attempts then raise exception 'You have used all % tries. Ask the Training Team.', c.max_attempts; end if;
    select array_agg(id) into qs from (select id from trn.questions where course_id = c.id and active and section_id is null order by random() limit coalesce(c.quiz_size, 100)) x;
    insert into trn.attempts (course_id, employee_id, question_ids) values (c.id, me, qs) returning * into a;
  end if;
  return jsonb_build_object('attempt_id', a.id, 'pass_mark', coalesce(c.pass_mark, 80), 'max_attempts', c.max_attempts,
    'questions', (select jsonb_agg(jsonb_build_object('id', q.id, 'text', q.text, 'text_th', q.text_th, 'multi', q.multi,
        'options', (select jsonb_agg(jsonb_build_object('key', o->>'key', 'en', o->>'en', 'th', o->>'th')) from jsonb_array_elements(q.options) o)) order by u.n)
      from unnest(a.question_ids) with ordinality u(qid, n) join trn.questions q on q.id = u.qid));
end $$;

revoke execute on function public.trn_lesson(uuid), public.trn_stop_questions(uuid), public.trn_stop_check(uuid, jsonb), public.trn_lesson_save(jsonb), public.trn_lesson_delete(uuid) from public, anon;
grant execute on function public.trn_lesson(uuid), public.trn_stop_questions(uuid), public.trn_stop_check(uuid, jsonb), public.trn_lesson_save(jsonb), public.trn_lesson_delete(uuid) to authenticated;

-- Clear data: passes and tries go with training records; lessons go with courses
do $do$
declare d text;
begin
  d := pg_get_functiondef('app.clear_groups()'::regprocedure);
  d := replace(d, $x$array['trn.acks', 'trn.views', 'trn.attempts',$x$, $x$array['trn.acks', 'trn.views', 'trn.lesson_passes', 'trn.stop_tries', 'trn.attempts',$x$);
  d := replace(d, $x$'Training courses, quiz questions, learning paths and resources (files stay in storage)', 'หลักสูตรฝึกอบรม คำถามแบบทดสอบ เส้นทางการเรียนรู้ และแหล่งเรียนรู้ (ไฟล์ยังอยู่ในที่เก็บ)', array['trn.path_courses', 'trn.paths', 'trn.resources', 'trn.questions', 'trn.courses']$x$,
    $x$'Training courses, lessons, quiz questions, learning paths and resources (files stay in storage)', 'หลักสูตรฝึกอบรม บทเรียน คำถามแบบทดสอบ เส้นทางการเรียนรู้ และแหล่งเรียนรู้ (ไฟล์ยังอยู่ในที่เก็บ)', array['trn.path_courses', 'trn.paths', 'trn.resources', 'trn.questions', 'trn.lesson_slides', 'trn.lesson_sections', 'trn.lessons', 'trn.courses']$x$);
  if position('trn.lesson_passes' in d) = 0 or position('trn.lesson_slides' in d) = 0 then raise exception 'clear_groups not changed'; end if;
  execute d;
  d := pg_get_functiondef('app.clear_order()'::regprocedure);
  d := replace(d, $x$'trn.views', 'trn.attempts',$x$, $x$'trn.views', 'trn.lesson_passes', 'trn.stop_tries', 'trn.attempts',$x$);
  d := replace(d, $x$'trn.questions', 'trn.courses',$x$, $x$'trn.questions', 'trn.lesson_slides', 'trn.lesson_sections', 'trn.lessons', 'trn.courses',$x$);
  if position('trn.lesson_passes' in d) = 0 or position('trn.lesson_slides' in d) = 0 then raise exception 'clear_order not changed'; end if;
  execute d;
end $do$;
