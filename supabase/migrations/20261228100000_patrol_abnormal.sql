-- Patrol: after scanning a checkpoint the patroller marks it Normal or Abnormal, with an optional comment
-- (a comment is required for Abnormal). Earlier scans stay as they are and read as Normal.
alter table ops.patrol_scans add column if not exists abnormal boolean not null default false;

create or replace view public.patrol_scans with (security_invoker = on) as
  select p.id, p.checkpoint_id, c.code as checkpoint_code, c.name as checkpoint_name, c.site_id, p.employee_id,
         app.person_name(p.employee_id) as employee_name, p.scanned_at, p.device_time, p.note, p.abnormal
  from ops.patrol_scans p join ops.checkpoints c on c.id = p.checkpoint_id;

drop function if exists public.patrol_scan(uuid, text, timestamptz, double precision, double precision, text);
create function public.patrol_scan(p_id uuid, p_code text, p_device_time timestamptz default null,
  p_lat double precision default null, p_lng double precision default null, p_note text default null, p_abnormal boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); c ops.checkpoints;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if not (app.can('field', 'patrol.do') or app.is_fac()) then raise exception 'Patrols are recorded with the field app.' using errcode = '42501'; end if;
  if coalesce(p_abnormal, false) and nullif(trim(p_note), '') is null then raise exception 'Say what is abnormal.'; end if;
  select * into c from ops.checkpoints where upper(code) = upper(trim(p_code)) and active;
  if not found then raise exception 'This QR code is not a checkpoint.'; end if;
  insert into ops.patrol_scans (id, checkpoint_id, employee_id, device_time, lat, lng, note, abnormal)
  values (p_id, c.id, me, least(coalesce(p_device_time, now()), now()), p_lat, p_lng, left(nullif(trim(p_note), ''), 1000), coalesce(p_abnormal, false))
  on conflict (id) do nothing;
  return jsonb_build_object('code', c.code, 'name', c.name, 'site_id', c.site_id);
end $$;
revoke all on function public.patrol_scan(uuid, text, timestamptz, double precision, double precision, text, boolean) from public, anon;
grant execute on function public.patrol_scan(uuid, text, timestamptz, double precision, double precision, text, boolean) to authenticated;
