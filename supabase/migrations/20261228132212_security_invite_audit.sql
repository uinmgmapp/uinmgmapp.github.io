-- Security review 2026-12-28 (M1): every invitation, and every invitation or password link handed to HR or an admin
-- while company email is not set up, is written to the audit log by the person who asked for it.
create or replace function public.invite_audit(p_email text, p_kind text)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
begin
  if app.me() is null or not (app.is_admin() or app.can('hr', 'people.invite') or (not app.rights_ready('hr') and app.has_access('hr'))) then
    raise exception 'Only HR or an admin can send invitations.' using errcode = '42501';
  end if;
  if p_kind not in ('invite_email', 'invite_link', 'password_link') then raise exception 'Unknown kind.'; end if;
  perform audit.write('auth.invitation', lower(trim(p_email)), p_kind, null, jsonb_build_object('email', lower(trim(p_email))));
end $function$;
revoke all on function public.invite_audit(text, text) from public, anon;
grant execute on function public.invite_audit(text, text) to authenticated, service_role;
