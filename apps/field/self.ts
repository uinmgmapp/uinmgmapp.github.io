// Self Apps inside the field app, so a phone never opens the core web platforms (portal, Employee portal, IT,
// Assets, Training) in its browser. Each page reads and writes through the same database calls as those platforms.
import { emergencyMobileField } from '../../packages/shared/bcp';
import { sb, errText, type Whoami } from '../../packages/shared/supabase';
import { card, field, sheet } from '../../packages/shared/shell';
import { h, toast, fmtDate, fmtDateTime } from '../../packages/shared/ui';
import { lang, t } from '../../packages/shared/i18n';
import { loadLesson, lessonPlayer, stopPlayers, type Lesson } from './lesson';
import './learn.css';

const T = {
  en: {
    needSignal: 'This page needs a signal. Try again when you are online.', saved: 'Saved.', sent: 'Sent.', cancel: 'Cancel', save: 'Save', send: 'Send',
    // profile
    details: 'My details', name: 'Name', nameTh: 'Name (Thai)', nickname: 'Nickname', phone: 'Phone', email: 'Email', empNo: 'Employee no.', unit: 'Unit',
    position: 'Position', supervisor: 'Supervisor', site: 'Home site', joined: 'Start date', change: 'Change', changeHelp: 'Changes go to HR to approve.',
    askChange: 'Ask HR to change', newValue: 'New value', changeSent: 'Sent to HR.', pendingHr: 'Waiting for HR', myRequests: 'My change requests',
    st_pending: 'Waiting', st_approved: 'Approved', st_rejected: 'Turned down', st_cancelled: 'Cancelled',
    f_full_name: 'Name', f_full_name_th: 'Name (Thai)', f_nickname: 'Nickname', f_phone: 'Phone',
    // IT
    itHelp: 'Ask for access to a system. Your supervisor and the system owner approve, then IT sets it up.', newAccess: 'Ask for access', myAccess: 'My access requests',
    system: 'System', level: 'Access level', reason: 'Why you need it', neededBy: 'Needed by', noSystems: 'IT has not listed any systems yet.', noAccess: 'No requests yet.',
    as_supervisor: 'With your supervisor', as_owner: 'With the system owner', as_it: 'With IT', as_granted: 'Granted', as_removed: 'Removed', as_rejected: 'Turned down', as_cancelled: 'Cancelled',
    // visitors
    visHelp: 'Register a visitor you are expecting, so reception knows who is coming.', visNew: 'Register a visitor', visUp: 'Expected visitors', visPast: 'Past visits',
    visNone: 'No visitors expected.', visName: 'Visitor\'s name', visCompany: 'Company', visPhone: 'Phone (optional)', visPurpose: 'Purpose of visit', visDate: 'Date',
    visCancelQ: 'Cancel this visit?', vs_expected: 'Expected', vs_in: 'Here now', vs_out: 'Left', vs_cancelled: 'Cancelled',
    // handovers
    toAccept: 'Assets to accept', from: 'from', accept: 'Accept', decline: 'Decline', acceptQ: 'I have received this asset and will look after it as the company rules say.',
    declineWhy: 'Why are you declining?', accepted: 'Accepted.',
    // learning
    learn: 'Learning center', myCourses: 'My courses', openCourses: 'Open courses', resources: 'Guides and recordings', toConfirm: 'Please read and confirm',
    due: 'due', hours: 'h', start: 'Start', open: 'Open', iRead: 'I have read this', openFirst: 'Open it first, then confirm.', confirmQ: 'Confirm that you have read and understood this?',
    thanks: 'Thank you. Recorded.', back: 'Back', reading: 'Open reading', video: 'Open video', quiz: 'Take the quiz', finalQuiz: 'Take the final test',
    passMark: 'pass mark', tries: 'tries', quizHelp: 'Pick the right answer for each question. You need {p}% to pass.', pickAll: 'pick all that are right',
    handIn: 'Hand in', unanswered: '{n} questions have no answer. Hand in anyway?', passed: 'You passed', failed: 'Not passed yet', score: 'Your score', right: 'Right answers',
    passedHelp: 'Your training record is updated. You can print the certificate from Training on a computer.', failedHelp: 'Read the material again and try once more.', tryAgain: 'Try again',
    noLearning: 'Nothing to learn here yet.', done: 'Passed', notStarted: 'Not started',
  },
  th: {
    needSignal: 'หน้านี้ต้องใช้สัญญาณ ลองอีกครั้งเมื่อออนไลน์', saved: 'บันทึกแล้ว', sent: 'ส่งแล้ว', cancel: 'ยกเลิก', save: 'บันทึก', send: 'ส่ง',
    details: 'ข้อมูลของฉัน', name: 'ชื่อ', nameTh: 'ชื่อ (ไทย)', nickname: 'ชื่อเล่น', phone: 'โทรศัพท์', email: 'อีเมล', empNo: 'รหัสพนักงาน', unit: 'หน่วยงาน',
    position: 'ตำแหน่ง', supervisor: 'หัวหน้า', site: 'ไซต์ประจำ', joined: 'วันเริ่มงาน', change: 'แก้ไข', changeHelp: 'คำขอแก้ไขจะส่งให้ฝ่ายบุคคลอนุมัติ',
    askChange: 'ขอฝ่ายบุคคลแก้ไข', newValue: 'ค่าใหม่', changeSent: 'ส่งให้ฝ่ายบุคคลแล้ว', pendingHr: 'รอฝ่ายบุคคล', myRequests: 'คำขอแก้ไขของฉัน',
    st_pending: 'รอพิจารณา', st_approved: 'อนุมัติ', st_rejected: 'ไม่อนุมัติ', st_cancelled: 'ยกเลิก',
    f_full_name: 'ชื่อ', f_full_name_th: 'ชื่อ (ไทย)', f_nickname: 'ชื่อเล่น', f_phone: 'โทรศัพท์',
    itHelp: 'ขอสิทธิ์เข้าใช้ระบบ หัวหน้าและเจ้าของระบบอนุมัติ แล้วฝ่ายไอทีตั้งค่าให้', newAccess: 'ขอสิทธิ์', myAccess: 'คำขอสิทธิ์ของฉัน',
    system: 'ระบบ', level: 'ระดับสิทธิ์', reason: 'เหตุผลที่ต้องใช้', neededBy: 'ต้องการภายใน', noSystems: 'ฝ่ายไอทียังไม่ได้เพิ่มรายชื่อระบบ', noAccess: 'ยังไม่มีคำขอ',
    as_supervisor: 'รอหัวหน้า', as_owner: 'รอเจ้าของระบบ', as_it: 'รอฝ่ายไอที', as_granted: 'ได้รับสิทธิ์แล้ว', as_removed: 'ถอนสิทธิ์แล้ว', as_rejected: 'ไม่อนุมัติ', as_cancelled: 'ยกเลิก',
    visHelp: 'ลงทะเบียนผู้มาติดต่อที่คุณรอพบ เพื่อให้แผนกต้อนรับทราบ', visNew: 'ลงทะเบียนผู้มาติดต่อ', visUp: 'ผู้มาติดต่อที่รอพบ', visPast: 'การมาติดต่อที่ผ่านมา',
    visNone: 'ไม่มีผู้มาติดต่อที่รอพบ', visName: 'ชื่อผู้มาติดต่อ', visCompany: 'บริษัท', visPhone: 'โทรศัพท์ (ไม่บังคับ)', visPurpose: 'วัตถุประสงค์', visDate: 'วันที่',
    visCancelQ: 'ยกเลิกการมาติดต่อนี้?', vs_expected: 'รอพบ', vs_in: 'อยู่ในอาคาร', vs_out: 'ออกแล้ว', vs_cancelled: 'ยกเลิก',
    toAccept: 'ทรัพย์สินที่รอรับมอบ', from: 'จาก', accept: 'รับมอบ', decline: 'ปฏิเสธ', acceptQ: 'ฉันได้รับทรัพย์สินนี้แล้ว และจะดูแลตามระเบียบของบริษัท',
    declineWhy: 'เหตุผลที่ปฏิเสธ', accepted: 'รับมอบแล้ว',
    learn: 'ศูนย์การเรียนรู้', myCourses: 'หลักสูตรของฉัน', openCourses: 'หลักสูตรที่เปิดให้เรียน', resources: 'คู่มือและบันทึกการอบรม', toConfirm: 'กรุณาอ่านและยืนยัน',
    due: 'กำหนด', hours: 'ชม.', start: 'เริ่ม', open: 'เปิด', iRead: 'ฉันอ่านแล้ว', openFirst: 'เปิดอ่านก่อน แล้วจึงยืนยัน', confirmQ: 'ยืนยันว่าคุณได้อ่านและเข้าใจแล้ว?',
    thanks: 'ขอบคุณ บันทึกแล้ว', back: 'กลับ', reading: 'เปิดเอกสาร', video: 'เปิดวิดีโอ', quiz: 'ทำแบบทดสอบ', finalQuiz: 'ทำแบบทดสอบท้ายบท',
    passMark: 'เกณฑ์ผ่าน', tries: 'ครั้ง', quizHelp: 'เลือกคำตอบที่ถูกของแต่ละข้อ ต้องได้ {p}% จึงผ่าน', pickAll: 'เลือกทุกข้อที่ถูก',
    handIn: 'ส่งคำตอบ', unanswered: 'มี {n} ข้อที่ยังไม่ตอบ ส่งเลยหรือไม่?', passed: 'คุณผ่านแล้ว', failed: 'ยังไม่ผ่าน', score: 'คะแนนของคุณ', right: 'ตอบถูก',
    passedHelp: 'บันทึกการอบรมของคุณแล้ว พิมพ์ใบรับรองได้จากระบบฝึกอบรมบนคอมพิวเตอร์', failedHelp: 'อ่านเนื้อหาอีกครั้งแล้วลองใหม่', tryAgain: 'ลองอีกครั้ง',
    noLearning: 'ยังไม่มีเนื้อหาให้เรียน', done: 'ผ่านแล้ว', notStarted: 'ยังไม่เริ่ม',
  },
} as const;
type SK = keyof typeof T.en;
const s = (k: SK) => T[lang][k];
const sx = (k: string) => (T[lang] as Record<string, string>)[k] ?? k;
const opt = (v: string, label: string, sel = false) => h('option', { value: v, selected: sel || undefined }, label);
const d = (iso: string | null | undefined) => (iso ? fmtDate(iso.slice(0, 10), lang) : '');
const pill = (text: string, tone = '') => h('span', { class: `pill ${tone}` }, text);
const offline = () => h('div', { class: 'empty' }, s('needSignal'));

async function rpc<T = unknown>(fn: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await sb.rpc(fn, args);
  if (error) { toast(errText(error), 'err'); throw error; }
  return data as T;
}
async function rows<T>(q: PromiseLike<{ data: unknown; error: unknown }>): Promise<T[] | null> {
  try { const { data, error } = await q; return error ? null : (data as T[]); } catch { return null; }
}

// ---------- My profile ----------
type Emp = { id: string; employee_no: string | null; full_name: string; full_name_th: string | null; nickname: string | null; email: string; phone: string | null;
  unit_id: string | null; position: string | null; joined_on: string | null; site_id: string | null };
type CReq = { id: string; field: string; new_value: string; status: string; created_at: string; note: string | null };
export async function profileApp(me: Whoami, again: () => void): Promise<Node[]> {
  const id = me.employee!.id;
  const [e, cr] = await Promise.all([rows<Emp>(sb.from('employees').select('*').eq('id', id)), rows<CReq>(sb.from('change_requests').select('*').eq('employee_id', id).order('created_at', { ascending: false }).limit(30))]);
  if (!e || !e[0]) return [offline()];
  const emp = e[0], creqs = cr ?? [];
  const [un, st, sup] = await Promise.all([
    emp.unit_id ? rows<{ name: string }>(sb.from('units').select('name').eq('id', emp.unit_id)) : Promise.resolve(null),
    emp.site_id ? rows<{ name: string }>(sb.from('sites').select('name').eq('id', emp.site_id)) : Promise.resolve(null),
    sb.rpc('my_supervisor').then((r) => (r.data as string | null) ?? '', () => ''),
  ]);
  const pend = new Map(creqs.filter((r) => r.status === 'pending').map((r) => [r.field, r]));
  const ask = (f: string, cur: string) => {
    const inp = h('input', { value: cur, type: f === 'phone' ? 'tel' : 'text', required: f !== 'nickname' }) as HTMLInputElement;
    const { close } = sheet(`${s('askChange')} · ${sx('f_' + f)}`, [field(s('newValue'), inp, { full: true })], [h('button', { type: 'submit', class: 'btn p' }, s('send'))], async () => {
      try { await rpc('request_change', { p_field: f, p_value: inp.value }); close(); toast(s('changeSent')); again(); } catch { /* shown */ }
    });
  };
  const row = (l: string, v: unknown, f?: string) => h('div', { class: 'fl' }, h('label', null, l),
    h('div', { class: 'row' }, h('span', { class: 'grow' }, v ? String(v) : '—'),
      f && pend.has(f) ? pill(`${s('pendingHr')}: ${pend.get(f)!.new_value || '—'}`, 'amb') : null,
      f ? h('button', { class: 'btn sm ghost', onclick: () => ask(f, v ? String(v) : '') }, s('change')) : null));
  return [
    card(s('details'), [h('div', { class: 'fg' },
      row(s('name'), emp.full_name, 'full_name'), row(s('nameTh'), emp.full_name_th, 'full_name_th'), row(s('nickname'), emp.nickname, 'nickname'), row(s('phone'), emp.phone, 'phone'), emergencyMobileField(),
      row(s('email'), emp.email), row(s('empNo'), emp.employee_no), row(s('unit'), un?.[0]?.name), row(s('position'), emp.position), row(s('supervisor'), sup), row(s('site'), st?.[0]?.name),
      row(s('joined'), d(emp.joined_on)),
      h('div', { class: 'fl full' }, h('label', null, t('access')),
        h('div', { class: 'row' }, Object.entries(me.access).map(([k, r]) => h('span', { class: 'pill acc' }, `${k} · ${r}`))))),
      h('div', { class: 'mut sm' }, s('changeHelp'))]),
    creqs.length ? card(s('myRequests'), h('ul', { class: 'list' }, creqs.map((r) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, `${sx('f_' + r.field)}: ${r.new_value || '—'}`), h('div', { class: 'xs mut' }, [fmtDateTime(r.created_at, lang), r.note].filter(Boolean).join(' · '))),
      pill(sx('st_' + r.status), r.status === 'approved' ? 'grn' : r.status === 'pending' ? 'amb' : r.status === 'rejected' ? 'red' : '')))), { flush: true }) : null,
  ].filter(Boolean) as Node[];
}

// ---------- IT access ----------
type Sys = { id: string; code: string; name: string; name_th: string | null; owner_name: string | null };
type AReq = { id: string; ref: string; kind: string; system_code: string; system_name: string; for_id: string; requested_by: string; level: string; reason: string | null; status: string; created_at: string; note: string | null };
export async function itApp(me: Whoami, again: () => void): Promise<Node[]> {
  const id = me.employee!.id;
  const [rq, sy] = await Promise.all([
    rows<AReq>(sb.from('access_requests').select('*').or(`requested_by.eq.${id},for_id.eq.${id}`).order('created_at', { ascending: false }).limit(50)),
    sb.rpc('it_systems').then((r) => (r.error ? null : (r.data as Sys[])), () => null),
  ]);
  if (!rq) return [offline()];
  const systems = sy ?? [];
  const OPEN = ['supervisor', 'owner', 'it'];
  const ask = () => {
    if (!systems.length) { toast(s('noSystems'), 'err'); return; }
    const sel = h('select', { required: true }, systems.map((x) => opt(x.id, `${x.code} · ${lang === 'th' && x.name_th ? x.name_th : x.name}`))) as HTMLSelectElement;
    const level = h('input', { value: 'User', required: true }) as HTMLInputElement;
    const reason = h('textarea', { rows: 2, required: true }) as HTMLTextAreaElement;
    const by = h('input', { type: 'date' }) as HTMLInputElement;
    const { close } = sheet(s('newAccess'), [h('div', { class: 'mut sm' }, s('itHelp')), field(s('system'), sel, { full: true }), field(s('level'), level), field(s('neededBy'), by), field(s('reason'), reason, { full: true })] as Node[],
      [h('button', { type: 'submit', class: 'btn p' }, s('send'))], async () => {
        try { await rpc('access_request', { p_system: sel.value, p_for: id, p_level: level.value, p_reason: reason.value.trim(), p_needed_by: by.value || null, p_kind: 'grant' }); close(); toast(s('sent')); again(); } catch { /* shown */ }
      });
  };
  return [
    h('div', { class: 'row' }, h('button', { class: 'btn p', onclick: ask }, '+ ' + s('newAccess'))),
    card(s('myAccess'), rq.length ? h('ul', { class: 'list' }, rq.map((r) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, r.ref), ` ${r.system_code} · ${r.system_name}`), h('div', { class: 'xs mut' }, [r.level, fmtDateTime(r.created_at, lang), r.note].filter(Boolean).join(' · '))),
      pill(sx('as_' + r.status), r.status === 'granted' ? 'grn' : OPEN.includes(r.status) ? 'amb' : r.status === 'rejected' ? 'red' : ''),
      r.requested_by === id && OPEN.includes(r.status) ? h('button', { class: 'btn sm ghost', onclick: async () => { try { await rpc('access_cancel', { p_id: r.id }); again(); } catch { /* shown */ } } }, s('cancel')) : null))) : h('div', { class: 'empty' }, s('noAccess')), { flush: true }),
  ];
}

// ---------- Visitors ----------
type Vis = { id: string; ref: string; full_name: string; company: string | null; purpose: string | null; expected_on: string; status: string; site_id: string; site_name: string | null };
export async function visitorsApp(me: Whoami, again: () => void): Promise<Node[]> {
  const id = me.employee!.id;
  const [vi, si, e] = await Promise.all([
    rows<Vis>(sb.from('visitors').select('id, ref, full_name, company, purpose, expected_on, status, site_id, site_name').or(`host_id.eq.${id},created_by.eq.${id}`).order('expected_on', { ascending: false }).limit(60)),
    rows<{ id: string; code: string; name: string }>(sb.from('sites').select('id, code, name').order('code')),
    rows<{ site_id: string | null }>(sb.from('employees').select('site_id').eq('id', id)),
  ]);
  if (!vi || !si) return [offline()];
  const home = e?.[0]?.site_id ?? null;
  const edit = (v?: Vis) => {
    const name = h('input', { required: true, value: v?.full_name ?? '' }) as HTMLInputElement, company = h('input', { value: v?.company ?? '' }) as HTMLInputElement;
    const phone = h('input', { type: 'tel' }) as HTMLInputElement, purpose = h('input', { value: v?.purpose ?? '' }) as HTMLInputElement;
    const on = h('input', { type: 'date', required: true, value: v?.expected_on ?? new Date(Date.now() + 7 * 3600e3).toISOString().slice(0, 10) }) as HTMLInputElement;
    const site = h('select', { required: true }, si.map((x) => opt(x.id, `${x.code} · ${x.name}`, x.id === (v?.site_id ?? home)))) as HTMLSelectElement;
    const { close } = sheet(v ? v.ref : s('visNew'), [field(s('visName'), name, { full: true }), field(s('visCompany'), company), field(s('visPhone'), phone), field(s('visPurpose'), purpose, { full: true }),
      field(s('visDate'), on), field(s('site'), site)] as Node[], [h('button', { type: 'submit', class: 'btn p' }, s('save'))], async () => {
      try { await rpc('visitor_save', { p: { id: v?.id ?? '', full_name: name.value, company: company.value, phone: phone.value, purpose: purpose.value, expected_on: on.value, site_id: site.value } });
        close(); toast(s('saved')); again(); } catch { /* shown */ }
    });
  };
  const up = vi.filter((v) => !['out', 'cancelled'].includes(v.status)), past = vi.filter((v) => ['out', 'cancelled'].includes(v.status));
  const li = (v: Vis) => h('li', null, h('div', { class: 'grow' }, h('div', null, v.full_name, v.company ? h('span', { class: 'mut' }, ` · ${v.company}`) : null),
    h('div', { class: 'xs mut' }, [v.ref, d(v.expected_on), v.site_name, v.purpose].filter(Boolean).join(' · '))),
    pill(sx('vs_' + v.status), v.status === 'in' ? 'grn' : v.status === 'expected' ? 'amb' : ''),
    v.status === 'expected' ? h('button', { class: 'btn sm ghost', onclick: () => edit(v) }, s('change')) : null,
    v.status === 'expected' ? h('button', { class: 'btn sm ghost', onclick: async () => { if (!confirm(s('visCancelQ'))) return; try { await rpc('visitor_cancel', { p_id: v.id }); again(); } catch { /* shown */ } } }, s('cancel')) : null);
  return [h('div', { class: 'mut sm' }, s('visHelp')),
    h('div', { class: 'row' }, h('button', { class: 'btn p', disabled: !si.length || undefined, onclick: () => edit() }, '+ ' + s('visNew'))),
    card(`${s('visUp')} (${up.length})`, up.length ? h('ul', { class: 'list' }, up.map(li)) : h('div', { class: 'empty' }, s('visNone')), { flush: true }),
    past.length ? card(s('visPast'), h('ul', { class: 'list' }, past.slice(0, 20).map(li)), { flush: true }) : null].filter(Boolean) as Node[];
}

// ---------- Assets handed to me ----------
type Hand = { id: string; asset_code: string; asset_name: string; from_name: string | null; created_at: string; due_on: string | null };
export async function handoversCard(me: Whoami, again: () => void): Promise<Node | null> {
  const hs = await rows<Hand>(sb.from('asset_handovers').select('id, asset_code, asset_name, from_name, created_at, due_on').eq('to_id', me.employee!.id).eq('status', 'pending'));
  if (!hs || !hs.length) return null;
  const accept = (x: Hand) => {
    const { close } = sheet(`${s('accept')} · ${x.asset_code}`, [h('div', null, x.asset_name), h('div', { class: 'banner info' }, s('acceptQ'))] as Node[],
      [h('button', { type: 'submit', class: 'btn p' }, s('accept'))], async () => { try { await rpc('handover_respond', { p_id: x.id, p_accept: true, p_note: null }); close(); toast(s('accepted')); again(); } catch { /* shown */ } });
  };
  const decline = (x: Hand) => {
    const note = h('textarea', { rows: 2, required: true }) as HTMLTextAreaElement;
    const { close } = sheet(`${s('decline')} · ${x.asset_code}`, [field(s('declineWhy'), note, { full: true })], [h('button', { type: 'submit', class: 'btn d' }, s('decline'))],
      async () => { try { await rpc('handover_respond', { p_id: x.id, p_accept: false, p_note: note.value.trim() }); close(); again(); } catch { /* shown */ } });
  };
  return card(`${s('toAccept')} (${hs.length})`, h('ul', { class: 'list' }, hs.map((x) => h('li', null,
    h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, x.asset_code), ' ', x.asset_name), h('div', { class: 'xs mut' }, [x.from_name ? `${s('from')} ${x.from_name}` : null, d(x.created_at)].filter(Boolean).join(' · '))),
    h('button', { class: 'btn sm p', onclick: () => accept(x) }, s('accept')), h('button', { class: 'btn sm ghost', onclick: () => decline(x) }, s('decline'))))), { flush: true });
}

// ---------- Learning center: courses, lessons, readings, quizzes, read-and-confirm ----------
type Course = { id: string; code: string; title: string; title_th: string | null; description: string | null; link: string | null; hours: number | null; pass_mark: number | null;
  material_path: string | null; self_paced: boolean; questions_n: number; max_attempts: number | null; active: boolean };
type Asg = { course_id: string; status: string; due_on: string; completed_on: string | null };
type Res = { id: string; title: string; title_th: string | null; kind: string; file_path: string | null; link: string | null; needs_my_ack: boolean; ack_due_on: string | null; active: boolean };
type QuizQ = { id: string; q: string; q_th: string | null; multi: boolean; options: { key: string; text: string; text_th: string | null }[] };
let course: string | null = null;
const lessons = new Map<string, Lesson | null>();
export function openCourse(id: string | null) { course = id; if (!id) stopPlayers(); }
export function leaveLearning() { course = null; stopPlayers(); }
const cTitle = (c: { title: string; title_th: string | null }) => (lang === 'th' && c.title_th ? c.title_th : c.title);
// Open the tab first (a phone blocks a new tab opened after a wait), then point it at the signed file.
async function openFile(path: string) {
  const w = window.open('', '_blank');
  const { data, error } = await sb.storage.from('trn-materials').createSignedUrl(path, 600);
  if (error || !data) { w?.close(); toast(errText(error), 'err'); return; }
  if (w) { w.opener = null; w.location.href = data.signedUrl; } else window.location.href = data.signedUrl;
}

export async function learnApp(me: Whoami, again: () => void): Promise<Node[]> {
  const id = me.employee!.id;
  const [cs, as, rs, ls] = await Promise.all([
    rows<Course>(sb.from('trn_courses').select('id, code, title, title_th, description, link, hours, pass_mark, material_path, self_paced, questions_n, max_attempts, active').eq('active', true).order('code')),
    rows<Asg>(sb.from('trn_assignments').select('course_id, status, due_on, completed_on').eq('employee_id', id).in('status', ['assigned', 'done'])),
    rows<Res>(sb.from('trn_resources').select('id, title, title_th, kind, file_path, link, needs_my_ack, ack_due_on, active').eq('active', true).order('title')),
    rows<{ course_id: string }>(sb.from('trn_lessons').select('course_id')),
  ]);
  if (!cs || !as || !rs) return [offline()];
  const hasLesson = new Set((ls ?? []).map((x) => x.course_id));
  const learnable = (c: Course) => Boolean(c.material_path || c.link || c.questions_n || hasLesson.has(c.id));
  if (course) {
    const c = cs.find((x) => x.id === course);
    if (c) return courseView(c, as.find((a) => a.course_id === c.id && a.status === 'assigned'), hasLesson.has(c.id), () => { course = null; again(); }, again);
    course = null;
  }
  const mine = as.filter((a) => a.status === 'assigned').map((a) => ({ a, c: cs.find((x) => x.id === a.course_id) })).filter((x): x is { a: Asg; c: Course } => Boolean(x.c) && learnable(x.c!));
  const done = new Set(as.filter((a) => a.status === 'done').map((a) => a.course_id));
  const open = cs.filter((c) => c.self_paced && learnable(c) && !mine.some((m) => m.c.id === c.id));
  const toAck = rs.filter((r) => r.needs_my_ack);
  const opened = new Set<string>();
  const openRes = async (r: Res) => {
    opened.add(r.id); void sb.rpc('trn_touch', { p_kind: 'resource', p_id: r.id }).then(() => undefined, () => undefined);
    if (r.file_path) await openFile(r.file_path); else if (r.link && /^https:\/\//i.test(r.link)) window.open(r.link, '_blank', 'noopener,noreferrer');
  };
  const ack = async (r: Res) => {
    if (!opened.has(r.id)) { toast(s('openFirst'), 'err'); return; }
    if (!confirm(s('confirmQ'))) return;
    try { await rpc('trn_ack', { p_res: r.id }); toast(s('thanks')); again(); } catch { /* shown */ }
  };
  const resLi = (r: Res) => h('li', null, h('div', { class: 'grow' }, cTitle(r), r.needs_my_ack && r.ack_due_on ? h('div', { class: 'xs mut' }, `${s('due')} ${d(r.ack_due_on)}`) : null),
    h('button', { class: 'btn sm', onclick: () => openRes(r) }, s('open')), r.needs_my_ack ? h('button', { class: 'btn sm p', onclick: () => ack(r) }, s('iRead')) : null);
  const courseLi = (c: Course, a?: Asg) => h('li', { class: 'r', onclick: () => { course = c.id; window.scrollTo(0, 0); again(); } },
    h('div', { class: 'grow' }, h('div', null, cTitle(c)), h('div', { class: 'xs mut' }, [c.code, c.hours ? `${c.hours} ${s('hours')}` : null, a ? `${s('due')} ${d(a.due_on)}` : null].filter(Boolean).join(' · '))),
    done.has(c.id) && !a ? pill(s('done'), 'grn') : pill(s('start'), a ? 'amb' : ''));
  if (!mine.length && !open.length && !rs.length) return [h('div', { class: 'empty' }, s('noLearning'))];
  return [
    toAck.length ? card(`${s('toConfirm')} (${toAck.length})`, h('ul', { class: 'list' }, toAck.map(resLi)), { flush: true }) : null,
    mine.length ? card(`${s('myCourses')} (${mine.length})`, h('ul', { class: 'list' }, mine.map((m) => courseLi(m.c, m.a))), { flush: true }) : null,
    open.length ? card(s('openCourses'), h('ul', { class: 'list' }, open.map((c) => courseLi(c))), { flush: true }) : null,
    rs.filter((r) => !r.needs_my_ack).length ? card(s('resources'), h('ul', { class: 'list' }, rs.filter((r) => !r.needs_my_ack).map(resLi)), { flush: true }) : null,
  ].filter(Boolean) as Node[];
}

function courseView(c: Course, a: Asg | undefined, hasLesson: boolean, back: () => void, again: () => void): Node[] {
  void sb.rpc('trn_touch', { p_kind: 'course', p_id: c.id }).then(() => undefined, () => undefined);
  const lessonBox = h('div', null);
  if (hasLesson) {
    if (lessons.has(c.id)) { const ls = lessons.get(c.id); if (ls) lessonBox.append(card(null, lessonPlayer(ls, { title: cTitle(c), onFinal: () => void takeQuiz(c, again) }), { flush: true })); }
    else { lessonBox.append(h('div', { class: 'empty' }, h('span', { class: 'spin sm', role: 'status', 'aria-label': '…' }))); void loadLesson(c.id).then((ls) => { lessons.set(c.id, ls); again(); }, () => lessons.set(c.id, null)); }
  }
  return [
    h('button', { class: 'backbtn', onclick: () => { stopPlayers(); back(); } }, '← ' + s('learn')),
    lessonBox,
    card(cTitle(c), [
      c.description ? h('p', { class: 'pre' }, c.description) : null,
      h('div', { class: 'xs mut' }, [a ? `${s('due')} ${d(a.due_on)}` : null, c.hours ? `${c.hours} ${s('hours')}` : null, c.questions_n ? `${s('passMark')} ${c.pass_mark ?? 80}%` : null,
        c.max_attempts ? `${c.max_attempts} ${s('tries')}` : null].filter(Boolean).join(' · ')),
      h('div', { class: 'row' },
        c.material_path ? h('button', { class: 'btn', onclick: () => openFile(c.material_path!) }, s('reading')) : null,
        c.link && /^https:\/\//i.test(c.link) ? h('a', { class: 'btn', href: c.link, target: '_blank', rel: 'noopener noreferrer' }, s('video')) : null,
        c.questions_n ? h('button', { class: hasLesson ? 'btn' : 'btn p', onclick: () => void takeQuiz(c, again) }, hasLesson ? s('finalQuiz') : s('quiz')) : null),
    ] as Node[]),
  ];
}

async function takeQuiz(c: Course, again: () => void) {
  let st: { attempt_id: string; pass_mark: number; questions: QuizQ[] };
  try { st = await rpc('trn_quiz_start', { p_course: c.id }); } catch { return; }
  const picks = new Map<string, Set<string>>();
  const body = st.questions.map((q, i) => h('div', { class: 'qz' }, h('div', { class: 'qzq' }, `${i + 1}. ${lang === 'th' && q.q_th ? q.q_th : q.q}`, q.multi ? h('span', { class: 'xs mut' }, ` (${s('pickAll')})`) : null),
    q.options.map((o) => {
      const inp = h('input', { type: q.multi ? 'checkbox' : 'radio', name: 'q' + q.id, value: o.key }) as HTMLInputElement;
      inp.addEventListener('change', () => { const set = q.multi ? (picks.get(q.id) ?? new Set<string>()) : new Set<string>(); if (inp.checked) set.add(o.key); else set.delete(o.key); picks.set(q.id, set); });
      return h('label', { class: 'chk qzo' }, inp, ' ', lang === 'th' && o.text_th ? o.text_th : o.text);
    })));
  const { close } = sheet(`${s('quiz')} · ${cTitle(c)}`, [h('div', { class: 'mut sm' }, s('quizHelp').replace('{p}', String(st.pass_mark))), ...body] as Node[],
    [h('button', { type: 'submit', class: 'btn p' }, s('handIn'))], async () => {
      const missing = st.questions.filter((q) => !(picks.get(q.id)?.size)).length;
      if (missing && !confirm(s('unanswered').replace('{n}', String(missing)))) return;
      try {
        const r = await rpc<{ score: number; passed: boolean; pass_mark: number; right: number; total: number }>('trn_quiz_submit', { p_attempt: st.attempt_id, p_answers: Object.fromEntries([...picks].map(([k, v]) => [k, [...v]])) });
        close();
        const res = sheet(r.passed ? s('passed') : s('failed'), [h('div', { class: 'kpis' },
          h('div', { class: `kpi ${r.passed ? 'grn' : 'red'}` }, h('div', { class: 'v' }, `${r.score}%`), h('div', { class: 'l' }, s('score'))),
          h('div', { class: 'kpi' }, h('div', { class: 'v' }, `${r.right}/${r.total}`), h('div', { class: 'l' }, s('right')))),
          h('div', { class: 'mut sm' }, r.passed ? s('passedHelp') : s('failedHelp'))] as Node[],
          r.passed ? [] : [h('button', { type: 'button', class: 'btn p', onclick: () => { res.close(); void takeQuiz(c, again); } }, s('tryAgain'))]);
        if (r.passed) { course = null; stopPlayers(); }
        again();
      } catch { /* shown */ }
    });
}
