-- Rights per activity: tools for switching a platform over, then the IT platform.

alter table people.roles add column if not exists defaults jsonb;

-- swap a piece of a function's body (spaces and line breaks may differ); every occurrence; fails if it is not there
create or replace function app.mig_swap(p_fn text, p_old text, p_new text) returns int
language plpgsql set search_path = '' as $$
declare src text := pg_get_functiondef(p_fn::regprocedure);
  pat text := regexp_replace(regexp_replace(p_old, '([.^$*+?()\[\]{}|\\])', '\\\1', 'g'), '\s+', '\\s+', 'g'); n int;
begin
  select count(*) into n from regexp_matches(src, pat, 'g');
  if n = 0 then
    if position(p_new in src) > 0 then return 0; end if;   -- already swapped
    raise exception 'mig_swap: % does not contain: %', p_fn, p_old;
  end if;
  execute regexp_replace(src, pat, p_new, 'g');
  return n;
end $$;
revoke all on function app.mig_swap(text, text, text) from public, anon, authenticated;

-- mark a platform as using rights
create or replace function app.mig_ready(p text) returns void
language sql set search_path = '' as $$
  insert into app.settings (key, value, updated_at) values ('rights.ready', jsonb_build_array(p), now())
  on conflict (key) do update set value = case when app.settings.value ? p then app.settings.value else app.settings.value || jsonb_build_array(p) end, updated_at = now();
$$;
revoke all on function app.mig_ready(text) from public, anon, authenticated;

-- a built-in role's rights (and its default) set to a list
create or replace function app.mig_role(p_id text, p_rights text[]) returns void
language sql set search_path = '' as $$
  update people.roles r set rights = r.rights || jsonb_build_object(r.platform, to_jsonb(p_rights)),
    defaults = coalesce(r.defaults, '{}'::jsonb) || jsonb_build_object(r.platform, to_jsonb(p_rights)), updated_at = now()
  where r.id = p_id;
$$;
revoke all on function app.mig_role(text, text[]) from public, anon, authenticated;

create or replace function public.admin_roles() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform app.need_admin();
  return jsonb_build_object(
    'ready', coalesce((select s.value from app.settings s where s.key = 'rights.ready'), '[]'::jsonb),
    'rights', coalesce((select jsonb_agg(jsonb_build_object('platform', r.platform, 'key', r.key, 'label', r.label, 'label_th', r.label_th, 'grp', r.grp) order by r.platform, r.sort, r.key) from app.rights r), '[]'::jsonb),
    'roles', coalesce((select jsonb_agg(jsonb_build_object('id', ro.id, 'name', ro.name, 'name_th', ro.name_th, 'description', ro.description, 'builtin', ro.builtin,
        'platform', ro.platform, 'rights', ro.rights, 'defaults', ro.defaults, 'updated_at', ro.updated_at,
        'people', case when ro.builtin then (select count(*) from people.access a where ro.id = a.platform || '.' || a.role)
                       else (select count(*) from people.user_roles u where u.role_id = ro.id) end) order by ro.builtin, ro.platform, ro.name) from people.roles ro), '[]'::jsonb),
    'assigned', coalesce((select jsonb_object_agg(u.employee_id, u.role_id) from people.user_roles u), '{}'::jsonb));
end $$;

-- ---------- IT ----------
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('it', 'access.complete', 'Complete the IT step of access requests (grant or remove)', 'ดำเนินการขั้นไอทีของคำขอสิทธิ์ (ให้หรือถอน)', 'Access requests', 10),
  ('it', 'access.request_any', 'Ask for system access for anyone, not only their own team', 'ขอสิทธิ์ระบบให้ใครก็ได้ ไม่เฉพาะทีมตัวเอง', 'Access requests', 11),
  ('it', 'access.record', 'Record or remove existing access directly', 'บันทึกหรือถอนสิทธิ์ที่มีอยู่โดยตรง', 'Access requests', 12),
  ('it', 'review.run', 'Start and close access reviews', 'เริ่มและปิดการทบทวนสิทธิ์', 'Access reviews', 20),
  ('it', 'review.decide', 'Decide any review item, not only as system owner', 'ตัดสินทุกรายการทบทวน ไม่เฉพาะในฐานะเจ้าของระบบ', 'Access reviews', 21),
  ('it', 'change.edit', 'Log and edit changes', 'บันทึกและแก้ไขการเปลี่ยนแปลง', 'Change log', 30),
  ('it', 'change.do', 'Record how a change went', 'บันทึกผลการเปลี่ยนแปลง', 'Change log', 31),
  ('it', 'change.close', 'Review and close changes', 'ตรวจและปิดการเปลี่ยนแปลง', 'Change log', 32),
  ('it', 'change.cancel', 'Cancel changes not yet carried out', 'ยกเลิกการเปลี่ยนแปลงที่ยังไม่ได้ทำ', 'Change log', 33),
  ('it', 'change.approve', 'Approve changes to systems with no owner', 'อนุมัติการเปลี่ยนแปลงของระบบที่ไม่มีเจ้าของ', 'Change log', 34),
  ('it', 'leavers.view', 'See leavers who still have system access', 'ดูผู้ลาออกที่ยังมีสิทธิ์ระบบ', 'Leavers and people', 40),
  ('it', 'people.view', 'Pick anyone in the company in IT lists', 'เลือกทุกคนในบริษัทในรายการของไอที', 'Leavers and people', 41),
  ('it', 'purchase.check', 'Do the IT check on purchase requests', 'ตรวจสอบคำขอซื้อในฐานะไอที', 'Other platforms', 50),
  ('it', 'intake.register', 'Register IT equipment received from Procurement', 'ลงทะเบียนอุปกรณ์ไอทีที่รับจากฝ่ายจัดซื้อ', 'Other platforms', 51)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;

select app.mig_role('it.member', array['access.complete', 'access.request_any', 'access.record', 'review.run', 'review.decide', 'change.edit', 'change.do',
  'change.close', 'change.cancel', 'change.approve', 'leavers.view', 'people.view', 'purchase.check', 'intake.register']);

select app.mig_swap('public.access_decide(uuid,boolean,text)', $o$if not app.is_it() then raise exception 'Only IT can complete this step.'$o$, $n$if not app.can('it', 'access.complete') then raise exception 'Only IT can complete this step.'$n$);
select app.mig_swap('public.access_request(uuid,uuid,text,text,date,text)', $o$and not app.is_it() then raise exception 'You can ask for yourself$o$, $n$and not app.can('it', 'access.request_any') then raise exception 'You can ask for yourself$n$);
select app.mig_swap('public.change_cancel(uuid,text)', $o$app.need_it()$o$, $n$app.need_right('it', 'change.cancel')$n$);
select app.mig_swap('public.change_close(uuid,text)', $o$app.need_it()$o$, $n$app.need_right('it', 'change.close')$n$);
select app.mig_swap('public.change_done(uuid,text,text,timestamptz,timestamptz)', $o$app.need_it()$o$, $n$app.need_right('it', 'change.do')$n$);
select app.mig_swap('public.change_save(jsonb)', $o$app.need_it()$o$, $n$app.need_right('it', 'change.edit')$n$);
select app.mig_swap('public.change_decide(uuid,boolean,text)', $o$(who is null and app.is_it())$o$, $n$(who is null and app.can('it', 'change.approve'))$n$);
select app.mig_swap('public.it_leavers()', $o$where app.is_it() and$o$, $n$where app.can('it', 'leavers.view') and$n$);
select app.mig_swap('public.it_people()', $o$(app.is_it() or e.id = app.me()$o$, $n$(app.can('it', 'people.view') or e.id = app.me()$n$);
select app.mig_swap('public.it_record_access(uuid,uuid,text,boolean)', $o$if not app.is_it() then$o$, $n$if not app.can('it', 'access.record') then$n$);
select app.mig_swap('public.it_review_close(uuid)', $o$if not app.is_it() then$o$, $n$if not app.can('it', 'review.run') then$n$);
select app.mig_swap('public.it_review_start(text,uuid,date)', $o$if not app.is_it() then$o$, $n$if not app.can('it', 'review.run') then$n$);
select app.mig_swap('public.review_decide(uuid,boolean,text)', $o$and not app.is_it() then$o$, $n$and not app.can('it', 'review.decide') then$n$);
select app.mig_swap('app.pc_can_decide(pc.approvals,uuid)', $o$(a.kind = 'it' and app.is_it())$o$, $n$(a.kind = 'it' and app.can('it', 'purchase.check'))$n$);
select app.mig_swap('app.pc_sees_req(uuid)', $o$(a.kind = 'it' and app.is_it())$o$, $n$(a.kind = 'it' and app.can('it', 'purchase.check'))$n$);
select app.mig_swap('public.pc_intake_done(uuid,uuid[])', $o$(i.team = 'it' and app.is_it())$o$, $n$(i.team = 'it' and app.can('it', 'intake.register'))$n$);

select app.mig_ready('it');
