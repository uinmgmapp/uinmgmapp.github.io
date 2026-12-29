-- "Allow self-approval" at the Accounting step (acct_self): the named Accounting approver or delegate
-- can approve the Accounting step of their own request (tagged Self-approved, audit-logged). Applied live as pc_accounting_self_approve.
create or replace function app.pc_can_decide(a pc.approvals, p_requester uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.me() is not null and a.status = 'pending' and (
    (app.me() <> p_requester and (
        (a.kind = 'it' and app.can('it', 'purchase.check')) or (a.kind = 'facility' and app.can('facility', 'purchase.check'))
     or (a.kind in ('supervisor', 'ladder', 'it_mgr', 'accounting', 'md') and app.me() in (a.approver_id, a.backup_id))
     or (a.kind in ('supervisor', 'ladder', 'it_mgr', 'accounting', 'md') and app.can('procurement', 'approve.unassigned')
         and (a.approver_id is null or a.approver_id = p_requester) and (a.backup_id is null or a.backup_id = p_requester))))
    or (app.me() = p_requester and a.kind = 'supervisor' and a.approver_id is null
        and coalesce((select (s.data->>'sup_self')::boolean from pc.settings s where s.id = 1), false)
        and not exists (select 1 from people.employees e where e.id = p_requester and e.supervisor_id is not null))
    or (app.me() = p_requester and a.kind = 'accounting' and app.me() in (a.approver_id, a.backup_id)
        and coalesce((select (s.data->>'acct_self')::boolean from pc.settings s where s.id = 1), false)));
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
  if own and a.kind not in ('supervisor', 'accounting') then raise exception 'You cannot approve your own requisition.' using errcode = '42501'; end if;
  if not coalesce(app.pc_can_decide(a, r.employee_id), false) then
    if own then raise exception 'You cannot approve your own requisition.' using errcode = '42501'; end if;
    raise exception 'This step is not yours to decide.' using errcode = '42501';
  end if;
  if not p_approve and coalesce(trim(p_note), '') = '' then raise exception 'Say why it is turned down.'; end if;
  update pc.approvals set status = case when p_approve then 'approved' else 'rejected' end, decided_by = me, decided_at = now(),
         note = nullif(trim(p_note), ''), self_approved = own where id = a.id;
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

create or replace function public.pc_settings_save(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_right_mfa('procurement', 'settings'); k text;
begin
  foreach k in array array['it_mgr', 'acct', 'md'] loop
    if nullif(p->>(k || '_id'), '') is not null and p->>(k || '_id') = p->>(k || '_backup_id') then
      raise exception 'The acting or delegate must be someone other than the approver.';
    end if;
  end loop;
  if coalesce(nullif(p->>'md_above', '')::numeric, 0) < 0 then raise exception 'The Managing Director amount cannot be negative.'; end if;
  if coalesce(p->>'review_rule', 'block') not in ('block', 'warn', 'off') then raise exception 'Unknown supplier review rule.'; end if;
  update pc.settings set data = (select jsonb_object_agg(k2, case when v = '""'::jsonb then 'null'::jsonb else v end) from jsonb_each(p) as t(k2, v)
     where k2 in ('it_mgr_id', 'it_mgr_backup_id', 'acct_id', 'acct_backup_id', 'md_id', 'md_backup_id', 'md_above', 'sup_self', 'acct_self',
                  'quotes_above', 'quotes_min', 'single_source', 'review_rule', 'it_check', 'ga_check', 'vat_pct', 'po_terms', 'po_terms_th', 'categories')), updated_at = now()
   where id = 1;
  return public.pc_settings();
end $$;
