-- Training reports: security awareness results go to eGRC as evidence on CTL-014.
-- eGRC gets a summary per course and year only (counts and rates, by unit), never a list of people.
create table trn.egrc_sends (
  id        uuid primary key default gen_random_uuid(),
  course_id uuid not null references trn.courses(id) on delete cascade,
  year      int not null,
  sent_at   timestamptz not null default now(),
  sent_by   uuid references people.employees(id),
  summary   jsonb not null
);
create index on trn.egrc_sends (course_id, year, sent_at desc);
alter table trn.egrc_sends enable row level security;
create policy egrc_sends_read on trn.egrc_sends for select to authenticated using ((select app.trn_role()) is not null);
grant select on trn.egrc_sends to authenticated;
create view public.trn_egrc_sends with (security_invoker = true) as
  select s.id, s.course_id, s.year, s.sent_at, app.person_name(s.sent_by) sent_by_name, s.summary from trn.egrc_sends s;
grant select on public.trn_egrc_sends to authenticated;

-- The summary itself: who was due that year, who finished, on time, overdue, average score, by unit.
create or replace function app.trn_awareness_summary(p_course uuid, p_year int) returns jsonb
language sql stable security definer set search_path = '' as $$
  with a as (
    select x.*, coalesce(u.name, 'No unit') unit_name
      from trn.assignments x join people.employees e on e.id = x.employee_id left join people.units u on u.id = e.unit_id
     where x.course_id = p_course and x.status in ('assigned', 'done')
       and (extract(year from x.due_on) = p_year or extract(year from x.completed_on) = p_year)
  )
  select jsonb_build_object(
    'expected', count(*),
    'completed', count(*) filter (where status = 'done'),
    'rate', case when count(*) > 0 then round(100.0 * count(*) filter (where status = 'done') / count(*), 1) else 0 end,
    'on_time', count(*) filter (where status = 'done' and completed_on <= due_on),
    'overdue', count(*) filter (where status = 'assigned' and due_on < (now() at time zone 'Asia/Bangkok')::date),
    'not_yet_due', count(*) filter (where status = 'assigned' and due_on >= (now() at time zone 'Asia/Bangkok')::date),
    'avg_score', round(avg(score) filter (where status = 'done' and score is not null), 1),
    'by_unit', coalesce((select jsonb_agg(jsonb_build_object('unit', g.unit_name, 'expected', g.n, 'completed', g.d) order by g.unit_name)
       from (select unit_name, count(*) n, count(*) filter (where status = 'done') d from a group by unit_name) g), '[]'))
  from a;
$$;
revoke all on function app.trn_awareness_summary(uuid, int) from public, anon, authenticated;

create or replace function app.trn_awareness_emit(p_course uuid, p_year int, p_by uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c trn.courses; s jsonb;
begin
  select * into c from trn.courses where id = p_course;
  if c.id is null then raise exception 'Course not found.'; end if;
  if c.category <> 'security_awareness' then raise exception 'Only security awareness courses go to eGRC.'; end if;
  s := app.trn_awareness_summary(p_course, p_year) || jsonb_build_object('as_of', (now() at time zone 'Asia/Bangkok')::date);
  if (s->>'expected')::int = 0 then raise exception 'Nobody was due this course in %, so there is nothing to send.', p_year; end if;
  insert into trn.egrc_sends (course_id, year, sent_by, summary) values (c.id, p_year, p_by, s);
  insert into outbox.events (type, source, subject, data) values ('training.awareness.summary', 'training',
    jsonb_build_object('course_id', c.id, 'year', p_year),
    s || jsonb_build_object('code', c.code, 'title', c.title, 'year', p_year, 'pass_mark', c.pass_mark,
      'sent_by', case when p_by is null then 'Monthly update' else app.person_name(p_by) end, 'sent_at', app.iso(now())));
  return s;
end $$;
revoke all on function app.trn_awareness_emit(uuid, int, uuid) from public, anon, authenticated;

-- The Training Team presses Send to eGRC; each send replaces the earlier summary for that course and year in eGRC.
create or replace function public.trn_awareness_send(p_course uuid, p_year int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_trn();
begin
  if p_year is null or p_year < 2020 or p_year > extract(year from now())::int then raise exception 'Choose a year up to this year.'; end if;
  return app.trn_awareness_emit(p_course, p_year, me);
end $$;
revoke all on function public.trn_awareness_send(uuid, int) from public, anon;
grant execute on function public.trn_awareness_send(uuid, int) to authenticated;

-- Live preview for the Reports tab (Training Team only).
create or replace function public.trn_awareness_preview(p_course uuid, p_year int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if app.trn_role() is null then raise exception 'Only the Training Team can see this.'; end if;
  return app.trn_awareness_summary(p_course, p_year);
end $$;
revoke all on function public.trn_awareness_preview(uuid, int) from public, anon;
grant execute on function public.trn_awareness_preview(uuid, int) to authenticated;

-- On the 1st of each month, refresh this year's summary in eGRC for every active awareness course that has anyone due.
create or replace function app.trn_awareness_monthly() returns void
language plpgsql security definer set search_path = '' as $$
declare r record; y int := extract(year from (now() at time zone 'Asia/Bangkok'))::int;
begin
  for r in select c.id from trn.courses c where c.active and c.category = 'security_awareness'
             and exists (select 1 from trn.assignments x where x.course_id = c.id and x.status in ('assigned', 'done')
                          and (extract(year from x.due_on) = y or extract(year from x.completed_on) = y)) loop
    perform app.trn_awareness_emit(r.id, y, null);
  end loop;
end $$;
revoke all on function app.trn_awareness_monthly() from public, anon, authenticated;
select cron.schedule('training-awareness-egrc', '15 1 1 * *', 'select app.trn_awareness_monthly()');

-- Clear data: the record of what was sent to eGRC goes with the training records (eGRC keeps its own copy).
do $p$
declare g text := pg_get_functiondef('app.clear_groups()'::regprocedure); o text := pg_get_functiondef('app.clear_order()'::regprocedure);
begin
  if position('trn.egrc_sends' in g) = 0 then
    if position('array[''trn.acks'', ''trn.views'', ''trn.lesson_passes''' in g) = 0 then raise exception 'clear_groups changed'; end if;
    execute replace(g, 'array[''trn.acks'', ''trn.views'', ''trn.lesson_passes''', 'array[''trn.egrc_sends'', ''trn.acks'', ''trn.views'', ''trn.lesson_passes''');
  end if;
  if position('trn.egrc_sends' in o) = 0 then
    if position('''trn.acks'', ''trn.views''' in o) = 0 then raise exception 'clear_order changed'; end if;
    execute replace(o, '''trn.acks'', ''trn.views''', '''trn.egrc_sends'', ''trn.acks'', ''trn.views''');
  end if;
end $p$;
