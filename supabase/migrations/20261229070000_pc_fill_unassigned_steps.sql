-- Requests sent before an approver was named keep an empty step. When settings are saved, steps still waiting
-- (or pending) with nobody set pick up the IT division manager / Accounting / MD now named, with their delegates.
-- Applied live as pc_fill_unassigned_steps; pc_settings_save (as in 20261229060000, plus 'acct_self') now ends with perform app.pc_fill_unassigned().
create or replace function app.pc_fill_unassigned()
returns void language plpgsql security definer set search_path = '' as $$
declare s jsonb := (select data from pc.settings where id = 1);
begin
  update pc.approvals a set approver_id = nullif(s->>(m.k || '_id'), '')::uuid, backup_id = nullif(s->>(m.k || '_backup_id'), '')::uuid
    from (values ('it_mgr', 'it_mgr'), ('accounting', 'acct'), ('md', 'md')) as m(kind, k), pc.requisitions r
   where a.kind = m.kind and r.id = a.req_id and r.status = 'pending' and a.status in ('waiting', 'pending')
     and a.approver_id is null and a.backup_id is null and nullif(s->>(m.k || '_id'), '') is not null;
end $$;
revoke all on function app.pc_fill_unassigned() from public, anon, authenticated;
select app.pc_fill_unassigned();
