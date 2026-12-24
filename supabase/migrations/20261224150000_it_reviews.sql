-- IT platform, part 2: quarterly access reviews (user, Dec 24 20:50 Bangkok "Yes").
-- IT starts a review for a period (all systems or one). Every live access row is copied in as an item for the
-- system's owner (IT when the system has no owner). The reviewer keeps or removes each one; a removal becomes
-- a removal request that waits for IT. Nobody reviews their own access. Every decision needs two-step sign-in.
-- IT closes the review once every item is decided.

create sequence ops.access_review_no;

create table ops.access_reviews (
  id          uuid primary key default gen_random_uuid(),
  ref         text not null unique default 'RV-' || lpad(nextval('ops.access_review_no')::text, 4, '0'),
  title       text not null,
  system_id   uuid references ops.assets(id) on delete set null,
  due_on      date,
  status      text not null default 'open' check (status in ('open', 'closed')),
  created_by  uuid not null references people.employees(id),
  created_at  timestamptz not null default now(),
  closed_by   uuid, closed_at timestamptz
);

create table ops.access_review_items (
  id          uuid primary key default gen_random_uuid(),
  review_id   uuid not null references ops.access_reviews(id) on delete cascade,
  access_id   uuid references ops.system_access(id) on delete set null,
  system_id   uuid not null references ops.assets(id) on delete cascade,
  employee_id uuid not null references people.employees(id) on delete cascade,
  level       text not null,
  reviewer_id uuid references people.employees(id),
  decision    text check (decision in ('keep', 'remove')),
  note        text,
  decided_by  uuid, decided_at timestamptz,
  request_id  uuid references ops.access_requests(id) on delete set null
);
create index on ops.access_review_items (review_id);
create index on ops.access_review_items (reviewer_id) where decision is null;

create trigger track after insert or update or delete on ops.access_reviews for each row execute function audit.track();
create trigger track after insert or update or delete on ops.access_review_items for each row execute function audit.track();

alter table ops.access_reviews enable row level security;
alter table ops.access_review_items enable row level security;
create policy read_ri on ops.access_review_items for select to authenticated using (
  (select app.is_it()) or reviewer_id = (select app.me()) or app.system_owner(system_id) = (select app.me()));
create policy read_rv on ops.access_reviews for select to authenticated using (
  (select app.is_it()) or exists (select 1 from ops.access_review_items i where i.review_id = access_reviews.id
    and (i.reviewer_id = (select app.me()) or app.system_owner(i.system_id) = (select app.me()))));
grant select on ops.access_reviews, ops.access_review_items to authenticated;

create or replace view public.access_reviews with (security_invoker = on) as
  select v.id, v.ref, v.title, v.system_id, (app.system_label(v.system_id)).name as system_name, v.due_on, v.status,
         app.person_name(v.created_by) as created_by_name, v.created_at, app.person_name(v.closed_by) as closed_by_name, v.closed_at,
         (select count(*) from ops.access_review_items i where i.review_id = v.id)::int as items,
         (select count(*) from ops.access_review_items i where i.review_id = v.id and i.decision is not null)::int as decided,
         (select count(*) from ops.access_review_items i where i.review_id = v.id and i.decision = 'remove')::int as removed
  from ops.access_reviews v;
create or replace view public.access_review_items with (security_invoker = on) as
  select i.id, i.review_id, i.system_id, (app.system_label(i.system_id)).code as system_code, (app.system_label(i.system_id)).name as system_name,
         i.employee_id, (app.emp_brief(i.employee_id)).full_name as employee_name, (app.emp_brief(i.employee_id)).status as employee_status,
         i.level, i.reviewer_id, app.person_name(i.reviewer_id) as reviewer_name, i.decision, i.note,
         app.person_name(i.decided_by) as decided_by_name, i.decided_at, i.request_id
  from ops.access_review_items i;
revoke all on public.access_reviews, public.access_review_items from anon;
grant select on public.access_reviews, public.access_review_items to authenticated;

-- IT starts a review: copies today's live access into it
create or replace function public.it_review_start(p_title text, p_system uuid default null, p_due date default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); v ops.access_reviews; n int;
begin
  perform app.need_mfa();
  if not app.is_it() then raise exception 'Only IT can start a review.' using errcode = '42501'; end if;
  if coalesce(trim(p_title), '') = '' then raise exception 'Give the review a name, for example Q1 2027.'; end if;
  if exists (select 1 from ops.access_reviews r where r.status = 'open' and r.system_id is not distinct from p_system) then
    raise exception 'A review for this is already open. Close it first.'; end if;
  insert into ops.access_reviews (title, system_id, due_on, created_by) values (left(trim(p_title), 120), p_system, p_due, me) returning * into v;
  insert into ops.access_review_items (review_id, access_id, system_id, employee_id, level, reviewer_id)
  select v.id, s.id, s.system_id, s.employee_id, s.level,
         -- the owner reviews; IT reviews when there is no owner or the owner holds the access themselves
         case when a.responsible_id is null or a.responsible_id = s.employee_id then null else a.responsible_id end
  from ops.system_access s join ops.assets a on a.id = s.system_id
  where s.removed_at is null and (p_system is null or s.system_id = p_system);
  get diagnostics n = row_count;
  if n = 0 then raise exception 'There is no recorded access to review yet.'; end if;
  return to_jsonb(v) || jsonb_build_object('items', n);
end $$;

-- The reviewer keeps or removes one person's access
create or replace function public.review_decide(p_item uuid, p_keep boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); i ops.access_review_items; v ops.access_reviews; req uuid;
begin
  perform app.need_mfa();
  select * into i from ops.access_review_items where id = p_item for update;
  if not found then raise exception 'Item not found.'; end if;
  select * into v from ops.access_reviews where id = i.review_id;
  if v.status <> 'open' then raise exception 'This review is closed.'; end if;
  if i.employee_id = me then raise exception 'You cannot review your own access.' using errcode = '42501'; end if;
  if i.reviewer_id is distinct from me and not app.is_it() then raise exception 'Only the system owner or IT can review this.' using errcode = '42501'; end if;
  if not p_keep and coalesce(trim(p_note), '') = '' then raise exception 'Say why the access should go.'; end if;
  if not p_keep and i.request_id is null then
    select x.id into req from ops.access_requests x where x.system_id = i.system_id and x.for_id = i.employee_id and x.kind = 'remove'
      and x.status in ('supervisor', 'owner', 'it') limit 1;
    if req is null then
      insert into ops.access_requests (kind, system_id, for_id, requested_by, level, reason, status, owner_by, owner_at)
      values ('remove', i.system_id, i.employee_id, me, i.level, 'Access review ' || v.ref || ': ' || left(p_note, 900), 'it', me, now())
      returning id into req;
    end if;
  end if;
  update ops.access_review_items set decision = case when p_keep then 'keep' else 'remove' end, note = left(p_note, 500),
    decided_by = me, decided_at = now(), request_id = coalesce(req, request_id)
  where id = p_item returning * into i;
  return to_jsonb(i);
end $$;

-- IT closes a review once every item is decided
create or replace function public.it_review_close(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare left_n int;
begin
  perform app.need_mfa();
  if not app.is_it() then raise exception 'Only IT can close a review.' using errcode = '42501'; end if;
  select count(*) into left_n from ops.access_review_items where review_id = p_id and decision is null;
  if left_n > 0 then raise exception '% still waiting for a decision.', left_n; end if;
  update ops.access_reviews set status = 'closed', closed_by = app.me(), closed_at = now() where id = p_id and status = 'open';
  if not found then raise exception 'This review is not open.'; end if;
end $$;

revoke execute on function public.it_review_start(text, uuid, date), public.review_decide(uuid, boolean, text), public.it_review_close(uuid) from public, anon;
grant execute on function public.it_review_start(text, uuid, date), public.review_decide(uuid, boolean, text), public.it_review_close(uuid) to authenticated;
