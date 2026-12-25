-- Business Apps placeholders (Counter, Mailroom, Delivery Service): licensed like the other apps, starting on for a year.
alter table app.licences drop constraint licences_app_check;
alter table app.licences add constraint licences_app_check check (app in ('egrc', 'hr', 'facility', 'assets', 'it', 'training', 'procurement', 'suppliers', 'bizdev', 'projects',
  'counter', 'mailroom', 'delivery'));
insert into app.licences (app, plan, licence_key, ends_on)
select a, 'standard', app.licence_key(), ((now() at time zone 'Asia/Bangkok')::date + interval '1 year')::date
from unnest(array['counter', 'mailroom', 'delivery']) a
on conflict (app) do nothing;
