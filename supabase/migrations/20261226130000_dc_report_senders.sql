-- Required reports: when a requirement names no senders and the asked unit has no controller, approver or delegate yet,
-- anyone in that unit can send its report (before, nobody could, and the report silently waited).
-- dc_requirements also lists the asked units where nobody can send yet, so the asker sees it.
create or replace function app.dc_unit_has_roles(p_unit uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from dc.unit_roles r where r.unit_id = p_unit and r.role in ('controller', 'approver', 'delegate') and app.dc_active_person(r.employee_id));
$$;

create or replace function app.dc_can_submit_for(p_req uuid, p_unit uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from dc.requirements r where r.id = p_req and r.active and p_unit = any(r.units) and (
    (cardinality(r.submitters) > 0 and app.me() = any(r.submitters) and exists (select 1 from people.employees e where e.id = app.me() and e.unit_id = p_unit))
    or (cardinality(r.submitters) > 0 and app.me() = any(r.submitters) and app.dc_has_role(p_unit, array['controller', 'approver', 'delegate']))
    or (cardinality(r.submitters) = 0 and app.dc_has_role(p_unit, array['controller', 'approver', 'delegate']))
    or (cardinality(r.submitters) = 0 and not app.dc_unit_has_roles(p_unit) and exists (select 1 from people.employees e where e.id = app.me() and e.unit_id = p_unit and e.status = 'active'))));
$$;

-- how many people can send this unit's report
create or replace function app.dc_sender_count(p_req uuid, p_unit uuid) returns int language sql stable security definer set search_path = '' as $$
  select case when cardinality(r.submitters) > 0 then
      (select count(*)::int from people.employees e where e.id = any(r.submitters) and app.dc_active_person(e.id)
         and (e.unit_id = p_unit or exists (select 1 from dc.unit_roles x where x.unit_id = p_unit and x.employee_id = e.id and x.role in ('controller', 'approver', 'delegate'))))
    when app.dc_unit_has_roles(p_unit) then
      (select count(distinct x.employee_id)::int from dc.unit_roles x where x.unit_id = p_unit and x.role in ('controller', 'approver', 'delegate') and app.dc_active_person(x.employee_id))
    else (select count(*)::int from people.employees e where e.unit_id = p_unit and app.dc_active_person(e.id)) end
  from dc.requirements r where r.id = p_req;
$$;

create or replace function public.dc_requirements() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title, 'title_th', r.title_th, 'owner_unit', r.owner_unit, 'owner_unit_name', ou.name,
      'kind', r.kind, 'form_id', r.form_id, 'form_doc_id', fd.id, 'form_no', fd.no, 'form_title', fd.title, 'form_version', fd.version, 'form_fields', f.fields, 'frequency', r.frequency, 'due_days', r.due_days, 'starts_on', r.starts_on, 'ends_on', r.ends_on,
      'units', to_jsonb(r.units), 'submitters', to_jsonb(r.submitters), 'instructions', r.instructions, 'active', r.active,
      'sets', app.dc_req_sets(r.id), 'my_units', (select coalesce(jsonb_agg(u), '[]') from unnest(r.units) u where app.dc_can_submit_for(r.id, u)),
      'no_sender', case when app.dc_req_sets(r.id) then (select coalesce(jsonb_agg(u), '[]') from unnest(r.units) u where app.dc_sender_count(r.id, u) = 0) else '[]'::jsonb end,
      'periods', (select coalesce(jsonb_agg(jsonb_build_object('start', p.period_start, 'end', p.period_end, 'due', p.due_on) order by p.period_start desc), '[]') from app.dc_periods(r) p),
      'subs', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'unit_id', s.unit_id, 'period_start', s.period_start, 'status', s.status, 'submitted_at', s.submitted_at,
          'submitted_by', app.person_name(s.submitted_by), 'review_note', s.review_note)), '[]')
        from dc.submissions s where s.requirement_id = r.id and (app.dc_req_sets(r.id) or app.dc_can_submit_for(r.id, s.unit_id))))
    order by r.title), '[]')
  from dc.requirements r join people.units ou on ou.id = r.owner_unit
  left join dc.forms f on f.id = r.form_id left join dc.documents fd on fd.id = f.doc_id
  where app.dc_req_sets(r.id) or app.dc_req_can_submit(r.id);
$$;
revoke all on function app.dc_unit_has_roles(uuid), app.dc_sender_count(uuid, uuid) from public, anon;

-- Review due: the reminder starts "remind days" before the next review, but never more than a third of the review cycle,
-- so a monthly document is not "due" again the moment its review is approved (60 days ahead > a 1-month cycle).
create or replace function app.dc_review_window(p_cycle int) returns int language sql stable security definer set search_path = '' as $$
  select least(coalesce((select (s.data ->> 'remind_days')::int from dc.settings s), 60), greatest(1, coalesce(p_cycle, 12) * 30 / 3));
$$;

create or replace function public.dc_me() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('admin', app.dc_admin(),
    'controls', (select coalesce(jsonb_agg(distinct r.unit_id), '[]') from dc.unit_roles r where r.employee_id = app.me() and r.role = 'controller'),
    'approves', (select coalesce(jsonb_agg(distinct r.unit_id), '[]') from dc.unit_roles r where r.employee_id = app.me() and r.role in ('approver', 'delegate')),
    'to_check', (select count(*) from dc.changes c join dc.documents d on d.id = c.doc_id where c.status = 'checking' and d.checker_id = app.me()),
    'to_approve', (select count(*) from dc.changes c where c.status = 'approving' and app.dc_may_decide(c.id)),
    'my_waiting', (select count(*) from dc.changes c where c.status in ('checking', 'approving') and c.requested_by = app.me() and not app.dc_may_decide(c.id)),
    'reviews_due', (select count(*) from dc.documents d where d.status = 'Effective' and d.next_review <= (now() at time zone 'Asia/Bangkok')::date + app.dc_review_window(d.review_cycle)
       and app.dc_manages(d.id) and not exists (select 1 from dc.changes c where c.doc_id = d.id and c.status in ('checking', 'approving'))),
    'to_ack', (select count(*) from dc.documents d where d.read_ack and d.status in ('Effective', 'Under revision') and d.version is not null and app.dc_sees(d.id)
       and not exists (select 1 from dc.acks k where k.doc_id = d.id and k.version = d.version and k.employee_id = app.me())),
    'to_send', (select count(*) from dc.requirements r cross join lateral unnest(r.units) uu(unit_id) cross join lateral app.dc_periods(r) p
       where r.active and app.dc_can_submit_for(r.id, uu.unit_id) and p.period_start = (select max(x.period_start) from app.dc_periods(r) x)
         and not exists (select 1 from dc.submissions s where s.requirement_id = r.id and s.unit_id = uu.unit_id and s.period_start = p.period_start and s.status <> 'returned')),
    'to_accept', (select count(*) from dc.submissions s where s.status = 'submitted' and app.dc_req_sets(s.requirement_id) and s.submitted_by is distinct from app.me()))
  where app.me() is not null;
$$;
revoke all on function app.dc_review_window(int) from public, anon;
