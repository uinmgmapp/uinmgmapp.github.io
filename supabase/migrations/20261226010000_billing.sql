-- Admin > Billing: a mock of what the company pays for its app licences. Prices per app and plan, a billing cycle, and invoices
-- made from the licences that are on in a period. No payment provider: "Mark paid" only records a reference.

create table app.licence_prices (
  app       text not null references app.licences(app) on delete cascade,
  plan      text not null check (plan in ('trial', 'standard', 'enterprise')),
  base_fee  numeric(12, 2) not null default 0 check (base_fee >= 0),
  seat_fee  numeric(12, 2) not null default 0 check (seat_fee >= 0),
  primary key (app, plan)
);
alter table app.licence_prices enable row level security;

create table app.billing_settings (
  id              boolean primary key default true check (id),
  currency        text not null default 'THB',
  cycle           text not null default 'monthly' check (cycle in ('monthly', 'yearly')),
  annual_discount numeric(5, 2) not null default 10 check (annual_discount between 0 and 100),
  vat             numeric(5, 2) not null default 7 check (vat between 0 and 100),
  bill_to         text,
  updated_by      uuid references people.employees(id) on delete set null,
  updated_at      timestamptz not null default now()
);
create trigger touch before update on app.billing_settings for each row execute function app.touch();
alter table app.billing_settings enable row level security;
insert into app.billing_settings default values;

create table app.invoices (
  id           uuid primary key default gen_random_uuid(),
  no           text not null unique,
  period_start date not null,
  period_end   date not null,
  cycle        text not null,
  currency     text not null,
  lines        jsonb not null,
  subtotal     numeric(14, 2) not null,
  discount     numeric(14, 2) not null,
  vat_rate     numeric(5, 2) not null,
  vat          numeric(14, 2) not null,
  total        numeric(14, 2) not null,
  bill_to      text,
  status       text not null default 'unpaid' check (status in ('unpaid', 'paid', 'void')),
  due_on       date not null,
  paid_on      date,
  paid_ref     text,
  void_reason  text,
  created_by   uuid references people.employees(id) on delete set null,
  created_at   timestamptz not null default now()
);
create unique index invoices_one_per_period on app.invoices (period_start) where status <> 'void';
alter table app.invoices enable row level security;

-- Default prices (THB a month): trial free; standard 1,000 + 150 a seat; enterprise 3,000 + 300 a seat; eGRC 5,000/10,000 + 300/500.
insert into app.licence_prices (app, plan, base_fee, seat_fee)
select l.app, p.plan,
  case p.plan when 'trial' then 0 when 'standard' then case when l.app = 'egrc' then 5000 else 1000 end else case when l.app = 'egrc' then 10000 else 3000 end end,
  case p.plan when 'trial' then 0 when 'standard' then case when l.app = 'egrc' then 300 else 150 end else case when l.app = 'egrc' then 500 else 300 end end
from app.licences l cross join (values ('trial'), ('standard'), ('enterprise')) p(plan)
on conflict do nothing;

-- New licences get a price row too (standard prices), so they show in Billing.
create or replace function app.licence_price_seed() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into app.licence_prices (app, plan, base_fee, seat_fee)
  values (new.app, 'trial', 0, 0), (new.app, 'standard', 1000, 150), (new.app, 'enterprise', 3000, 300) on conflict do nothing;
  return new;
end $$;
create trigger price_seed after insert on app.licences for each row execute function app.licence_price_seed();

create or replace function app.licence_seats_used(p_app text) returns int language sql stable security definer set search_path = '' as $$
  select count(distinct a.employee_id)::int from people.access a join people.employees e on e.id = a.employee_id and e.status = 'active'
  where (p_app = 'egrc' and a.platform = 'portal' and a.role = 'grc') or (p_app <> 'egrc' and a.platform = p_app);
$$;

-- The billing period that holds a day: a calendar month, or 12 months from the first of that month.
create or replace function app.billing_period(p_day date, p_cycle text) returns daterange language sql immutable set search_path = '' as $$
  select daterange(date_trunc('month', p_day)::date,
    (date_trunc('month', p_day) + case when p_cycle = 'yearly' then interval '12 months' else interval '1 month' end)::date, '[)');
$$;

-- Lines and totals for the period that holds p_day: every licence that is on for any part of it (trial lines cost 0).
-- Seats billed are the seats bought, or the people with access when no seat limit is set (at least 1).
create or replace function app.billing_statement(p_day date) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s app.billing_settings; r daterange; months int; ls jsonb; sub numeric; disc numeric; vat numeric;
begin
  select * into s from app.billing_settings;
  r := app.billing_period(p_day, s.cycle);
  months := case when s.cycle = 'yearly' then 12 else 1 end;
  select coalesce(jsonb_agg(x order by x->>'app'), '[]') into ls from (
    select jsonb_build_object('app', l.app, 'plan', l.plan, 'licence_key', l.licence_key, 'seats', b.seats, 'seats_set', l.seats is not null,
      'base_fee', coalesce(p.base_fee, 0), 'seat_fee', coalesce(p.seat_fee, 0), 'months', months,
      'amount', (coalesce(p.base_fee, 0) + coalesce(p.seat_fee, 0) * b.seats) * months,
      'from', greatest(l.starts_on, lower(r)), 'to', least(coalesce(l.ends_on, upper(r) - 1), upper(r) - 1)) x
    from app.licences l
    cross join lateral (select greatest(coalesce(l.seats, app.licence_seats_used(l.app)), 1) seats) b
    left join app.licence_prices p on p.app = l.app and p.plan = l.plan
    where l.active and l.starts_on < upper(r) and (l.ends_on is null or l.ends_on >= lower(r))
  ) q;
  select coalesce(sum((e->>'amount')::numeric), 0) into sub from jsonb_array_elements(ls) e;
  disc := round(case when s.cycle = 'yearly' then sub * s.annual_discount / 100 else 0 end, 2);
  vat := round((sub - disc) * s.vat / 100, 2);
  return jsonb_build_object('period_start', lower(r), 'period_end', upper(r) - 1, 'cycle', s.cycle, 'currency', s.currency, 'lines', ls,
    'subtotal', sub, 'discount', disc, 'vat_rate', s.vat, 'vat', vat, 'total', sub - disc + vat, 'bill_to', s.bill_to);
end $$;

create or replace function public.admin_billing(p_day date default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare d date := coalesce(p_day, (now() at time zone 'Asia/Bangkok')::date);
begin
  if not app.is_admin() then raise exception 'Only an admin can see billing.' using errcode = '42501'; end if;
  return jsonb_build_object(
    'settings', (select to_jsonb(s) - 'id' || jsonb_build_object('updated_by_name', app.person_name(s.updated_by)) from app.billing_settings s),
    'prices', (select coalesce(jsonb_agg(to_jsonb(p) order by p.app, p.plan), '[]') from app.licence_prices p),
    'statement', app.billing_statement(d),
    'invoice', (select to_jsonb(i) from app.invoices i where i.period_start = (app.billing_statement(d)->>'period_start')::date and i.status <> 'void'),
    'invoices', (select coalesce(jsonb_agg(to_jsonb(i) - 'lines' || jsonb_build_object('created_by_name', app.person_name(i.created_by),
        'overdue', i.status = 'unpaid' and i.due_on < (now() at time zone 'Asia/Bangkok')::date) order by i.period_start desc, i.created_at desc), '[]') from app.invoices i));
end $$;

create or replace function public.admin_invoice(p_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select to_jsonb(i) || jsonb_build_object('created_by_name', app.person_name(i.created_by)) from app.invoices i where i.id = p_id and app.is_admin();
$$;

create or replace function public.admin_billing_save(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); x jsonb;
begin
  perform app.need_mfa();
  if p ? 'settings' then
    update app.billing_settings set
      currency = coalesce(nullif(upper(trim(p->'settings'->>'currency')), ''), currency),
      cycle = coalesce(nullif(p->'settings'->>'cycle', ''), cycle),
      annual_discount = coalesce(nullif(p->'settings'->>'annual_discount', '')::numeric, annual_discount),
      vat = coalesce(nullif(p->'settings'->>'vat', '')::numeric, vat),
      bill_to = case when p->'settings' ? 'bill_to' then nullif(trim(p->'settings'->>'bill_to'), '') else bill_to end,
      updated_by = me where true;
  end if;
  for x in select * from jsonb_array_elements(coalesce(p->'prices', '[]')) loop
    update app.licence_prices set base_fee = (x->>'base_fee')::numeric, seat_fee = (x->>'seat_fee')::numeric
    where app = x->>'app' and plan = x->>'plan';
  end loop;
  perform audit.write('app.billing', 'settings', 'billing saved', null, p);
end $$;

-- Makes the invoice for the period that holds p_day from the statement as it stands. One open invoice per period.
create or replace function public.admin_invoice_create(p_day date) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); st jsonb; i app.invoices; ps date;
begin
  perform app.need_mfa();
  st := app.billing_statement(p_day);
  ps := (st->>'period_start')::date;
  if exists (select 1 from app.invoices where period_start = ps and status <> 'void') then
    raise exception 'This period already has an invoice. Void it first to make a new one.'; end if;
  if jsonb_array_length(st->'lines') = 0 then raise exception 'No licences are on in this period.'; end if;
  insert into app.invoices (no, period_start, period_end, cycle, currency, lines, subtotal, discount, vat_rate, vat, total, bill_to, due_on, created_by)
  values ('INV-' || to_char(ps, 'YYYYMM') || coalesce('-' || nullif((select count(*) from app.invoices where period_start = ps), 0)::text, ''),
    ps, (st->>'period_end')::date, st->>'cycle', st->>'currency', st->'lines', (st->>'subtotal')::numeric, (st->>'discount')::numeric,
    (st->>'vat_rate')::numeric, (st->>'vat')::numeric, (st->>'total')::numeric, st->>'bill_to', greatest(ps, (now() at time zone 'Asia/Bangkok')::date) + 14, me)
  returning * into i;
  perform audit.write('app.invoices', i.no, 'invoice made', null, to_jsonb(i) - 'lines');
  return to_jsonb(i);
end $$;

create or replace function public.admin_invoice_paid(p_id uuid, p_ref text, p_paid_on date default null) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); i app.invoices;
begin
  perform app.need_mfa();
  if coalesce(trim(p_ref), '') = '' then raise exception 'Give a payment reference.'; end if;
  update app.invoices set status = 'paid', paid_ref = trim(p_ref), paid_on = coalesce(p_paid_on, (now() at time zone 'Asia/Bangkok')::date)
  where id = p_id and status = 'unpaid' returning * into i;
  if i.id is null then raise exception 'Only an unpaid invoice can be marked paid.'; end if;
  perform audit.write('app.invoices', i.no, 'invoice paid', null, jsonb_build_object('paid_ref', i.paid_ref, 'paid_on', i.paid_on, 'total', i.total));
end $$;

create or replace function public.admin_invoice_void(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.need_admin(); i app.invoices;
begin
  perform app.need_mfa();
  if coalesce(trim(p_reason), '') = '' then raise exception 'Say why the invoice is voided.'; end if;
  update app.invoices set status = 'void', void_reason = trim(p_reason) where id = p_id and status = 'unpaid' returning * into i;
  if i.id is null then raise exception 'Only an unpaid invoice can be voided.'; end if;
  perform audit.write('app.invoices', i.no, 'invoice voided', null, jsonb_build_object('reason', i.void_reason));
end $$;

revoke all on function app.licence_seats_used(text), app.billing_statement(date), app.billing_period(date, text) from public, anon;
revoke all on function public.admin_billing(date), public.admin_invoice(uuid), public.admin_billing_save(jsonb), public.admin_invoice_create(date),
  public.admin_invoice_paid(uuid, text, date), public.admin_invoice_void(uuid, text) from public, anon;
grant execute on function public.admin_billing(date), public.admin_invoice(uuid), public.admin_billing_save(jsonb), public.admin_invoice_create(date),
  public.admin_invoice_paid(uuid, text, date), public.admin_invoice_void(uuid, text) to authenticated;
