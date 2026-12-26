-- Admin > Clear data: add Document Center, Points and Billing; Suppliers now needs Procurement cleared with it
-- (orders point at suppliers); numbering for PR/PO/GR, suppliers and asset counts starts again once emptied.
create or replace function app.clear_groups()
 returns table(key text, area text, label text, label_th text, tables text[], needs text[], master boolean, ord integer)
 language sql immutable set search_path to '' as $function$
  values
  ('attendance', 'People', 'Time attendance (clock in and out)', 'การลงเวลาเข้าออกงาน', array['ops.punches'], '{}'::text[], false, 1),
  ('leave', 'People', 'Leave requests', 'ใบลา', array['people.leave_requests'], '{}', false, 2),
  ('requests', 'People', 'Change requests and attendance fixes', 'คำขอแก้ไขข้อมูลและแก้ไขเวลา', array['people.change_requests'], '{}', false, 3),
  ('lifecycle', 'People', 'Joining and leaving checklist tasks', 'งานตามรายการตรวจเข้างานและออกงาน', array['people.lifecycle_tasks'], '{}', false, 4),
  ('points', 'People', 'Points history and reward requests (everyone''s points go to 0)', 'ประวัติคะแนนและคำขอแลกของรางวัล (คะแนนของทุกคนเป็น 0)', array['pts.redemptions', 'pts.ledger'], '{}', false, 5),
  ('field_log', 'Field app', 'Daily log, incidents and photos', 'บันทึกประจำวัน เหตุการณ์ และรูปถ่าย', array['ops.photos', 'ops.log_entries', 'ops.incidents'], '{}', false, 6),
  ('jobs', 'Maintenance', 'Maintenance jobs', 'งานซ่อมบำรุง', array['ops.work_orders'], '{}', false, 7),
  ('plans', 'Maintenance', 'Maintenance plans and checklists', 'แผนบำรุงรักษาและรายการตรวจ', array['ops.pm_plans', 'ops.checklists'], '{}', false, 8),
  ('asset_moves', 'Assets', 'Asset handovers and asset counts', 'การส่งมอบและการตรวจนับทรัพย์สิน', array['ops.asset_count_lines', 'ops.asset_counts', 'ops.asset_handovers'], '{}', false, 9),
  ('it_access', 'IT', 'Access requests, granted access and access reviews', 'คำขอสิทธิ์ สิทธิ์ที่ได้รับ และการทบทวนสิทธิ์', array['ops.access_review_items', 'ops.access_reviews', 'ops.system_access', 'ops.access_requests'], '{}', false, 10),
  ('it_changes', 'IT', 'IT change log', 'บันทึกการเปลี่ยนแปลงระบบไอที', array['ops.changes'], '{}', false, 11),
  ('visitors', 'Facility', 'Visitors', 'ผู้มาติดต่อ', array['ops.visitors'], '{}', false, 12),
  ('keys', 'Facility', 'Key cards and keys, with who held them', 'คีย์การ์ดและกุญแจ พร้อมประวัติผู้ถือ', array['ops.key_issues', 'ops.keys'], '{}', false, 13),
  ('patrols', 'Facility', 'Patrol checkpoints, routes and scans', 'จุดตรวจ เส้นทาง และการสแกนตรวจตรา', array['ops.patrol_scans', 'ops.patrol_routes', 'ops.checkpoints'], '{}', false, 14),
  ('stock', 'Facility', 'Stock requests and stock in and out (balances go to 0)', 'คำขอเบิกและการรับจ่ายพัสดุ (ยอดคงเหลือเป็น 0)', array['ops.stock_moves', 'ops.stock_request_lines', 'ops.stock_requests'], '{}', false, 15),
  ('archive', 'Facility', 'Archive boxes, loans and destruction records', 'กล่องเอกสาร การยืม และบันทึกการทำลาย', array['ops.archive_loans', 'ops.archive_destroy', 'ops.archive_boxes'], '{}', false, 16),
  ('floorplans', 'Facility', 'Floor plans and their pins (picture files stay in storage)', 'แผนผังชั้นและหมุด (ไฟล์รูปยังอยู่ในที่เก็บ)', array['ops.floor_pins', 'ops.floor_plans'], '{}', false, 17),
  ('bizdev', 'Business development', 'Customers, contacts, leads, activities, quotations, contracts, documents, follow-ups and feedback (files stay in storage)', 'ลูกค้า ผู้ติดต่อ โอกาสการขาย กิจกรรม ใบเสนอราคา สัญญา เอกสาร การติดตาม และความเห็นลูกค้า (ไฟล์ยังอยู่ในที่เก็บ)', array['bd.feedback', 'bd.followups', 'bd.documents', 'bd.contracts', 'bd.quote_lines', 'bd.quotes', 'bd.activities', 'bd.leads', 'bd.contacts', 'bd.customers'], '{}', false, 18),
  ('training', 'Training', 'Training records, sessions, quiz tries, read confirmations and assignment rules', 'บันทึกการฝึกอบรม รอบอบรม การทำแบบทดสอบ การยืนยันการอ่าน และกฎการมอบหมาย', array['trn.egrc_sends', 'trn.acks', 'trn.views', 'trn.lesson_passes', 'trn.stop_tries', 'trn.attempts', 'trn.pin_fails', 'trn.session_people', 'trn.sessions', 'trn.assignments', 'trn.rules'], '{}', false, 19),
  ('licences', 'Training', 'Licences and certificates (files stay in storage)', 'ใบอนุญาตและใบรับรอง (ไฟล์ยังอยู่ในที่เก็บ)', array['trn.licences'], '{}', false, 20),
  ('projects', 'Projects', 'Project profiles, open and change requests, department reviews and comments', 'ข้อมูลโครงการ คำขอเปิดและเปลี่ยนแปลง การพิจารณาของแต่ละฝ่าย และความคิดเห็น', array['pm.comments', 'pm.reviews', 'pm.requests', 'pm.projects', 'pm.doc_days'], '{}', false, 21),
  ('procurement', 'Procurement', 'Purchase requisitions, approvals, purchase orders, quotes and goods receipts', 'ใบขอซื้อ การอนุมัติ ใบสั่งซื้อ ใบเสนอราคา และการรับสินค้า', array['pc.asset_intake', 'pc.receipt_lines', 'pc.receipts', 'pc.quotes', 'pc.order_lines', 'pc.req_lines', 'pc.approvals', 'pc.orders', 'pc.requisitions'], '{}', false, 22),
  ('suppliers', 'Suppliers', 'The supplier list (Procurement is cleared with it, since orders name suppliers)', 'รายชื่อผู้ขาย (ล้างข้อมูลจัดซื้อไปด้วย เพราะใบสั่งซื้ออ้างถึงผู้ขาย)', array['srm.pulls', 'srm.suppliers'], array['procurement'], false, 23),
  ('dc_reports', 'Document Center', 'Report requirements and submitted reports (files stay in storage)', 'รายการรายงานที่ต้องส่งและรายงานที่ส่งแล้ว (ไฟล์ยังอยู่ในที่เก็บ)', array['dc.submissions', 'dc.requirements'], '{}', false, 24),
  ('billing', 'Billing', 'Billing invoices (sample invoices; nothing was charged)', 'ใบแจ้งหนี้ (ตัวอย่าง ไม่มีการเรียกเก็บเงิน)', array['app.invoices'], '{}', false, 25),
  ('dc_documents', 'Master data', 'Document register: documents, change history, fill-in forms and read confirmations, including the documents copied from eGRC (eGRC''s document list reads from here; files stay in storage)', 'ทะเบียนเอกสาร: เอกสาร ประวัติการเปลี่ยนแปลง แบบฟอร์ม และการยืนยันการอ่าน รวมถึงเอกสารที่คัดลอกจาก eGRC (รายการเอกสารใน eGRC อ่านจากที่นี่ ไฟล์ยังอยู่ในที่เก็บ)', array['dc.acks', 'dc.changes', 'dc.doc_units', 'dc.forms', 'dc.documents'], array['dc_reports'], true, 26),
  ('pts_rewards', 'Master data', 'Points rewards catalog', 'รายการของรางวัลสำหรับแลกคะแนน', array['pts.rewards'], array['points'], true, 27),
  ('trn_courses', 'Master data', 'Training courses, lessons, quiz questions, learning paths and resources (files stay in storage)', 'หลักสูตรฝึกอบรม บทเรียน คำถามแบบทดสอบ เส้นทางการเรียนรู้ และแหล่งเรียนรู้ (ไฟล์ยังอยู่ในที่เก็บ)', array['trn.path_courses', 'trn.paths', 'trn.resources', 'trn.questions', 'trn.lesson_slides', 'trn.lesson_sections', 'trn.lessons', 'trn.courses'], array['training'], true, 28),
  ('bd_catalog', 'Master data', 'Product and service catalog with cost breakdowns', 'แคตตาล็อกสินค้าและบริการพร้อมโครงสร้างต้นทุน', array['bd.catalog_parts', 'bd.catalog'], '{}', true, 29),
  ('stock_items', 'Master data', 'Stock items (polo shirts, stationery and others)', 'รายการพัสดุ (เสื้อโปโล เครื่องเขียน และอื่นๆ)', array['ops.stock_items'], array['stock'], true, 30),
  ('assets', 'Master data', 'Asset register (equipment and systems)', 'ทะเบียนทรัพย์สิน (อุปกรณ์และระบบ)', array['ops.assets'], array['asset_moves', 'it_access', 'plans'], true, 31),
  ('asset_groups', 'Master data', 'Asset groups and their teams', 'กลุ่มทรัพย์สินและทีม', array['ops.asset_group_members', 'ops.asset_groups'], array['assets', 'asset_moves', 'it_access', 'plans'], true, 32)
$function$;

create or replace function app.clear_order() returns text[] language sql immutable set search_path to '' as $function$
  select array['pc.asset_intake', 'pc.receipt_lines', 'pc.receipts', 'pc.quotes', 'pc.order_lines', 'pc.req_lines', 'pc.approvals', 'pc.orders', 'pc.requisitions',
    'srm.pulls', 'srm.suppliers', 'pm.comments', 'pm.reviews', 'pm.requests', 'pm.projects', 'pm.doc_days',
    'dc.submissions', 'dc.requirements', 'dc.acks', 'dc.changes', 'dc.doc_units', 'dc.forms', 'dc.documents',
    'pts.redemptions', 'pts.ledger', 'pts.rewards', 'app.invoices',
    'ops.punches', 'people.leave_requests', 'people.change_requests', 'people.lifecycle_tasks', 'ops.photos', 'ops.log_entries', 'ops.incidents', 'ops.work_orders',
    'ops.pm_plans', 'ops.checklists', 'ops.asset_count_lines', 'ops.asset_counts', 'ops.asset_handovers', 'ops.access_review_items', 'ops.access_reviews', 'ops.system_access',
    'ops.access_requests', 'ops.changes', 'ops.visitors', 'ops.key_issues', 'ops.keys', 'ops.patrol_scans', 'ops.patrol_routes', 'ops.checkpoints', 'ops.stock_moves',
    'ops.stock_request_lines', 'ops.stock_requests', 'ops.stock_items', 'ops.archive_loans', 'ops.archive_destroy', 'ops.archive_boxes', 'ops.floor_pins', 'ops.floor_plans',
    'bd.feedback', 'bd.followups', 'bd.documents', 'bd.contracts', 'bd.quote_lines', 'bd.quotes', 'bd.activities', 'bd.leads', 'bd.contacts', 'bd.customers', 'bd.catalog_parts',
    'bd.catalog', 'trn.licences', 'trn.egrc_sends', 'trn.acks', 'trn.views', 'trn.lesson_passes', 'trn.stop_tries', 'trn.attempts', 'trn.pin_fails', 'trn.session_people',
    'trn.sessions', 'trn.assignments', 'trn.rules', 'trn.path_courses', 'trn.paths', 'trn.resources', 'trn.questions', 'trn.lesson_slides', 'trn.lesson_sections', 'trn.lessons',
    'trn.courses', 'ops.assets', 'ops.asset_group_members', 'ops.asset_groups'];
$function$;

create or replace function public.admin_clear_data(p_groups text[], p_confirm text) returns jsonb
language plpgsql security definer set search_path to '' as $function$
declare gs text[]; t text; n bigint; done jsonb := '{}'; total bigint := 0;
begin
  perform app.need_clear();
  if coalesce(p_confirm, '') <> 'DELETE' then raise exception 'Type DELETE to confirm.'; end if;
  if coalesce(array_length(p_groups, 1), 0) = 0 then raise exception 'Choose what to clear.'; end if;
  gs := app.clear_expand(p_groups);
  for t in select x from unnest(app.clear_order()) with ordinality u(x, i)
           where x in (select unnest(g.tables) from app.clear_groups() g where g.key = any (gs)) order by i loop
    execute format('delete from %s where true', t);
    get diagnostics n = row_count;
    done := done || jsonb_build_object(t, n); total := total + n;
  end loop;
  -- numbering starts again for anything now empty
  if not exists (select 1 from ops.work_orders) then perform setval('ops.wo_seq', 1, false); end if;
  if not exists (select 1 from ops.incidents) then perform setval('ops.inc_seq', 1, false); end if;
  if not exists (select 1 from ops.asset_counts) then perform setval('ops.count_seq', 1, false); end if;
  if not exists (select 1 from ops.access_requests) then perform setval('ops.access_request_no', 1, false); end if;
  if not exists (select 1 from ops.access_reviews) then perform setval('ops.access_review_no', 1, false); end if;
  if not exists (select 1 from ops.visitors) then perform setval('ops.visitor_no', 1, false); end if;
  if not exists (select 1 from ops.stock_requests) then perform setval('ops.stock_request_no', 1, false); end if;
  if not exists (select 1 from ops.archive_boxes) then perform setval('ops.archive_box_no', 1, false); end if;
  if not exists (select 1 from ops.changes) then perform setval('ops.change_no', 1, false); end if;
  if not exists (select 1 from bd.customers) then perform setval('bd.customer_no', 1, false); end if;
  if not exists (select 1 from bd.leads) then perform setval('bd.lead_no', 1, false); end if;
  if not exists (select 1 from bd.quotes) then perform setval('bd.quote_no', 1, false); end if;
  if not exists (select 1 from bd.contracts) then perform setval('bd.contract_no', 1, false); end if;
  if not exists (select 1 from trn.courses) then perform setval('trn.course_no', 1, false); end if;
  if not exists (select 1 from trn.sessions) then perform setval('trn.session_no', 1, false); end if;
  if not exists (select 1 from bd.catalog) then perform setval('bd.catalog_no', 1, false); end if;
  if not exists (select 1 from pc.requisitions) then delete from pc.counters where key like 'PR-%'; end if;
  if not exists (select 1 from pc.orders) then delete from pc.counters where key like 'PO-%'; end if;
  if not exists (select 1 from pc.receipts) then delete from pc.counters where key like 'GR-%'; end if;
  if not exists (select 1 from srm.suppliers) then delete from pc.counters where key = 'SUP'; end if;
  perform audit.write('app.clear_data', 'clear', 'clear', null, jsonb_build_object('groups', gs, 'rows', done, 'total', total));
  return jsonb_build_object('groups', gs, 'rows', done, 'total', total);
end $function$;
