-- Rolls back 20261229010000 at the user's request (2026-12-29): the approval rule is as it was before.
-- Nobody, Admin included, decides a step on their own purchase request; steps with no approver go to holders of
-- "Approve steps that have no approver set". The self_approved column and its audit rows stay as the record of
-- the four steps decided while the rule was on.
create or replace function app.pc_can_decide(a pc.approvals, p_requester uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.me() is not null and app.me() <> p_requester and a.status = 'pending' and (
      (a.kind = 'it' and app.can('it', 'purchase.check')) or (a.kind = 'facility' and app.can('facility', 'purchase.check'))
   or (a.kind in ('supervisor', 'ladder') and app.me() in (a.approver_id, a.backup_id))
   or (a.kind in ('supervisor', 'ladder') and app.can('procurement', 'approve.unassigned') and (a.approver_id is null or a.approver_id = p_requester) and (a.backup_id is null or a.backup_id = p_requester)));
$$;

create or replace function public.pc_decide(p_approval uuid, p_approve boolean, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); a pc.approvals; r pc.requisitions;
begin
  perform app.need_mfa();
  select * into a from pc.approvals where id = p_approval for update;
  if a.id is null then raise exception 'Approval not found.'; end if;
  select * into r from pc.requisitions where id = a.req_id for update;
  if r.status <> 'pending' then raise exception 'This requisition is no longer waiting for approval.'; end if;
  if r.employee_id = me then raise exception 'You cannot approve your own requisition.' using errcode = '42501'; end if;
  if not coalesce(app.pc_can_decide(a, r.employee_id), false) then raise exception 'This step is not yours to decide.' using errcode = '42501'; end if;
  if not p_approve and coalesce(trim(p_note), '') = '' then raise exception 'Say why it is turned down.'; end if;
  update pc.approvals set status = case when p_approve then 'approved' else 'rejected' end, decided_by = me, decided_at = now(), note = nullif(trim(p_note), '') where id = a.id;
  if p_approve then perform app.pc_advance(r.id);
  else
    update pc.approvals set status = 'skipped' where req_id = r.id and status in ('waiting', 'pending');
    update pc.requisitions set status = 'rejected', decided_at = now(), note = nullif(trim(p_note), '') where id = r.id;
  end if;
  return (select to_jsonb(x) from pc.requisitions x where x.id = r.id);
end $$;
