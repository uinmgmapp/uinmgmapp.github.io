-- Document Center approvals: admins approve where nobody else is named; the only admin may approve their own request when nobody else can.
-- A named approver (on the document, or approver/delegate for its unit) who is someone other than the requester decides first.
create or replace function app.dc_active_person(p_emp uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from people.employees e where e.id = p_emp and e.status = 'active' and e.user_id is not null);
$$;

-- someone other than the requester is named to approve this document
create or replace function app.dc_named_other(p_doc uuid, p_requester uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from dc.documents d where d.id = p_doc and d.approver_id is not null and d.approver_id is distinct from p_requester and app.dc_active_person(d.approver_id))
      or exists (select 1 from dc.documents d join dc.unit_roles r on r.unit_id = d.unit_id and r.role in ('approver', 'delegate')
                 where d.id = p_doc and r.employee_id is distinct from p_requester and app.dc_active_person(r.employee_id));
$$;

create or replace function app.dc_other_admin(p_me uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from people.access a where a.platform = 'admin' and a.employee_id is distinct from p_me and app.dc_active_person(a.employee_id));
$$;

-- may I decide this request (approve or turn down)?
create or replace function app.dc_may_decide(p_change uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from dc.changes c join dc.documents d on d.id = c.doc_id
    where c.id = p_change and c.status = 'approving' and app.me() is not null and (
      -- a named approver, not deciding their own request
      (c.requested_by is distinct from app.me() and (d.approver_id = app.me() or app.dc_has_role(d.unit_id, array['approver', 'delegate'])))
      -- an admin, when nobody other than the requester is named
      or (c.requested_by is distinct from app.me() and app.is_admin() and not app.dc_named_other(d.id, c.requested_by))
      -- the requester, only as the one admin, with nobody else named and no other admin
      or (c.requested_by = app.me() and app.is_admin() and not app.dc_named_other(d.id, c.requested_by) and not app.dc_other_admin(app.me()))));
$$;

create or replace function app.dc_can_approve(p_doc uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from dc.documents d where d.id = p_doc and (d.approver_id = app.me() or app.dc_has_role(d.unit_id, array['approver', 'delegate'])
    or (app.is_admin() and not app.dc_named_other(d.id, app.me()))));
$$;

-- who a request is waiting for, in words
create or replace function app.dc_waiting_for(p_change uuid) returns text language sql stable security definer set search_path = '' as $$
  select case when c.status = 'checking' then app.person_name(d.checker_id)
    else coalesce(
      (select string_agg(distinct app.person_name(x.id), ', ') from (
         select d.approver_id id where d.approver_id is not null and d.approver_id is distinct from c.requested_by and app.dc_active_person(d.approver_id)
         union select r.employee_id from dc.unit_roles r where r.unit_id = d.unit_id and r.role in ('approver', 'delegate') and r.employee_id is distinct from c.requested_by and app.dc_active_person(r.employee_id)) x),
      (select string_agg(distinct app.person_name(a.employee_id), ', ') from people.access a where a.platform = 'admin' and a.employee_id is distinct from c.requested_by and app.dc_active_person(a.employee_id)),
      app.person_name(c.requested_by))
    end
  from dc.changes c join dc.documents d on d.id = c.doc_id where c.id = p_change;
$$;

create or replace function public.dc_queue() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'doc_id', d.id, 'no', d.no, 'title', d.title, 'unit_name', u.name, 'kind', c.kind, 'version', c.version, 'note', c.note,
      'status', c.status, 'step', case when c.status = 'checking' then 'check' else 'approve' end, 'pdf_path', c.pdf_path, 'source_path', c.source_path, 'source_name', c.source_name,
      'check_result', c.check_result, 'requested_by', app.person_name(c.requested_by), 'requested_at', c.requested_at, 'check_note', c.check_note, 'checked_by', app.person_name(c.checked_by),
      'current_version', d.version, 'mine', c.requested_by = app.me(),
      'can_decide', (c.status = 'checking' and d.checker_id = app.me()) or app.dc_may_decide(c.id),
      'waiting_for', app.dc_waiting_for(c.id)) order by c.requested_at), '[]')
  from dc.changes c join dc.documents d on d.id = c.doc_id join people.units u on u.id = d.unit_id
  where c.status in ('checking', 'approving') and app.me() is not null
    and ((c.status = 'checking' and d.checker_id = app.me()) or app.dc_may_decide(c.id) or c.requested_by = app.me());
$$;

create or replace function public.dc_change_decide(p_id uuid, p_ok boolean, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); c dc.changes; d dc.documents; today date := (now() at time zone 'Asia/Bangkok')::date; own boolean;
begin
  perform app.need_mfa();
  select * into c from dc.changes where id = p_id for update;
  if c.id is null or c.status <> 'approving' then raise exception 'This request is not waiting for approval.'; end if;
  if not app.dc_may_decide(p_id) then
    if c.requested_by = me then raise exception 'Nobody approves their own request. It waits for %.', coalesce(app.dc_waiting_for(p_id), 'an approver') using errcode = '42501'; end if;
    raise exception 'Only the document''s approver can approve it.' using errcode = '42501';
  end if;
  own := c.requested_by = me;
  if not p_ok and coalesce(trim(p_note), '') = '' then raise exception 'Say why it is turned down.'; end if;
  select * into d from dc.documents where id = c.doc_id for update;
  update dc.changes set status = case when p_ok then 'done' else 'rejected' end, decided_by = me, decided_at = now(),
    decision_note = concat_ws(' ', nullif(trim(p_note), ''), case when own then '[Approved by the requester as the only admin: nobody else could approve it.]' end) where id = p_id;
  if own then perform audit.write('dc.changes', p_id::text, 'self_approve', null, jsonb_build_object('doc', d.no, 'ok', p_ok)); end if;
  if not p_ok then
    update dc.documents set status = case status when 'In review' then 'Draft' when 'Under revision' then 'Effective' else status end where id = d.id;
    return;
  end if;
  if c.kind in ('new', 'change') then
    update dc.documents set status = 'Effective', version = c.version, effective_on = today, next_review = (today + make_interval(months => review_cycle))::date,
      pdf_path = c.pdf_path, source_path = c.source_path, source_name = c.source_name where id = d.id;
  elsif c.kind = 'review' then
    update dc.documents set next_review = (today + make_interval(months => review_cycle))::date where id = d.id;
  else
    update dc.documents set status = 'Obsolete' where id = d.id;
  end if;
  perform app.dc_emit(d.id);
end $$;

-- count for menus and Home: requests I can act on now
create or replace function public.dc_me() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('admin', app.dc_admin(),
    'controls', (select coalesce(jsonb_agg(distinct r.unit_id), '[]') from dc.unit_roles r where r.employee_id = app.me() and r.role = 'controller'),
    'approves', (select coalesce(jsonb_agg(distinct r.unit_id), '[]') from dc.unit_roles r where r.employee_id = app.me() and r.role in ('approver', 'delegate')),
    'to_check', (select count(*) from dc.changes c join dc.documents d on d.id = c.doc_id where c.status = 'checking' and d.checker_id = app.me()),
    'to_approve', (select count(*) from dc.changes c where c.status = 'approving' and app.dc_may_decide(c.id)),
    'my_waiting', (select count(*) from dc.changes c where c.status in ('checking', 'approving') and c.requested_by = app.me() and not app.dc_may_decide(c.id)),
    'reviews_due', (select count(*) from dc.documents d where d.status = 'Effective' and d.next_review <= (now() at time zone 'Asia/Bangkok')::date + coalesce((select (s.data ->> 'remind_days')::int from dc.settings s), 60)
       and app.dc_manages(d.id) and not exists (select 1 from dc.changes c where c.doc_id = d.id and c.status in ('checking', 'approving'))),
    'to_ack', (select count(*) from dc.documents d where d.read_ack and d.status in ('Effective', 'Under revision') and d.version is not null and app.dc_sees(d.id)
       and not exists (select 1 from dc.acks k where k.doc_id = d.id and k.version = d.version and k.employee_id = app.me())),
    'to_send', (select count(*) from dc.requirements r cross join lateral unnest(r.units) uu(unit_id) cross join lateral app.dc_periods(r) p
       where r.active and app.dc_can_submit_for(r.id, uu.unit_id) and p.period_start = (select max(x.period_start) from app.dc_periods(r) x)
         and not exists (select 1 from dc.submissions s where s.requirement_id = r.id and s.unit_id = uu.unit_id and s.period_start = p.period_start and s.status <> 'returned')),
    'to_accept', (select count(*) from dc.submissions s where s.status = 'submitted' and app.dc_req_sets(s.requirement_id) and s.submitted_by is distinct from app.me()))
  where app.me() is not null;
$$;

revoke all on function app.dc_active_person(uuid), app.dc_named_other(uuid, uuid), app.dc_other_admin(uuid), app.dc_may_decide(uuid), app.dc_waiting_for(uuid) from public, anon;

create or replace function public.dc_change_submit(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); d dc.documents; c dc.changes; k text := p ->> 'kind'; did uuid := (p ->> 'doc_id')::uuid; ver text := nullif(trim(p ->> 'version'), '');
begin
  select * into d from dc.documents where id = did for update;
  if d.id is null then raise exception 'Document not found.'; end if;
  if not app.dc_manages(did) then raise exception 'Only the document''s owner or a controller of its unit can ask for this.' using errcode = '42501'; end if;
  if exists (select 1 from dc.changes x where x.doc_id = did and x.status in ('checking', 'approving')) then raise exception 'This document already has a request in progress.'; end if;
  if k = 'new' and d.status <> 'Draft' then raise exception 'Only a draft can be issued.'; end if;
  if k in ('change', 'review', 'retire') and d.status <> 'Effective' then raise exception 'Only an issued (effective) document can be changed, reviewed or retired.'; end if;
  if k not in ('new', 'change', 'review', 'retire') then raise exception 'Unknown request.'; end if;
  if k in ('new', 'change') then
    if coalesce(p ->> 'pdf_path', '') = '' then raise exception 'Attach the PDF copy for reading.'; end if;
    if left(p ->> 'pdf_path', 41) <> 'doc/' || did::text || '/' then raise exception 'The file belongs to another document.'; end if;
    if coalesce(p ->> 'source_path', '') <> '' and left(p ->> 'source_path', 41) <> 'doc/' || did::text || '/' then raise exception 'The file belongs to another document.'; end if;
    if ver is null then raise exception 'Give the version number.'; end if;
    if k = 'change' and ver = d.version then raise exception 'The new version needs a new number.'; end if;
  end if;
  if k in ('change', 'retire') and coalesce(trim(p ->> 'note'), '') = '' then raise exception 'Say what changes and why.'; end if;
  -- someone must be able to approve: a named approver, or an Admin when none is named
  if d.approver_id is null and not exists (select 1 from dc.unit_roles r where r.unit_id = d.unit_id and r.role in ('approver', 'delegate'))
     and not exists (select 1 from people.access a where a.platform = 'admin' and app.dc_active_person(a.employee_id)) then
    raise exception 'Name an approver on the document, or for its unit in Settings, first.'; end if;
  insert into dc.changes (doc_id, kind, version, note, pdf_path, source_path, source_name, status, requested_by, check_result)
  values (did, k, case when k in ('new', 'change') then ver else d.version end, nullif(trim(p ->> 'note'), ''), nullif(p ->> 'pdf_path', ''), nullif(p ->> 'source_path', ''),
    nullif(p ->> 'source_name', ''), case when d.checker_id is null or d.checker_id = me then 'approving' else 'checking' end, me,
    case when jsonb_typeof(p -> 'check') = 'object' then p -> 'check' end)
  returning * into c;
  update dc.documents set status = case k when 'new' then 'In review' when 'change' then 'Under revision' else status end where id = did;
  return to_jsonb(c);
end $$;
