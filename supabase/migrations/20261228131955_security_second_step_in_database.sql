-- Security review 2026-12-28 (H1, H2): the database itself now requires the second step and a registered device.
-- Before, app.me() let any signed-in employee through unless their session had an unactivated device,
-- so a password alone, used straight against the API, reached everything the apps protect behind the second step.
--
-- app.me() now returns the employee only when this sign-in:
--   * is registered as a device (device_checkin), activated and not ended, and
--   * is the field app on an activated phone, or has passed the second step (authenticator code, passkey or phone approval).
-- Steps that run before the second step use app.me_session() instead: device check-in and activation (already),
-- asking for a phone approval, and reading the device policy and own device list.

create or replace function app.me()
 returns uuid
 language sql
 stable security definer
 set search_path to ''
as $function$
  select app.me_session()
  where exists (
    select 1 from app.devices d
    where d.session_id = (select app.session_id())
      and d.activated and d.ended_at is null
      and (d.kind = 'field' or (select app.aal2())));
$function$;

create or replace function public.device_policy()
 returns jsonb
 language sql
 stable security definer
 set search_path to ''
as $function$
  -- read before the second step (whether "Approve on my phone" is offered)
  select coalesce((select value from app.settings where key = 'devices.policy'), '{}'::jsonb) where app.me_session() is not null;
$function$;

create or replace function public.device_list()
 returns table(session_id uuid, kind text, label text, signed_in timestamp with time zone, last_seen timestamp with time zone, this_device boolean)
 language sql
 stable security definer
 set search_path to ''
as $function$
  -- own devices only; read before the second step on a phone (to end a web sign-in there)
  select d.session_id, d.kind, d.label, s.created_at, greatest(d.last_seen, coalesce(s.refreshed_at, s.created_at)), d.session_id = app.session_id()
  from app.devices d join auth.sessions s on s.id = d.session_id
  where d.user_id = auth.uid() and d.ended_at is null and app.me_session() is not null
  order by d.last_seen desc;
$function$;

create or replace function public.approval_request(p_label text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
-- asked from a computer before the second step, so it identifies the person by the sign-in alone (app.me_session)
declare me uuid := app.me_session(); sid uuid := app.session_id(); c int; ch int[]; r app.phone_approvals; n int;
begin
  if me is null or sid is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if not app.phone_approval_on() then raise exception 'Approving on your phone is turned off. Use the authenticator code.'; end if;
  if not exists (select 1 from app.devices d where d.employee_id = me and d.kind = 'field' and d.activated and d.ended_at is null) then
    raise exception 'Your phone is not signed in to the field app. Use the authenticator code.'; end if;
  select count(*) into n from app.phone_approvals p where p.employee_id = me and p.created_at > now() - interval '10 minutes';
  if n >= 3 then raise exception 'Too many requests. Wait a few minutes or use the authenticator code.'; end if;
  update app.phone_approvals set status = 'expired' where session_id = sid and status = 'pending';
  c := 10 + floor(random() * 90)::int;
  ch := array[c] || array(select distinct z.y from (select 10 + floor(random() * 90)::int y from generate_series(1, 20)) z where z.y <> c limit 2);
  select array_agg(x order by random()) into ch from unnest(ch) x;
  insert into app.phone_approvals (employee_id, user_id, session_id, label, code, choices)
  values (me, auth.uid(), sid, left(p_label, 80), c, ch) returning * into r;
  perform audit.write('app.phone_approvals', r.id::text, 'request', null, jsonb_build_object('label', r.label));
  perform app.bcp_push(array[me], 'Confirm it is you', 'Workplace on ' || coalesce(r.label, 'a computer') || ' is asking. Open to approve.', '/field/#approve', 'approve-' || r.id);
  return jsonb_build_object('id', r.id, 'code', r.code, 'expires_at', r.expires_at);
end $function$;

-- An employee's own row was readable by the sign-in alone (auth.uid); it now follows the same check as everything else.
alter policy read_employees on people.employees
  using ((id = (select app.me())) or (select app.is_hr()) or (supervisor_id = (select app.me())));
