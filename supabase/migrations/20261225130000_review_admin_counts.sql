-- Finished access reviews tell eGRC how much admin (privileged) access they covered,
-- so eGRC can file them on CTL-013 as well as CTL-012 (the user chose "both" on 25 Dec 2026).
create or replace function app.is_privileged_level(p text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p, '') ~* '(admin|root|super ?user|privileg|dba|owner|full control)';
$$;

create or replace function app.on_review_closed() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not (new.status = 'closed' and old.status <> 'closed') then return null; end if;
  insert into outbox.events (type, source, subject, data) values ('it.review.closed', 'it',
    jsonb_build_object('review_id', new.id, 'ref', new.ref),
    (select jsonb_build_object('ref', new.ref, 'title', new.title, 'system', (app.system_label(new.system_id)).name, 'due_on', new.due_on,
      'started_at', app.iso(new.created_at), 'closed_at', app.iso(new.closed_at), 'closed_by', app.person_name(new.closed_by),
      'started_by', app.person_name(new.created_by),
      'people', count(*), 'kept', count(*) filter (where i.decision = 'keep'), 'removed', count(*) filter (where i.decision = 'remove'),
      'systems', count(distinct i.system_id),
      'admin', count(*) filter (where app.is_privileged_level(i.level)),
      'admin_kept', count(*) filter (where app.is_privileged_level(i.level) and i.decision = 'keep'),
      'admin_removed', count(*) filter (where app.is_privileged_level(i.level) and i.decision = 'remove'))
     from ops.access_review_items i where i.review_id = new.id));
  return null;
end $$;
