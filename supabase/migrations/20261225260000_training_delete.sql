-- Training: delete buttons. One checked entry point for the Training Team.
-- Every delete is already written to the activity log by audit.track (who, when, the whole old row);
-- this also writes one 'deleted' entry with the reason given.
-- Kept on purpose: a course with finished results (make it inactive instead) and a closed session (its attendance is the evidence).
create or replace function public.trn_delete(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  k text := p->>'kind'; vid uuid := nullif(p->>'id', '')::uuid; why text := nullif(trim(coalesce(p->>'reason', '')), '');
  also boolean := coalesce((p->>'cancel_open')::boolean, false);
  me uuid; old jsonb; n int := 0; c trn.courses; s trn.sessions; a trn.assignments;
begin
  if vid is null then raise exception 'Nothing to delete.'; end if;
  if k = 'session' then
    me := app.need_trn(array['admin', 'trainer']);
    select * into s from trn.sessions x where x.id = vid;
    if s.id is null then raise exception 'Session not found.'; end if;
    if s.status = 'done' then raise exception 'This session is closed and its attendance is kept as evidence. Fix a person''s result in Records instead.'; end if;
    old := to_jsonb(s) - 'qr_secret';
    select count(*) into n from trn.session_people x where x.session_id = s.id;
    delete from trn.sessions x where x.id = s.id;
  else
    me := app.need_trn();
    if k = 'course' then
      select * into c from trn.courses x where x.id = vid;
      if c.id is null then raise exception 'Course not found.'; end if;
      if exists (select 1 from trn.assignments x where x.course_id = c.id and x.status = 'done')
        or exists (select 1 from trn.sessions x where x.course_id = c.id and x.status = 'done') then
        raise exception 'This course has finished results or closed sessions, which certificates and reports rely on. Make it inactive instead.';
      end if;
      if exists (select 1 from trn.licences x where x.course_id = c.id) then
        raise exception 'Licences are linked to this course. Make it inactive instead.';
      end if;
      old := to_jsonb(c);
      select count(*) into n from trn.assignments x where x.course_id = c.id;
      delete from trn.views x where x.kind = 'course' and x.item_id = c.id;
      delete from trn.courses x where x.id = c.id;   -- rules, open training, planned sessions, questions, tries, lessons and path places go with it
    elsif k = 'record' then
      select * into a from trn.assignments x where x.id = vid;
      if a.id is null then raise exception 'Record not found.'; end if;
      if a.employee_id = me then raise exception 'Someone else in the Training Team has to delete your own training record.'; end if;
      if a.status = 'done' and why is null then raise exception 'Give a reason for deleting a finished result.'; end if;
      old := to_jsonb(a);
      delete from trn.assignments x where x.id = a.id;
    elsif k = 'rule' then
      select to_jsonb(r) into old from trn.rules r where r.id = vid;
      if old is null then raise exception 'Rule not found.'; end if;
      if also then
        update trn.assignments x set status = 'cancelled', note = coalesce(why, 'Rule deleted')
         where x.rule_id = vid and x.status = 'assigned'
           and not exists (select 1 from trn.attempts t where t.course_id = x.course_id and t.employee_id = x.employee_id and t.started_at >= x.created_at);
        get diagnostics n = row_count;
      end if;
      delete from trn.rules r where r.id = vid;
    elsif k = 'path' then
      select to_jsonb(x) into old from trn.paths x where x.id = vid;
      if old is null then raise exception 'Learning path not found.'; end if;
      if also then
        update trn.assignments x set status = 'cancelled', note = coalesce(why, 'Learning path deleted')
         where x.status = 'assigned' and x.rule_id in (select r.id from trn.rules r where r.path_id = vid)
           and not exists (select 1 from trn.attempts t where t.course_id = x.course_id and t.employee_id = x.employee_id and t.started_at >= x.created_at);
        get diagnostics n = row_count;
      end if;
      delete from trn.paths x where x.id = vid;   -- its rules and course order go with it; training already given stays unless cancelled above
    elsif k = 'resource' then
      select to_jsonb(x) into old from trn.resources x where x.id = vid;
      if old is null then raise exception 'Resource not found.'; end if;
      select count(*) into n from trn.acks x where x.resource_id = vid;
      delete from trn.views x where x.kind = 'resource' and x.item_id = vid;
      delete from trn.resources x where x.id = vid;
    else
      raise exception 'Unknown item.';
    end if;
  end if;
  perform audit.write('trn.' || k, vid::text, 'deleted', old || jsonb_build_object('delete_reason', why), null);
  return jsonb_build_object('ok', true, 'kind', k, 'also', n,
    'file', case when k in ('course', 'resource') then coalesce(old->>'material_path', old->>'file_path') end);
end $$;
revoke all on function public.trn_delete(jsonb) from public, anon;
grant execute on function public.trn_delete(jsonb) to authenticated;
