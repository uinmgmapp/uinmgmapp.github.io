-- Phones used while the activation rule is off are remembered as activated.
create or replace function public.device_checkin(p_kind text, p_label text, p_device text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); sid uuid := app.session_id(); me uuid := app.me_session(); pol jsonb; mine timestamptz;
  newer uuid; ended int := 0; r record; act boolean := true;
begin
  if me is null or sid is null then return jsonb_build_object('ok', false); end if;
  if p_kind not in ('web', 'field') then raise exception 'Unknown app.'; end if;
  pol := coalesce((select value from app.settings where key = 'devices.policy'), '{}'::jsonb);
  if p_kind = 'field' and coalesce((pol->>'field_activation')::boolean, true) then
    act := exists (select 1 from app.phone_activations a where a.employee_id = me and a.device_key = left(p_device, 64));
  elsif p_kind = 'field' and p_device is not null then
    -- while the rule is off, phones in use are remembered, so they keep working when it is turned on
    insert into app.phone_activations (employee_id, device_key, label) values (me, left(p_device, 64), left(p_label, 120)) on conflict do nothing;
  end if;
  insert into app.devices (session_id, user_id, employee_id, kind, label, device_key, activated)
  values (sid, uid, me, p_kind, left(p_label, 120), left(p_device, 64), act)
  on conflict (session_id) do update set kind = excluded.kind, label = excluded.label, device_key = excluded.device_key,
    activated = excluded.activated, last_seen = now();
  if not act then return jsonb_build_object('ok', true, 'needs_code', true); end if;
  select s.created_at into mine from auth.sessions s where s.id = sid;
  for r in
    select d.session_id, s.created_at from app.devices d join auth.sessions s on s.id = d.session_id
    where d.user_id = uid and d.ended_at is null and d.session_id <> sid and d.activated
      and (coalesce((pol->>'one_total')::boolean, false)
           or (d.kind = 'web' and p_kind = 'web' and coalesce((pol->>'one_web')::boolean, true))
           or (d.kind = 'field' and p_kind = 'field' and coalesce((pol->>'one_field')::boolean, true)))
  loop
    if r.created_at > mine then newer := r.session_id;
    else perform app.end_session(r.session_id, 'newer sign-in'); ended := ended + 1;
    end if;
  end loop;
  if newer is not null then
    perform app.end_session(sid, 'newer sign-in');
    return jsonb_build_object('ok', false);
  end if;
  return jsonb_build_object('ok', true, 'ended', ended);
end $$;
