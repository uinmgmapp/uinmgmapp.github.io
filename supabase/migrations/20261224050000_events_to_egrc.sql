-- =====================================================================
-- Field events go to eGRC (database function egrc_core_event there),
-- signed with the same shared secret as units and sites.
--   operations.incident.reported / .closed -> eGRC Incidents register
--   maintenance.work_order.closed          -> the site's last maintenance date
-- Each event is sent when it is written. Every 5 minutes a job marks
-- what eGRC accepted and sends again anything that was not accepted.
-- eGRC remembers event ids, so a repeat is ignored.
-- =====================================================================

alter table outbox.events add column req_id bigint, add column sent_tries integer not null default 0,
                          add column last_try_at timestamptz;

-- events carry what eGRC needs to make or update its own record
create or replace function outbox.on_work_order() returns trigger
language plpgsql security definer set search_path = '' as $$
declare s ops.sites; a ops.assets;
begin
  if new.status = 'closed' and old.status is distinct from 'closed' then
    select * into s from ops.sites where id = new.site_id;
    select * into a from ops.assets where id = new.asset_id;
    insert into outbox.events (type, source, subject, data) values (
      'maintenance.work_order.closed', 'field',
      jsonb_build_object('work_order', new.ref, 'site', s.code, 'site_egrc_id', s.egrc_id, 'asset', a.code),
      jsonb_build_object('kind', new.kind, 'title', new.title, 'priority', new.priority, 'due_on', new.due_on,
        'completed_at', new.completed_at, 'verified_at', new.verified_at,
        'on_time', (new.due_on is null or new.completed_at::date <= new.due_on),
        'failed_items', (select count(*) from jsonb_array_elements(new.checklist) i
                          where i ->> 'kind' = 'check' and (new.results -> (i ->> 'key')) = 'false'::jsonb),
        'findings', left(new.findings, 500)));
  end if;
  return new;
end $$;

create or replace function outbox.on_incident() returns trigger
language plpgsql security definer set search_path = '' as $$
declare s ops.sites; a ops.assets; e people.employees; t text;
begin
  t := case when tg_op = 'INSERT' then 'operations.incident.reported'
            when new.status = 'closed' and old.status <> 'closed' then 'operations.incident.closed' end;
  if t is null then return new; end if;
  select * into s from ops.sites where id = new.site_id;
  select * into a from ops.assets where id = new.asset_id;
  select * into e from people.employees where id = new.reported_by;
  insert into outbox.events (type, source, subject, data) values (t, 'field',
    jsonb_build_object('incident', new.ref, 'incident_id', new.id, 'site', s.code, 'site_egrc_id', s.egrc_id, 'asset', a.code),
    jsonb_build_object('category', new.category, 'severity', new.severity, 'title', new.title,
      'occurred_at', new.occurred_at, 'reported_at', new.created_at, 'reported_by', e.full_name,
      'injuries', new.injuries, 'description', new.description, 'immediate_action', new.immediate_action,
      'status', new.status, 'closed_at', new.closed_at, 'close_note', new.close_note));
  return new;
end $$;

-- Sends the given events (or every event not yet accepted) in one signed request.
create or replace function outbox.push_events(p_ids uuid[] default null) returns integer
language plpgsql security definer set search_path = '' as $$
declare secret text; body text; rid bigint; ids uuid[]; evs jsonb;
begin
  select s.decrypted_secret into secret from vault.decrypted_secrets s where s.name = 'core_sync_secret';
  if secret is null then return 0; end if;
  select array_agg(x.event_id), jsonb_agg(jsonb_build_object('event_id', x.event_id, 'type', x.type, 'version', x.version,
           'occurred_at', x.occurred_at, 'subject', x.subject, 'data', x.data) order by x.occurred_at)
    into ids, evs
    from (select * from outbox.events e
           where e.sent_at is null
             and (case when p_ids is null then e.last_try_at is null or e.last_try_at < now() - interval '4 minutes'
                       else e.event_id = any(p_ids) end)
           order by e.occurred_at limit 50) x;
  if ids is null then return 0; end if;
  body := jsonb_build_object('ts', floor(extract(epoch from now()))::bigint, 'events', evs)::text;
  select net.http_post(
    url := 'https://zvmqgtfsictryhihveta.supabase.co/rest/v1/rpc/egrc_core_event',
    body := jsonb_build_object('p_body', body, 'p_sig', encode(extensions.hmac(body, secret, 'sha256'), 'hex')),
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'apikey', 'sb_publishable_3dF9bBAaI1UssXK_TlQBTQ_yq1yDYcf'),
    timeout_milliseconds := 15000) into rid;
  update outbox.events set req_id = rid, sent_tries = sent_tries + 1, last_try_at = now() where event_id = any(ids);
  return cardinality(ids);
end $$;

create or replace function outbox.on_event() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform outbox.push_events(array[new.event_id]);
  return null;
end $$;
create trigger to_egrc after insert on outbox.events for each row execute function outbox.on_event();

-- Marks what eGRC accepted, then sends again what it did not.
create or replace function outbox.settle_events() returns integer
language plpgsql security definer set search_path = '' as $$
begin
  update outbox.events e set sent_at = r.created
    from net._http_response r
   where e.sent_at is null and e.req_id = r.id and r.status_code = 200;
  return outbox.push_events(null);
end $$;

select cron.schedule('send-events-to-egrc', '*/5 * * * *', $$select outbox.settle_events()$$);

-- Admin view of the queue
create or replace function public.admin_egrc_event_status() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return (select jsonb_build_object(
    'waiting', count(*) filter (where sent_at is null),
    'sent_today', count(*) filter (where sent_at > now() - interval '1 day'),
    'oldest_waiting', min(occurred_at) filter (where sent_at is null))
    from outbox.events);
end $$;

revoke execute on function outbox.push_events(uuid[]), outbox.on_event(), outbox.settle_events(),
  outbox.on_work_order(), outbox.on_incident() from public, anon, authenticated;
revoke execute on function public.admin_egrc_event_status() from public, anon;
grant execute on function public.admin_egrc_event_status() to authenticated;
