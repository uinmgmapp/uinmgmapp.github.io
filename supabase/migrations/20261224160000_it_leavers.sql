-- IT platform, part 3: leavers' access (user, Dec 24 21:00 Bangkok "Yes").
-- When HR marks someone as left, every system they still have access to gets a removal request that waits
-- for IT, and their open access requests are cancelled. IT sees people leaving soon (HR set a last day) and
-- leavers who still hold access. Events for eGRC: it.leaver.access (per leaver, each time the count changes)
-- and it.review.closed (summary of a finished access review). eGRC records unknown types and skips them
-- until its side is added.

create or replace function app.leaver_access_event(p_emp uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare e people.employees;
begin
  select * into e from people.employees where id = p_emp;
  if e.id is null or e.status <> 'left' then return; end if;
  insert into outbox.events (type, source, subject, data) values ('it.leaver.access', 'it',
    jsonb_build_object('employee_id', e.id, 'email', e.email),
    jsonb_build_object('full_name', e.full_name, 'employee_no', e.employee_no, 'left_on', e.left_on,
      'still_open', (select count(*) from ops.system_access s where s.employee_id = e.id and s.removed_at is null),
      'removed', (select count(*) from ops.system_access s where s.employee_id = e.id and s.removed_at >= coalesce(e.left_on, now()::date) - 1),
      'systems', coalesce((select jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name, 'level', s.level, 'removed_at', s.removed_at) order by a.code)
                            from ops.system_access s join ops.assets a on a.id = s.system_id
                           where s.employee_id = e.id and (s.removed_at is null or s.removed_at >= coalesce(e.left_on, now()::date) - 1)), '[]'::jsonb),
      'computed_at', app.iso(clock_timestamp())));
end $$;

-- HR marked someone as left: queue a removal for each system, cancel their open requests
create or replace function app.on_leaver() returns trigger
language plpgsql security definer set search_path = '' as $$
declare by_id uuid := coalesce(app.me(), new.id);
begin
  if not (new.status = 'left' and old.status <> 'left') then return null; end if;
  update ops.access_requests set status = 'cancelled', note = 'Left the company'
   where for_id = new.id and kind = 'grant' and status in ('supervisor', 'owner', 'it');
  insert into ops.access_requests (kind, system_id, for_id, requested_by, level, reason, status)
  select distinct on (s.system_id) 'remove', s.system_id, new.id, by_id, s.level,
         'Left the company on ' || to_char(coalesce(new.left_on, (now() at time zone 'Asia/Bangkok')::date), 'DD Mon YYYY'), 'it'
    from ops.system_access s
   where s.employee_id = new.id and s.removed_at is null
     and not exists (select 1 from ops.access_requests x where x.system_id = s.system_id and x.for_id = new.id and x.kind = 'remove'
                       and x.status in ('supervisor', 'owner', 'it'));
  if exists (select 1 from ops.system_access s where s.employee_id = new.id and s.removed_at is null) then
    perform app.leaver_access_event(new.id);
  end if;
  return null;
end $$;
create trigger it_leaver after update of status on people.employees for each row execute function app.on_leaver();

-- IT removed something from a leaver: tell eGRC how many are left
create or replace function app.on_access_removed() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.removed_at is not null and old.removed_at is null
     and exists (select 1 from people.employees e where e.id = new.employee_id and e.status = 'left') then
    perform app.leaver_access_event(new.employee_id);
  end if;
  return null;
end $$;
create trigger it_leaver_removed after update of removed_at on ops.system_access for each row execute function app.on_access_removed();

-- A finished access review
create or replace function app.on_review_closed() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not (new.status = 'closed' and old.status <> 'closed') then return null; end if;
  insert into outbox.events (type, source, subject, data) values ('it.review.closed', 'it',
    jsonb_build_object('review_id', new.id, 'ref', new.ref),
    jsonb_build_object('title', new.title, 'system', (app.system_label(new.system_id)).name, 'due_on', new.due_on,
      'started_at', app.iso(new.created_at), 'closed_at', app.iso(new.closed_at), 'closed_by', app.person_name(new.closed_by),
      'people', (select count(*) from ops.access_review_items i where i.review_id = new.id),
      'kept', (select count(*) from ops.access_review_items i where i.review_id = new.id and i.decision = 'keep'),
      'removed', (select count(*) from ops.access_review_items i where i.review_id = new.id and i.decision = 'remove'),
      'systems', (select count(distinct i.system_id) from ops.access_review_items i where i.review_id = new.id)));
  return null;
end $$;
create trigger it_review_closed after update of status on ops.access_reviews for each row execute function app.on_review_closed();

-- For IT: people leaving soon who hold access, and leavers who still do
create or replace function public.it_leavers() returns table (id uuid, full_name text, employee_no text, unit text, status text, left_on date,
  live int, waiting int)
language sql stable security definer set search_path = '' as $$
  select e.id, e.full_name, e.employee_no, u.name, e.status, e.left_on,
         (select count(*) from ops.system_access s where s.employee_id = e.id and s.removed_at is null)::int,
         (select count(*) from ops.access_requests r where r.for_id = e.id and r.kind = 'remove' and r.status = 'it')::int
    from people.employees e left join people.units u on u.id = e.unit_id
   where app.is_it()
     and (e.status = 'left' or e.left_on is not null)
     and exists (select 1 from ops.system_access s where s.employee_id = e.id and s.removed_at is null)
   order by (e.status = 'left') desc, e.left_on nulls last, e.full_name;
$$;

revoke execute on function app.leaver_access_event(uuid), app.on_leaver(), app.on_access_removed(), app.on_review_closed() from public, anon, authenticated;
revoke execute on function public.it_leavers() from public, anon;
grant execute on function public.it_leavers() to authenticated;
