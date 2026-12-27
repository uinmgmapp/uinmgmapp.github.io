-- bcp_call: a person with no leader could be marked by anyone (null comparison); a phone call that reached someone now counts as the latest word on them.
create or replace function public.bcp_call(p_event uuid, p_emp uuid, p_result text) returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); r bcp.recipients;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if p_result not in ('safe', 'help', 'no_answer') then raise exception 'Choose what happened.'; end if;
  select * into r from bcp.recipients where event_id = p_event and employee_id = p_emp for update;
  if r.event_id is null then raise exception 'This person was not part of this alert.'; end if;
  if not (coalesce(r.leader_id = me, false) or coalesce(r.backup_id = me, false) or app.bcp_coord()) then
    raise exception 'Only their leader, backup or a BCP coordinator can record this.' using errcode = '42501'; end if;
  if not exists (select 1 from bcp.events e where e.id = p_event and e.status = 'active') then raise exception 'This alert has closed.'; end if;
  update bcp.recipients set call_result = p_result, called_by = me, called_at = now() where event_id = p_event and employee_id = p_emp;
end $$;

create or replace function app.bcp_summary(p_event uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  with r as (select x.*, case when x.call_result in ('safe', 'help') then x.call_result else x.answer end eff,
                    coalesce(x.answered_at, case when x.call_result in ('safe', 'help') then x.called_at end) reached_at
             from bcp.recipients x where x.event_id = p_event),
  e as (select * from bcp.events where id = p_event),
  o as (select r.reached_at, row_number() over (order by r.reached_at) rn from r where r.reached_at is not null)
  select jsonb_build_object('total', (select count(*) from r), 'answered', (select count(*) from r where answer is not null),
    'reached', (select count(*) from r where reached_at is not null), 'safe', (select count(*) from r where eff = 'safe'),
    'help', (select count(*) from r where eff = 'help'), 'not_affected', (select count(*) from r where eff = 'na'),
    'no_answer', (select count(*) from r where reached_at is null),
    'min_to_80', (select round(extract(epoch from (o.reached_at - e.started_at)) / 60) from o, e where o.rn = ceil(0.8 * (select count(*) from r)) limit 1),
    'min_to_all', case when (select count(*) from r where reached_at is null) = 0 then (select round(extract(epoch from (max(r.reached_at) - e.started_at)) / 60) from r, e group by e.started_at) end);
$$;
revoke all on function app.bcp_summary(uuid) from public, anon, authenticated;
