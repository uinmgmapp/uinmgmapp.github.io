-- 2026-12-29 user: "could help reset this page? there is no license add yet".
-- A licence row now counts as added only once a trial starts or uinmgm turns it on (added_at). App licences lists only added
-- ones; Marketplace lists every app. The old test rows are reset to never added. Prices (which hang off these rows) stay.
alter table app.licences add column if not exists added_at timestamptz;
update app.licences set active = false, added_at = null, plan = 'standard', seats = null, ends_on = null, note = null,
  trial_used_on = null, starts_on = (now() at time zone 'Asia/Bangkok')::date, updated_by = null
where true;

create or replace function public.admin_licences()
 returns table(app text, plan text, licence_key text, seats integer, starts_on date, ends_on date, active boolean, note text, state text, seats_used integer, updated_by_name text, updated_at timestamp with time zone)
 language sql stable security definer set search_path to ''
as $function$
  select l.app, l.plan, l.licence_key, l.seats, l.starts_on, l.ends_on, l.active, l.note,
    case when not l.active then 'off' when l.starts_on > (now() at time zone 'Asia/Bangkok')::date then 'future'
         when l.ends_on is not null and l.ends_on < (now() at time zone 'Asia/Bangkok')::date then 'expired'
         when l.ends_on is not null and l.ends_on < (now() at time zone 'Asia/Bangkok')::date + 30 then 'ending' else 'active' end,
    app.licence_seats_used(l.app),
    app.person_name(l.updated_by), l.updated_at
  from app.licences l where app.is_admin() and l.added_at is not null order by l.app;
$function$;

-- Marketplace: every app, with its state ('none' = never added)
create or replace function public.mk_info() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare today date := (now() at time zone 'Asia/Bangkok')::date;
begin
  if not app.is_admin() then raise exception 'Only an admin can do this.' using errcode = '42501'; end if;
  return jsonb_build_object(
    'catalog', coalesce((select jsonb_agg(jsonb_build_object('app', l.app, 'plan', l.plan, 'ends_on', l.ends_on,
        'state', case when l.added_at is null then 'none' when not l.active then 'off' when l.starts_on > today then 'future'
          when l.ends_on is not null and l.ends_on < today then 'expired' when l.ends_on is not null and l.ends_on < today + 30 then 'ending' else 'active' end)
        order by l.app) from app.licences l), '[]'::jsonb),
    'prices', coalesce((select jsonb_agg(jsonb_build_object('app', p.app, 'plan', p.plan, 'base_fee', p.base_fee, 'seat_fee', p.seat_fee)) from app.licence_prices p), '[]'::jsonb),
    'trials', coalesce((select jsonb_object_agg(l.app, l.trial_used_on) from app.licences l where l.trial_used_on is not null), '{}'::jsonb),
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'app', r.app, 'plan', r.plan, 'seats', r.seats, 'note', r.note, 'status', r.status,
        'requested_at', r.requested_at, 'by', app.person_name(r.requested_by), 'decided_at', r.decided_at, 'decided_note', r.decided_note) order by r.requested_at desc)
      from app.licence_requests r where r.requested_at > now() - interval '180 days'), '[]'::jsonb),
    'trial_days', 30);
end $$;

create or replace function public.mk_trial(p_app text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); l app.licences; today date := (now() at time zone 'Asia/Bangkok')::date;
begin
  select * into l from app.licences where app = p_app for update;
  if l.app is null then raise exception 'Unknown app.'; end if;
  if l.added_at is not null and l.active and (l.ends_on is null or l.ends_on >= today) then raise exception 'This app is already on.'; end if;
  if l.trial_used_on is not null then raise exception 'The free trial for this app was already used. Ask to buy it instead.'; end if;
  update app.licences set plan = 'trial', seats = null, starts_on = today, ends_on = today + 30, active = true, added_at = coalesce(added_at, now()),
    note = 'Free trial from Marketplace', trial_used_on = today, licence_key = coalesce(nullif(licence_key, ''), app.licence_key()), updated_by = me
  where app = p_app;
  perform audit.write('app.licences', p_app, 'trial started', null, jsonb_build_object('ends_on', today + 30));
end $$;

create or replace function public.vb_licences() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform vendor.me();
  return jsonb_build_object(
    'licences', coalesce((select jsonb_agg(jsonb_build_object('app', l.app, 'plan', l.plan, 'seats', l.seats, 'starts_on', l.starts_on, 'ends_on', l.ends_on,
        'active', l.active, 'added', l.added_at is not null, 'note', l.note, 'trial_used_on', l.trial_used_on, 'seats_used', app.licence_seats_used(l.app)) order by l.app) from app.licences l), '[]'::jsonb),
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'app', r.app, 'plan', r.plan, 'seats', r.seats, 'note', r.note, 'status', r.status,
        'requested_at', r.requested_at, 'by', app.person_name(r.requested_by), 'decided_at', r.decided_at, 'decided_note', r.decided_note)
        order by (r.status = 'pending') desc, r.requested_at desc) from app.licence_requests r), '[]'::jsonb));
end $$;

create or replace function public.vb_licence_save(p_app text, p_plan text, p_seats int, p_starts date, p_ends date, p_active boolean, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(true);
begin
  if not exists (select 1 from app.licences where app = p_app) then raise exception 'Unknown app.'; end if;
  if p_plan not in ('trial', 'standard', 'enterprise') then raise exception 'Unknown plan.'; end if;
  if p_starts is null then raise exception 'Enter a start date.'; end if;
  if p_ends is not null and p_ends < p_starts then raise exception 'The end date is before the start date.'; end if;
  if p_seats is not null and p_seats < 1 then raise exception 'Seats must be 1 or more.'; end if;
  update app.licences set plan = p_plan, seats = p_seats, starts_on = p_starts, ends_on = p_ends, active = coalesce(p_active, false),
    added_at = coalesce(added_at, now()), note = nullif(trim(p_note), ''), licence_key = coalesce(nullif(licence_key, ''), app.licence_key()), updated_by = null
  where app = p_app;
  perform vendor.note('licence.save', jsonb_build_object('app', p_app, 'plan', p_plan, 'seats', p_seats, 'starts_on', p_starts, 'ends_on', p_ends, 'active', p_active));
end $$;

create or replace function public.vb_request_decide(p_id uuid, p_ok boolean, p_ends date, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare me vendor.staff := vendor.me(true); r app.licence_requests; today date := (now() at time zone 'Asia/Bangkok')::date;
begin
  select * into r from app.licence_requests where id = p_id for update;
  if r.id is null or r.status <> 'pending' then raise exception 'That request is no longer waiting.'; end if;
  if p_ok then
    if p_ends is not null and p_ends < today then raise exception 'The end date is in the past.'; end if;
    update app.licences set plan = r.plan, seats = r.seats, starts_on = today, ends_on = p_ends, active = true, added_at = coalesce(added_at, now()),
      note = coalesce(nullif(trim(p_note), ''), 'Bought through Marketplace'), licence_key = coalesce(nullif(licence_key, ''), app.licence_key()), updated_by = null
    where app = r.app;
  end if;
  update app.licence_requests set status = case when p_ok then 'approved' else 'declined' end, decided_at = now(), decided_note = nullif(trim(p_note), '') where id = p_id;
  perform vendor.note(case when p_ok then 'request.approve' else 'request.decline' end, jsonb_build_object('app', r.app, 'plan', r.plan, 'seats', r.seats, 'ends_on', p_ends));
end $$;
