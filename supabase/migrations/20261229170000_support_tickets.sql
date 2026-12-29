-- App Backend phase 3: support tickets from Workplace, answered in App Backend.
create table if not exists vendor.tickets (
  id uuid primary key default gen_random_uuid(),
  no int generated always as identity,
  company_id uuid references vendor.companies (id) on delete set null,
  subject text not null check (length(subject) between 3 and 200),
  kind text not null default 'problem' check (kind in ('problem', 'question', 'request')),
  urgency text not null default 'normal' check (urgency in ('low', 'normal', 'high', 'urgent')),
  status text not null default 'open' check (status in ('open', 'in_progress', 'waiting', 'resolved', 'closed')),
  app text,
  raised_by uuid, raised_by_name text, raised_by_email text,
  assigned_to uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  resolved_at timestamptz,
  customer_seen_at timestamptz
);
create table if not exists vendor.ticket_messages (
  id bigint generated always as identity primary key,
  ticket_id uuid not null references vendor.tickets (id) on delete cascade,
  from_staff boolean not null,
  author_name text,
  body text not null check (length(body) between 1 and 8000),
  internal boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists tickets_status_idx on vendor.tickets (status, updated_at desc);
create index if not exists tickets_raised_by_idx on vendor.tickets (raised_by);
create index if not exists ticket_messages_ticket_idx on vendor.ticket_messages (ticket_id, id);
alter table vendor.tickets enable row level security;
alter table vendor.ticket_messages enable row level security;
revoke all on vendor.tickets, vendor.ticket_messages from public, anon, authenticated;

create or replace function vendor.ticket_json(t vendor.tickets, p_staff boolean) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', t.id, 'no', 'T-' || lpad(t.no::text, 4, '0'), 'subject', t.subject, 'kind', t.kind, 'urgency', t.urgency,
    'status', t.status, 'app', t.app, 'raised_by_name', t.raised_by_name, 'raised_by_email', case when p_staff then t.raised_by_email end,
    'company', (select c.name from vendor.companies c where c.id = t.company_id),
    'assigned_to', case when p_staff then t.assigned_to end,
    'assigned_name', case when p_staff then (select coalesce(s.name, s.email) from vendor.staff s where s.user_id = t.assigned_to) end,
    'created_at', t.created_at, 'updated_at', t.updated_at, 'resolved_at', t.resolved_at,
    'unread', case when p_staff then false else exists (select 1 from vendor.ticket_messages m where m.ticket_id = t.id and m.from_staff and not m.internal
        and m.created_at > coalesce(t.customer_seen_at, '-infinity')) end,
    'messages', (select coalesce(jsonb_agg(jsonb_build_object('from_staff', m.from_staff, 'author', m.author_name, 'body', m.body,
        'internal', m.internal, 'at', m.created_at) order by m.id), '[]'::jsonb)
      from vendor.ticket_messages m where m.ticket_id = t.id and (p_staff or not m.internal)));
$$;
revoke all on function vendor.ticket_json(vendor.tickets, boolean) from public, anon, authenticated;

-- Workplace side. Anyone signed in can raise a ticket; each person sees their own, Admins see the company's.
create or replace function public.ticket_submit(p_subject text, p_body text, p_kind text, p_urgency text, p_app text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); e people.employees; t vendor.tickets;
begin
  if me is null then raise exception 'Sign in first.'; end if;
  if nullif(trim(p_subject), '') is null or length(trim(p_subject)) < 3 then raise exception 'Give the ticket a short title.'; end if;
  if nullif(trim(p_body), '') is null then raise exception 'Say what happened.'; end if;
  if (select count(*) from vendor.tickets x where x.raised_by = me and x.created_at > now() - interval '1 day') >= 10 then
    raise exception 'You''ve sent 10 tickets today. Add to an open ticket instead.';
  end if;
  select * into e from people.employees where id = me;
  insert into vendor.tickets (company_id, subject, kind, urgency, app, raised_by, raised_by_name, raised_by_email, customer_seen_at)
  values ((select c.id from vendor.companies c where c.system = 'this'), trim(left(p_subject, 200)),
    coalesce(nullif(p_kind, ''), 'problem'), coalesce(nullif(p_urgency, ''), 'normal'), nullif(trim(left(p_app, 60)), ''),
    me, e.full_name, e.email, now())
  returning * into t;
  insert into vendor.ticket_messages (ticket_id, from_staff, author_name, body) values (t.id, false, e.full_name, trim(left(p_body, 8000)));
  perform audit.write('ticket', t.id::text, 'submit', null, jsonb_build_object('no', t.no, 'subject', t.subject));
  return jsonb_build_object('id', t.id, 'no', 'T-' || lpad(t.no::text, 4, '0'));
end $$;

create or replace function public.my_tickets() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); adm boolean;
begin
  if me is null then raise exception 'Sign in first.'; end if;
  adm := app.is_admin();
  return coalesce((select jsonb_agg(vendor.ticket_json(t, false) || jsonb_build_object('mine', t.raised_by = me) order by t.updated_at desc)
    from vendor.tickets t where t.raised_by = me or adm), '[]'::jsonb);
end $$;

create or replace function public.ticket_seen(p_ticket uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me();
begin
  update vendor.tickets set customer_seen_at = now() where id = p_ticket and raised_by = me;
end $$;

create or replace function public.ticket_reply(p_ticket uuid, p_body text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); t vendor.tickets; nm text;
begin
  if me is null then raise exception 'Sign in first.'; end if;
  select * into t from vendor.tickets where id = p_ticket for update;
  if t.id is null or not (t.raised_by = me or app.is_admin()) then raise exception 'Ticket not found.'; end if;
  if t.status = 'closed' then raise exception 'This ticket is closed. Send a new ticket instead.'; end if;
  if nullif(trim(p_body), '') is null then raise exception 'Write a reply first.'; end if;
  select full_name into nm from people.employees where id = me;
  insert into vendor.ticket_messages (ticket_id, from_staff, author_name, body) values (t.id, false, nm, trim(left(p_body, 8000)));
  update vendor.tickets set status = case when status in ('waiting', 'resolved') then 'open' else status end, resolved_at = null,
    updated_at = now(), customer_seen_at = now() where id = t.id;
end $$;

-- App Backend side: owners and support staff.
create or replace function public.vb_tickets() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform vendor.me();
  return coalesce((select jsonb_agg(vendor.ticket_json(t, true) order by
      case t.status when 'open' then 0 when 'in_progress' then 1 when 'waiting' then 2 when 'resolved' then 3 else 4 end,
      case t.urgency when 'urgent' then 0 when 'high' then 1 when 'normal' then 2 else 3 end, t.updated_at desc)
    from vendor.tickets t), '[]'::jsonb);
end $$;

create or replace function public.vb_ticket_reply(p_ticket uuid, p_body text, p_internal boolean, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(); t vendor.tickets;
begin
  select * into t from vendor.tickets where id = p_ticket for update;
  if t.id is null then raise exception 'Ticket not found.'; end if;
  if nullif(trim(p_body), '') is null then raise exception 'Write a reply first.'; end if;
  if p_status is not null and p_status not in ('open', 'in_progress', 'waiting', 'resolved', 'closed') then raise exception 'Unknown status.'; end if;
  insert into vendor.ticket_messages (ticket_id, from_staff, author_name, body, internal)
  values (t.id, true, case when coalesce(p_internal, false) then coalesce(me.name, me.email) else 'uinmgm support' end, trim(left(p_body, 8000)), coalesce(p_internal, false));
  update vendor.tickets set status = coalesce(p_status, case when coalesce(p_internal, false) then status else 'waiting' end),
    resolved_at = case when coalesce(p_status, '') in ('resolved', 'closed') then coalesce(resolved_at, now()) when p_status is not null then null else resolved_at end,
    assigned_to = coalesce(assigned_to, me.user_id), updated_at = now() where id = t.id;
  perform vendor.note(case when coalesce(p_internal, false) then 'ticket.note' else 'ticket.reply' end, jsonb_build_object('ticket', 'T-' || lpad(t.no::text, 4, '0')));
end $$;

create or replace function public.vb_ticket_update(p_ticket uuid, p_status text, p_urgency text, p_assign uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(); t vendor.tickets;
begin
  select * into t from vendor.tickets where id = p_ticket for update;
  if t.id is null then raise exception 'Ticket not found.'; end if;
  if p_status not in ('open', 'in_progress', 'waiting', 'resolved', 'closed') then raise exception 'Unknown status.'; end if;
  if p_urgency not in ('low', 'normal', 'high', 'urgent') then raise exception 'Unknown urgency.'; end if;
  if p_assign is not null and not exists (select 1 from vendor.staff s where s.user_id = p_assign and s.active) then raise exception 'Pick someone on the staff list.'; end if;
  update vendor.tickets set status = p_status, urgency = p_urgency, assigned_to = p_assign, updated_at = now(),
    resolved_at = case when p_status in ('resolved', 'closed') then coalesce(resolved_at, now()) else null end where id = t.id;
  perform vendor.note('ticket.update', jsonb_build_object('ticket', 'T-' || lpad(t.no::text, 4, '0'), 'status', p_status, 'urgency', p_urgency));
end $$;

do $$ declare f text; begin
  foreach f in array array['ticket_submit(text,text,text,text,text)', 'my_tickets()', 'ticket_seen(uuid)', 'ticket_reply(uuid,text)',
      'vb_tickets()', 'vb_ticket_reply(uuid,text,boolean,text)', 'vb_ticket_update(uuid,text,text,uuid)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
