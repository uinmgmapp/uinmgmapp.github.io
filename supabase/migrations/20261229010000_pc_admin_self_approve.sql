-- Procurement: an Admin can decide approval steps that have no approver (no supervisor set), including on their own
-- purchase request (user's request, 2026-12-29). Everyone else still cannot decide their own request.
-- A self-decided step is marked self_approved and written to the audit log, so it stays visible.
alter table pc.approvals add column if not exists self_approved boolean not null default false;

create or replace function app.pc_can_decide(a pc.approvals, p_requester uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.me() is not null and (app.me() <> p_requester or app.is_admin()) and a.status = 'pending' and (
      (a.kind = 'it' and app.can('it', 'purchase.check')) or (a.kind = 'facility' and app.can('facility', 'purchase.check'))
   or (a.kind in ('supervisor', 'ladder') and app.me() in (a.approver_id, a.backup_id))
   or (a.kind in ('supervisor', 'ladder') and (app.can('procurement', 'approve.unassigned') or app.is_admin())
       and (a.approver_id is null or a.approver_id = p_requester) and (a.backup_id is null or a.backup_id = p_requester)));
$$;

create or replace function public.pc_decide(p_approval uuid, p_approve boolean, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); a pc.approvals; r pc.requisitions; own boolean;
begin
  perform app.need_mfa();
  select * into a from pc.approvals where id = p_approval for update;
  if a.id is null then raise exception 'Approval not found.'; end if;
  select * into r from pc.requisitions where id = a.req_id for update;
  if r.status <> 'pending' then raise exception 'This requisition is no longer waiting for approval.'; end if;
  own := r.employee_id = me;
  if own and not app.is_admin() then raise exception 'You cannot approve your own requisition.' using errcode = '42501'; end if;
  if not coalesce(app.pc_can_decide(a, r.employee_id), false) then raise exception 'This step is not yours to decide.' using errcode = '42501'; end if;
  if not p_approve and coalesce(trim(p_note), '') = '' then raise exception 'Say why it is turned down.'; end if;
  update pc.approvals set status = case when p_approve then 'approved' else 'rejected' end, decided_by = me, decided_at = now(),
         note = nullif(trim(p_note), ''), self_approved = own
   where id = a.id;
  if own then
    perform audit.write('pc.approval', a.id::text, case when p_approve then 'self_approved' else 'self_rejected' end, null,
      jsonb_build_object('requisition', r.ref, 'step', a.step, 'label', a.label, 'total', r.total, 'note', nullif(trim(p_note), '')));
  end if;
  if p_approve then perform app.pc_advance(r.id);
  else
    update pc.approvals set status = 'skipped' where req_id = r.id and status in ('waiting', 'pending');
    update pc.requisitions set status = 'rejected', decided_at = now(), note = nullif(trim(p_note), '') where id = r.id;
  end if;
  return (select to_jsonb(x) from pc.requisitions x where x.id = r.id);
end $$;

create or replace view public.pc_approvals with (security_invoker = true) as
 select a.id, a.req_id, a.step, a.kind, a.label, a.label_th, a.approver_id, a.backup_id, a.status, a.decided_by, a.decided_at, a.note,
    app.person_name(a.approver_id) as approver_name, app.person_name(a.backup_id) as backup_name, app.person_name(a.decided_by) as decided_by_name,
    app.pc_can_decide(a.*, r.employee_id) as can_decide, a.self_approved
   from pc.approvals a join pc.requisitions r on r.id = a.req_id;

create or replace view public.pc_requisitions with (security_invoker = true) as
 select r.id, r.ref, r.employee_id, r.unit_id, r.site_id, r.needed_by, r.reason, r.supplier_hint, r.files, r.total, r.status, r.decided_at, r.note,
    r.created_at, r.updated_at, app.person_name(r.employee_id) as employee_name, u.name as unit_name, st.code as site_code, st.name as site_name,
    ((select count(*) from pc.req_lines l where l.req_id = r.id))::integer as lines_n,
    (select a.label from pc.approvals a where a.req_id = r.id and a.status = 'pending' order by a.step limit 1) as waiting_on,
    (exists (select 1 from pc.approvals a where a.req_id = r.id and app.pc_can_decide(a.*, r.employee_id))) as can_decide,
    (exists (select 1 from pc.approvals a where a.req_id = r.id and a.self_approved)) as self_approved
   from pc.requisitions r
     left join people.units u on u.id = r.unit_id
     left join ops.sites st on st.id = r.site_id;
