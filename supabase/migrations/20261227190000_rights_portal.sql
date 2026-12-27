-- Rights per activity: Workplace (applied as rights_portal).
insert into app.rights (platform, key, label, label_th, grp, sort) values
  ('portal', 'egrc', 'See the eGRC link and GRC tasks in Workplace', 'เห็นลิงก์ eGRC และงาน GRC ใน Workplace', 'Workplace', 10)
on conflict (platform, key) do update set label = excluded.label, label_th = excluded.label_th, grp = excluded.grp, sort = excluded.sort;
select app.mig_role('portal.member', array[]::text[]);
select app.mig_role('portal.grc', array['egrc']);
select app.mig_ready('portal');
