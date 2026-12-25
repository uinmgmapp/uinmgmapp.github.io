-- Training part 4: self-learning and quizzes. A course can have a reading (PDF) and a video link, and a quiz.
-- People open the material and take the quiz themselves; the server marks it, so the right answers are never sent to the browser.
-- A pass finishes their training for the course (or adds a finished record), and they can print a certificate.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('trn-materials', 'trn-materials', false, 52428800, array['application/pdf'])
on conflict (id) do nothing;
create policy trn_mat_read on storage.objects for select to authenticated using (bucket_id = 'trn-materials' and (select app.me()) is not null);
create policy trn_mat_insert on storage.objects for insert to authenticated with check (bucket_id = 'trn-materials' and (select app.trn_role()) = 'admin');

alter table trn.courses
  add column material_path text check (material_path ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.pdf$'),
  add column self_paced boolean not null default false,
  add column quiz_size int check (quiz_size is null or quiz_size between 1 and 100),
  add column max_attempts int check (max_attempts is null or max_attempts between 1 and 20);

create table trn.questions (
  id         uuid primary key default gen_random_uuid(),
  course_id  uuid not null references trn.courses(id) on delete cascade,
  sort       int not null default 0,
  text       text not null,
  text_th    text,
  multi      boolean not null default false,
  options    jsonb not null check (jsonb_typeof(options) = 'array' and jsonb_array_length(options) between 2 and 8),
  answer     text[] not null check (cardinality(answer) >= 1),
  active     boolean not null default true,
  created_by uuid not null references people.employees(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index on trn.questions (course_id, sort);
create table trn.attempts (
  id            uuid primary key default gen_random_uuid(),
  course_id     uuid not null references trn.courses(id) on delete cascade,
  employee_id   uuid not null references people.employees(id) on delete cascade,
  question_ids  uuid[] not null,
  answers       jsonb,
  score         int,
  passed        boolean,
  started_at    timestamptz not null default now(),
  submitted_at  timestamptz
);
create index on trn.attempts (employee_id, course_id);
create trigger touch before update on trn.questions for each row execute function app.touch();
create trigger track after insert or update or delete on trn.questions for each row execute function audit.track();
create trigger track after insert or update on trn.attempts for each row execute function audit.track();

alter table trn.questions enable row level security;
alter table trn.attempts enable row level security;
-- only the Training Team reads questions directly, and never through a view that shows answers to others
create policy read_questions on trn.questions for select to authenticated using ((select app.trn_role()) = 'admin');
create policy read_attempts on trn.attempts for select to authenticated using (app.trn_sees(employee_id));
grant select on trn.questions to authenticated;
grant select (id, course_id, employee_id, score, passed, started_at, submitted_at) on trn.attempts to authenticated;

create or replace function app.trn_question_count(p_course uuid) returns int
language sql stable security definer set search_path = '' as $$ select count(*)::int from trn.questions where course_id = p_course and active; $$;
revoke execute on function app.trn_question_count(uuid) from public, anon;
grant execute on function app.trn_question_count(uuid) to authenticated;

-- course list gains the material and quiz facts (re-made because the column list changed)
drop view public.trn_courses;
create view public.trn_courses with (security_invoker = true) as
  select c.*,
    (select count(*) from trn.assignments a where a.course_id = c.id and a.status = 'assigned')::int open_n,
    (select count(*) from trn.assignments a where a.course_id = c.id and a.status = 'assigned' and a.due_on < (now() at time zone 'Asia/Bangkok')::date)::int overdue_n,
    (select count(*) from trn.assignments a where a.course_id = c.id and a.status = 'done')::int done_n,
    (select count(*) from trn.rules r where r.course_id = c.id and r.active)::int rules_n,
    app.trn_question_count(c.id) questions_n
  from trn.courses c;
grant select on public.trn_courses to authenticated;

create or replace function public.trn_course_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(); c trn.courses; cid uuid := nullif(p->>'id', '')::uuid; mat text := nullif(p->>'material_path', '');
begin
  if coalesce(trim(p->>'title'), '') = '' then raise exception 'Give the course a name.'; end if;
  if exists (select 1 from trn.courses x where lower(x.title) = lower(trim(p->>'title')) and x.id is distinct from cid) then raise exception 'A course with this name already exists.'; end if;
  if nullif(trim(p->>'link'), '') is not null and trim(p->>'link') !~* '^https://' then raise exception 'The link must start with https://'; end if;
  if mat is not null and (cid is null or mat !~ ('^' || cid::text || '/')) then raise exception 'Save the course first, then attach the reading.'; end if;
  if cid is null then
    insert into trn.courses (title, title_th, kind, category, description, link, hours, provider, pass_mark, self_paced, quiz_size, max_attempts, created_by)
    values (trim(p->>'title'), nullif(trim(p->>'title_th'), ''), coalesce(nullif(p->>'kind', ''), 'classroom'), coalesce(nullif(p->>'category', ''), 'skills'),
      nullif(trim(p->>'description'), ''), nullif(trim(p->>'link'), ''), nullif(p->>'hours', '')::numeric, nullif(trim(p->>'provider'), ''), nullif(p->>'pass_mark', '')::int,
      coalesce((p->>'self_paced')::boolean, false), nullif(p->>'quiz_size', '')::int, nullif(p->>'max_attempts', '')::int, me)
    returning * into c;
  else
    update trn.courses set title = trim(p->>'title'), title_th = nullif(trim(p->>'title_th'), ''), kind = coalesce(nullif(p->>'kind', ''), kind),
      category = coalesce(nullif(p->>'category', ''), category), description = nullif(trim(p->>'description'), ''), link = nullif(trim(p->>'link'), ''),
      hours = nullif(p->>'hours', '')::numeric, provider = nullif(trim(p->>'provider'), ''), pass_mark = nullif(p->>'pass_mark', '')::int,
      active = coalesce((p->>'active')::boolean, active), self_paced = coalesce((p->>'self_paced')::boolean, self_paced),
      quiz_size = nullif(p->>'quiz_size', '')::int, max_attempts = nullif(p->>'max_attempts', '')::int,
      material_path = case when coalesce((p->>'remove_material')::boolean, false) then null else coalesce(mat, material_path) end
     where id = cid returning * into c;
    if c.id is null then raise exception 'Course not found.'; end if;
  end if;
  return to_jsonb(c);
end $$;

create or replace function public.trn_question_save(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn(); q trn.questions; qid uuid := nullif(p->>'id', '')::uuid; opts jsonb := p->'options'; ans text[]; keys text[];
begin
  if not exists (select 1 from trn.courses where id = (p->>'course_id')::uuid) then raise exception 'Course not found.'; end if;
  if coalesce(trim(p->>'text'), '') = '' then raise exception 'Write the question.'; end if;
  if jsonb_typeof(opts) <> 'array' or jsonb_array_length(opts) < 2 or jsonb_array_length(opts) > 8 then raise exception 'Give 2 to 8 answers to choose from.'; end if;
  if exists (select 1 from jsonb_array_elements(opts) o where coalesce(trim(o->>'en'), '') = '' or coalesce(o->>'key', '') = '') then raise exception 'Every answer needs its text.'; end if;
  select array_agg(o->>'key') into keys from jsonb_array_elements(opts) o;
  select array_agg(distinct x) into ans from jsonb_array_elements_text(coalesce(p->'answer', '[]'::jsonb)) x;
  if coalesce(cardinality(ans), 0) = 0 then raise exception 'Tick the right answer.'; end if;
  if not ans <@ keys then raise exception 'The right answer must be one of the answers.'; end if;
  if not coalesce((p->>'multi')::boolean, false) and cardinality(ans) > 1 then raise exception 'Tick one right answer, or allow more than one.'; end if;
  if qid is null then
    insert into trn.questions (course_id, sort, text, text_th, multi, options, answer, created_by)
    values ((p->>'course_id')::uuid, coalesce(nullif(p->>'sort', '')::int, (select coalesce(max(sort), 0) + 1 from trn.questions where course_id = (p->>'course_id')::uuid)),
      trim(p->>'text'), nullif(trim(p->>'text_th'), ''), coalesce((p->>'multi')::boolean, false), opts, ans, me) returning * into q;
  else
    update trn.questions set text = trim(p->>'text'), text_th = nullif(trim(p->>'text_th'), ''), multi = coalesce((p->>'multi')::boolean, false), options = opts, answer = ans,
      sort = coalesce(nullif(p->>'sort', '')::int, sort), active = coalesce((p->>'active')::boolean, active) where id = qid returning * into q;
    if q.id is null then raise exception 'Question not found.'; end if;
  end if;
  return to_jsonb(q);
end $$;

create or replace function public.trn_question_delete(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn();
begin
  -- questions used in an attempt are kept (switched off) so old scores still make sense
  if exists (select 1 from trn.attempts where p_id = any (question_ids)) then update trn.questions set active = false where id = p_id;
  else delete from trn.questions where id = p_id; end if;
end $$;

-- Start a quiz: the questions in a random order (a random set when the course sets a size), without the right answers.
-- An unfinished attempt from the last two hours is picked up again.
create or replace function public.trn_quiz_start(p_course uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); c trn.courses; a trn.attempts; open_a trn.assignments; used int; qs uuid[];
begin
  if me is null then raise exception 'Sign in first.'; end if;
  select * into c from trn.courses where id = p_course;
  if c.id is null or not c.active then raise exception 'This course is not available.'; end if;
  if app.trn_question_count(c.id) = 0 then raise exception 'This course has no quiz yet.'; end if;
  select * into open_a from trn.assignments where course_id = c.id and employee_id = me and status = 'assigned';
  if open_a.id is null and not c.self_paced then raise exception 'This quiz is only for people who have the course to do.'; end if;
  select * into a from trn.attempts where course_id = c.id and employee_id = me and submitted_at is null and started_at > now() - interval '2 hours' order by started_at desc limit 1;
  if a.id is null then
    select count(*) into used from trn.attempts where course_id = c.id and employee_id = me and submitted_at is not null and started_at >= coalesce(open_a.created_at, '-infinity');
    if c.max_attempts is not null and used >= c.max_attempts then raise exception 'You have used all % tries. Ask the Training Team.', c.max_attempts; end if;
    select array_agg(id) into qs from (select id from trn.questions where course_id = c.id and active order by random() limit coalesce(c.quiz_size, 100)) x;
    insert into trn.attempts (course_id, employee_id, question_ids) values (c.id, me, qs) returning * into a;
  end if;
  return jsonb_build_object('attempt_id', a.id, 'pass_mark', coalesce(c.pass_mark, 80), 'max_attempts', c.max_attempts,
    'questions', (select jsonb_agg(jsonb_build_object('id', q.id, 'text', q.text, 'text_th', q.text_th, 'multi', q.multi,
        'options', (select jsonb_agg(jsonb_build_object('key', o->>'key', 'en', o->>'en', 'th', o->>'th')) from jsonb_array_elements(q.options) o)) order by u.n)
      from unnest(a.question_ids) with ordinality u(qid, n) join trn.questions q on q.id = u.qid));
end $$;

-- Hand in a quiz. The server marks it; a pass finishes the person's training for the course and sets up the next round of a repeating course.
create or replace function public.trn_quiz_submit(p_attempt uuid, p_answers jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); a trn.attempts; c trn.courses; total int; right_n int := 0; wrong uuid[] := '{}'; q trn.questions; given text[]; sc int; ok boolean;
  open_a trn.assignments; rl trn.rules; today date := (now() at time zone 'Asia/Bangkok')::date;
begin
  select * into a from trn.attempts where id = p_attempt for update;
  if a.id is null or a.employee_id is distinct from me then raise exception 'Quiz not found.'; end if;
  if a.submitted_at is not null then raise exception 'This quiz was already handed in.'; end if;
  select * into c from trn.courses where id = a.course_id;
  total := cardinality(a.question_ids);
  for q in select * from trn.questions where id = any (a.question_ids) loop
    select coalesce(array_agg(distinct x order by x), '{}') into given from jsonb_array_elements_text(coalesce(p_answers->(q.id::text), '[]'::jsonb)) x;
    if given = (select array_agg(distinct y order by y) from unnest(q.answer) y) then right_n := right_n + 1; else wrong := wrong || q.id; end if;
  end loop;
  sc := floor(right_n * 100.0 / greatest(total, 1)); ok := sc >= coalesce(c.pass_mark, 80);
  update trn.attempts set answers = p_answers, score = sc, passed = ok, submitted_at = now() where id = a.id;
  if ok then
    select * into open_a from trn.assignments where course_id = c.id and employee_id = me and status = 'assigned' for update;
    if open_a.id is not null then
      update trn.assignments set status = 'done', completed_on = today, result = 'passed', score = sc, note = 'Quiz', recorded_by = me, recorded_at = now() where id = open_a.id;
      select * into rl from trn.rules where id = open_a.rule_id;
      if rl.id is not null and rl.active and rl.repeat_months is not null then
        insert into trn.assignments (course_id, employee_id, rule_id, due_on, created_by) values (c.id, me, rl.id, (today + make_interval(months => rl.repeat_months))::date, rl.created_by) on conflict do nothing;
      end if;
    else
      insert into trn.assignments (course_id, employee_id, due_on, status, completed_on, result, score, note, recorded_by, recorded_at, created_by)
      values (c.id, me, today, 'done', today, 'passed', sc, 'Quiz', me, now(), me);
    end if;
  else
    update trn.assignments set result = 'failed', score = sc where course_id = c.id and employee_id = me and status = 'assigned';
  end if;
  return jsonb_build_object('score', sc, 'passed', ok, 'pass_mark', coalesce(c.pass_mark, 80), 'right', right_n, 'total', total, 'wrong', to_jsonb(wrong));
end $$;

revoke execute on function public.trn_question_save(jsonb), public.trn_question_delete(uuid), public.trn_quiz_start(uuid), public.trn_quiz_submit(uuid, jsonb) from public, anon;
grant execute on function public.trn_question_save(jsonb), public.trn_question_delete(uuid), public.trn_quiz_start(uuid), public.trn_quiz_submit(uuid, jsonb) to authenticated;

do $do$
declare d text;
begin
  d := pg_get_functiondef('app.clear_groups()'::regprocedure);
  d := replace(d, $x$'Training records, sessions and assignment rules', 'บันทึกการฝึกอบรม รอบอบรม และกฎการมอบหมาย', array['trn.session_people', 'trn.sessions',$x$,
    $x$'Training records, sessions, quiz tries and assignment rules', 'บันทึกการฝึกอบรม รอบอบรม การทำแบบทดสอบ และกฎการมอบหมาย', array['trn.attempts', 'trn.session_people', 'trn.sessions',$x$);
  d := replace(d, $x$'Training courses', 'หลักสูตรฝึกอบรม', array['trn.courses']$x$, $x$'Training courses and quiz questions (readings stay in storage)', 'หลักสูตรฝึกอบรมและคำถามแบบทดสอบ (ไฟล์เอกสารยังอยู่ในที่เก็บ)', array['trn.questions', 'trn.courses']$x$);
  if position('trn.attempts' in d) = 0 or position('trn.questions' in d) = 0 then raise exception 'clear_groups not changed'; end if;
  execute d;
  d := pg_get_functiondef('app.clear_order()'::regprocedure);
  d := replace(d, $x$'trn.licences', 'trn.session_people',$x$, $x$'trn.licences', 'trn.attempts', 'trn.session_people',$x$);
  d := replace(d, $x$'trn.rules', 'trn.courses',$x$, $x$'trn.rules', 'trn.questions', 'trn.courses',$x$);
  if position('trn.attempts' in d) = 0 or position('trn.questions' in d) = 0 then raise exception 'clear_order not changed'; end if;
  execute d;
end $do$;

-- Training admins edit questions through this view; the table's own rule lets only them read it, so answers never reach anyone else
create view public.trn_questions_admin with (security_invoker = true) as select * from trn.questions;
grant select on public.trn_questions_admin to authenticated;
