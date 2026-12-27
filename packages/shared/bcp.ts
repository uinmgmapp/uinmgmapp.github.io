// BCP call tree: emergency alerts to staff phones, answers with the time, the leader's team list with phone numbers,
// and the coordinator's board. Used by the field app (Today banner, Team, BCP board, alerts on this phone),
// Workplace (Home banner, Team) and HR (BCP tab).
import { sb, errText } from './supabase';
import { card, field, sheet } from './shell';
import { icon } from './icons';
import { h, toast, fmtDateTime } from './ui';
import { lang } from './i18n';
import { confirmItsYou } from './auth';

const EN = {
  alert: 'Emergency alert', drill: 'Emergency drill', drillTag: 'DRILL', startedBy: 'Started by', at: 'at',
  areYouSafe: 'Are you safe? Tap one answer.', safe: "I'm safe", help: 'I need help', na: 'Not affected', noAnswer: 'No answer',
  youAnswered: 'You answered', changeAnswer: 'Change my answer', helpNote: 'Where are you and what do you need? (optional)', send: 'Send',
  unconfirmed: 'Not confirmed by a second person yet', confirm: 'Confirm this alert', confirmed: 'Confirmed',
  confirmHelp: 'A second coordinator or Admin confirms a real alert within 10 minutes. It still goes out before that.',
  teamOpen: 'in your team have not answered', openTeam: 'Open team list', openBoard: 'Open BCP board',
  team: 'Team members', teamHelp: 'Your direct reports and anyone HR named you as BCP leader or backup for.',
  teamNone: 'Nobody reports to you yet.', inAt: 'In', outAt: 'Out', late: 'late', early: 'left early', notIn: 'Not clocked in', onLeave: 'On leave',
  mins: 'min', call: 'Call', work: 'Work', mobile: 'Mobile', noPhone: 'No phone number in HR',
  reachedSafe: 'Reached: safe', reachedHelp: 'Reached: needs help', calledNo: 'Called: no answer', called: 'Called',
  alertsOff: 'Alerts are off on their phone',
  board: 'BCP board', start: 'Start an alert', startDrill: 'Start a drill', scenario: 'What happened', message: 'Message to staff',
  who: 'Who gets it', everyone: 'Everyone', oneSite: 'One site', oneUnit: 'One unit (and the units under it)', isDrill: 'This is a drill',
  startHelp: 'It goes to everyone you choose straight away, as a phone notification and a red banner in the apps.',
  close: 'Close the alert', closeNote: 'What happened, in a line (kept with the record)', closed: 'Closed',
  total: 'Sent to', answered: 'Answered', reached: 'Reached', stillOpen: 'Not reached', needHelp: 'Need help',
  to80: 'Minutes to reach 80%', toAll: 'Minutes to reach everyone', history: 'Past alerts and drills', none: 'None yet.',
  leader: 'Leader', sentPush: 'Phone notification sent', noPush: 'No phone notification (alerts off)',
  sFire: 'Fire', sFlood: 'Flood', sPower: 'Power cut', sIt: 'IT outage', sSecurity: 'Security threat', sHealth: 'Health emergency', sWeather: 'Severe weather', sOther: 'Other',
  phoneAlerts: 'Emergency alerts on this phone', alertsOnHere: 'Alerts are on for this phone.', alertsOffHere: 'Alerts are off for this phone. Turn them on so you hear about an emergency even when the app is closed.',
  change: 'Change', alertsSwitch: 'Emergency alerts', turnOn: 'Turn on alerts', turnOff: 'Turn off on this phone', test: 'Send me a test', testSent: 'Test sent. It should arrive in a few seconds.',
  iphoneFirst: 'On iPhone, add the field app to your Home Screen first: tap Share, then Add to Home Screen. Open it from the Home Screen icon and turn alerts on there.',
  blocked: 'Notifications are blocked for this app in the phone settings. Allow them there, then try again.',
  noSupport: 'This browser cannot get notifications. Use Safari on iPhone (from the Home Screen) or Chrome on Android.',
  myMobile: 'Personal mobile for emergencies (optional)', myMobileHelp: 'Only your leader and BCP coordinators see it, and only during an alert or drill. Leave it empty to remove it.',
  save: 'Save', saved: 'Saved',
};
const TH: typeof EN = {
  alert: 'แจ้งเหตุฉุกเฉิน', drill: 'ซ้อมแผนฉุกเฉิน', drillTag: 'ซ้อม', startedBy: 'แจ้งโดย', at: 'เวลา',
  areYouSafe: 'คุณปลอดภัยหรือไม่ แตะคำตอบหนึ่งข้อ', safe: 'ฉันปลอดภัย', help: 'ฉันต้องการความช่วยเหลือ', na: 'ไม่ได้รับผลกระทบ', noAnswer: 'ยังไม่ตอบ',
  youAnswered: 'คุณตอบแล้ว', changeAnswer: 'เปลี่ยนคำตอบ', helpNote: 'คุณอยู่ที่ไหนและต้องการอะไร (ไม่บังคับ)', send: 'ส่ง',
  unconfirmed: 'ยังไม่มีผู้ยืนยันคนที่สอง', confirm: 'ยืนยันการแจ้งเหตุนี้', confirmed: 'ยืนยันแล้ว',
  confirmHelp: 'ผู้ประสานงานหรือผู้ดูแลระบบอีกคนยืนยันเหตุจริงภายใน 10 นาที แต่การแจ้งจะส่งออกไปก่อนแล้ว',
  teamOpen: 'คนในทีมยังไม่ตอบ', openTeam: 'เปิดรายชื่อทีม', openBoard: 'เปิดกระดาน BCP',
  team: 'สมาชิกในทีม', teamHelp: 'ผู้ใต้บังคับบัญชาโดยตรง และคนที่ HR กำหนดให้คุณเป็นหัวหน้าหรือผู้แทนในแผน BCP',
  teamNone: 'ยังไม่มีผู้ใต้บังคับบัญชา', inAt: 'เข้า', outAt: 'ออก', late: 'สาย', early: 'ออกก่อน', notIn: 'ยังไม่ลงเวลาเข้า', onLeave: 'ลา',
  mins: 'นาที', call: 'โทร', work: 'ที่ทำงาน', mobile: 'มือถือ', noPhone: 'ไม่มีเบอร์โทรใน HR',
  reachedSafe: 'ติดต่อได้: ปลอดภัย', reachedHelp: 'ติดต่อได้: ต้องการความช่วยเหลือ', calledNo: 'โทรแล้ว: ไม่รับสาย', called: 'โทรแล้ว',
  alertsOff: 'ยังไม่เปิดการแจ้งเตือนบนโทรศัพท์',
  board: 'กระดาน BCP', start: 'เริ่มแจ้งเหตุ', startDrill: 'เริ่มการซ้อม', scenario: 'เกิดอะไรขึ้น', message: 'ข้อความถึงพนักงาน',
  who: 'ส่งถึงใคร', everyone: 'ทุกคน', oneSite: 'สถานที่เดียว', oneUnit: 'หน่วยงานเดียว (รวมหน่วยงานย่อย)', isDrill: 'นี่คือการซ้อม',
  startHelp: 'ส่งถึงทุกคนที่เลือกทันที เป็นการแจ้งเตือนบนโทรศัพท์และแถบสีแดงในแอป',
  close: 'ปิดการแจ้งเหตุ', closeNote: 'สรุปสั้น ๆ (เก็บไว้กับบันทึก)', closed: 'ปิดแล้ว',
  total: 'ส่งถึง', answered: 'ตอบแล้ว', reached: 'ติดต่อได้', stillOpen: 'ยังติดต่อไม่ได้', needHelp: 'ต้องการความช่วยเหลือ',
  to80: 'นาทีที่ติดต่อได้ 80%', toAll: 'นาทีที่ติดต่อได้ทุกคน', history: 'การแจ้งเหตุและการซ้อมที่ผ่านมา', none: 'ยังไม่มี',
  leader: 'หัวหน้า', sentPush: 'ส่งแจ้งเตือนแล้ว', noPush: 'ไม่ได้ส่งแจ้งเตือน (ปิดอยู่)',
  sFire: 'ไฟไหม้', sFlood: 'น้ำท่วม', sPower: 'ไฟฟ้าดับ', sIt: 'ระบบไอทีขัดข้อง', sSecurity: 'ภัยคุกคามความปลอดภัย', sHealth: 'เหตุฉุกเฉินด้านสุขภาพ', sWeather: 'สภาพอากาศรุนแรง', sOther: 'อื่น ๆ',
  phoneAlerts: 'การแจ้งเหตุฉุกเฉินบนโทรศัพท์นี้', alertsOnHere: 'เปิดการแจ้งเตือนบนโทรศัพท์นี้แล้ว', alertsOffHere: 'ยังไม่ได้เปิดการแจ้งเตือนบนโทรศัพท์นี้ เปิดไว้เพื่อให้รู้เมื่อเกิดเหตุฉุกเฉินแม้ปิดแอปอยู่',
  change: 'เปลี่ยน', alertsSwitch: 'แจ้งเตือนเหตุฉุกเฉิน', turnOn: 'เปิดการแจ้งเตือน', turnOff: 'ปิดบนโทรศัพท์นี้', test: 'ส่งทดสอบถึงฉัน', testSent: 'ส่งทดสอบแล้ว ควรได้รับภายในไม่กี่วินาที',
  iphoneFirst: 'บน iPhone ให้เพิ่มแอปภาคสนามไปที่หน้าจอโฮมก่อน: แตะแชร์ แล้วเลือกเพิ่มไปยังหน้าจอโฮม เปิดแอปจากไอคอนนั้นแล้วเปิดการแจ้งเตือน',
  blocked: 'การแจ้งเตือนของแอปนี้ถูกปิดในการตั้งค่าโทรศัพท์ อนุญาตที่นั่นก่อนแล้วลองอีกครั้ง',
  noSupport: 'เบราว์เซอร์นี้รับการแจ้งเตือนไม่ได้ ใช้ Safari บน iPhone (เปิดจากหน้าจอโฮม) หรือ Chrome บน Android',
  myMobile: 'เบอร์มือถือส่วนตัวสำหรับเหตุฉุกเฉิน (ไม่บังคับ)', myMobileHelp: 'เห็นได้เฉพาะหัวหน้าและผู้ประสานงาน BCP และเฉพาะระหว่างเหตุหรือการซ้อม เว้นว่างเพื่อลบ',
  save: 'บันทึก', saved: 'บันทึกแล้ว',
};
export const bt = (k: keyof typeof EN) => (lang === 'th' ? TH : EN)[k];
const SCEN: Record<string, keyof typeof EN> = { fire: 'sFire', flood: 'sFlood', power: 'sPower', it: 'sIt', security: 'sSecurity', health: 'sHealth', weather: 'sWeather', other: 'sOther' };
export const scenLabel = (s: string) => bt(SCEN[s] ?? 'sOther');
const hm = (iso: string) => new Date(iso).toLocaleTimeString(lang === 'th' ? 'th-TH' : 'en-GB', { hour: '2-digit', minute: '2-digit' });

export type Summary = { total: number; answered: number; reached: number; safe: number; help: number; not_affected: number; no_answer: number; min_to_80: number | null; min_to_all: number | null };
export type BcpEvent = { id: string; ref: string; drill: boolean; scenario: string; message: string; started_at: string; started_by: string; confirmed: boolean; unconfirmed: boolean;
  mine_started: boolean; me: { answer: string | null; answered_at: string | null } | null; team_open: number; counts: Summary | null };
export type BcpMe = { coord: boolean; alerts_on: boolean; mobile: string | null; events: BcpEvent[] };
export type Hooks = {
  /** Ask for the authenticator first; false = cancelled. */
  mfa: () => Promise<boolean>;
  /** Redraw the page after a change. */
  redraw: () => void;
  /** Send my answer (the field app queues it so it works without signal). */
  answer?: (ev: BcpEvent, answer: string, note: string | null) => Promise<void>;
  openTeam?: () => void;
  openBoard?: (ev: BcpEvent) => void;
};

export async function loadBcp(): Promise<BcpMe | null> {
  const { data, error } = await sb.rpc('bcp_me');
  return error ? null : (data as BcpMe);
}

const tel = (n: string) => 'tel:' + n.replace(/[^0-9+]/g, '');
function phones(p: { phone: string | null; mobile: string | null }) {
  const out: Node[] = [];
  if (p.phone) out.push(h('a', { class: 'btn sm', href: tel(p.phone), 'aria-label': `${bt('call')} ${bt('work')} ${p.phone}` }, icon('phone'), ' ', bt('work')));
  if (p.mobile) out.push(h('a', { class: 'btn sm', href: tel(p.mobile), 'aria-label': `${bt('call')} ${bt('mobile')} ${p.mobile}` }, icon('phone'), ' ', bt('mobile')));
  if (!out.length) out.push(h('span', { class: 'xs mut' }, bt('noPhone')));
  return out;
}
const eff = (b: { answer: string | null; call_result: string | null }) => (b.call_result === 'safe' || b.call_result === 'help' ? b.call_result : b.answer);
function answerPill(b: { answer: string | null; answered_at?: string | null; call_result: string | null; called_at?: string | null }) {
  const e = eff(b);
  const label = b.call_result === 'safe' ? bt('reachedSafe') : b.call_result === 'help' ? bt('reachedHelp') : e === 'safe' ? bt('safe') : e === 'help' ? bt('help') : e === 'na' ? bt('na')
    : b.call_result === 'no_answer' ? bt('calledNo') : bt('noAnswer');
  const tone = e === 'help' ? 'red' : e === 'safe' || e === 'na' ? 'grn' : 'amb';
  const when = b.call_result && b.called_at && b.call_result !== 'no_answer' ? b.called_at : b.answered_at;
  return h('span', { class: `pill ${tone}` }, label, when ? ` · ${hm(when)}` : '');
}
const rank = (b: { answer: string | null; call_result: string | null }) => { const e = eff(b); return e === 'help' ? 0 : !e ? 1 : e === 'na' ? 2 : 3; };

async function recordCall(evId: string, empId: string, result: string, hooks: Hooks) {
  const { error } = await sb.rpc('bcp_call', { p_event: evId, p_emp: empId, p_result: result });
  if (error) toast(errText(error), 'err'); else { toast(bt('saved')); hooks.redraw(); }
}
function callButtons(evId: string, empId: string, hooks: Hooks) {
  return h('div', { class: 'row wrap' },
    h('button', { class: 'btn sm', type: 'button', onclick: () => recordCall(evId, empId, 'safe', hooks) }, bt('reachedSafe')),
    h('button', { class: 'btn sm d', type: 'button', onclick: () => recordCall(evId, empId, 'help', hooks) }, bt('reachedHelp')),
    h('button', { class: 'btn sm', type: 'button', onclick: () => recordCall(evId, empId, 'no_answer', hooks) }, bt('calledNo')));
}

/** The red banner on Today / Home while an alert is running: my answer, confirm (coordinators), my team's open count. */
export function alertBanners(m: BcpMe | null, hooks: Hooks): HTMLElement[] {
  if (!m) return [];
  return m.events.map((ev) => {
    const mine = ev.me;
    const ask = (a: string) => {
      if (a !== 'help') { void hooks.answer?.(ev, a, null); return; }
      const note = h('textarea', { rows: 3, maxlength: 300 });
      const s = sheet(bt('help'), [field(bt('helpNote'), note, { full: true })], [h('button', { class: 'btn d', type: 'submit' }, bt('send'))],
        async () => { s.close(); await hooks.answer?.(ev, 'help', note.value.trim() || null); });
    };
    const answerRow = h('div', { class: 'bcpans' },
      h('button', { class: 'btn grn', type: 'button', onclick: () => ask('safe') }, bt('safe')),
      h('button', { class: 'btn d', type: 'button', onclick: () => ask('help') }, bt('help')),
      h('button', { class: 'btn', type: 'button', onclick: () => ask('na') }, bt('na')));
    const confirmIt = async () => {
      if (!(await hooks.mfa())) return;
      const { error } = await sb.rpc('bcp_confirm', { p_event: ev.id });
      if (error) toast(errText(error), 'err'); else { toast(bt('confirmed')); hooks.redraw(); }
    };
    return h('section', { class: ev.drill ? 'bcpban drill' : 'bcpban', role: 'alert' },
      h('div', { class: 'bcphd' }, icon('alert'), h('b', null, ev.drill ? `${bt('drillTag')} · ${bt('drill')}` : bt('alert')), h('span', { class: 'xs' }, `${ev.ref} · ${scenLabel(ev.scenario)} · ${hm(ev.started_at)}`)),
      h('p', { class: 'bcpmsg' }, ev.message),
      h('div', { class: 'xs' }, `${bt('startedBy')} ${ev.started_by}`, !ev.drill ? (ev.confirmed ? ` · ${bt('confirmed')}` : ` · ${bt('unconfirmed')}`) : ''),
      mine ? (mine.answer
        ? h('div', { class: 'bcpme' }, h('span', null, `${bt('youAnswered')}: `, h('b', null, mine.answer === 'safe' ? bt('safe') : mine.answer === 'help' ? bt('help') : bt('na')), mine.answered_at ? ` · ${hm(mine.answered_at)}` : ''),
            h('details', null, h('summary', null, bt('changeAnswer')), answerRow))
        : h('div', null, h('p', { class: 'b' }, bt('areYouSafe')), answerRow)) : null,
      ev.team_open > 0 ? h('div', { class: 'bcpteam' }, h('span', null, h('b', null, String(ev.team_open)), ' ', bt('teamOpen')),
        hooks.openTeam ? h('button', { class: 'btn sm', type: 'button', onclick: hooks.openTeam }, bt('openTeam')) : null) : null,
      m.coord ? h('div', { class: 'row wrap' },
        !ev.drill && !ev.confirmed && !ev.mine_started ? h('button', { class: 'btn sm', type: 'button', onclick: confirmIt, title: bt('confirmHelp') }, bt('confirm')) : null,
        ev.counts ? h('span', { class: 'xs' }, `${bt('reached')} ${ev.counts.reached}/${ev.counts.total} · ${bt('needHelp')} ${ev.counts.help}`) : null,
        hooks.openBoard ? h('button', { class: 'btn sm', type: 'button', onclick: () => hooks.openBoard!(ev) }, bt('openBoard')) : null) : null);
  });
}

type Member = { id: string; name: string; nickname: string | null; position: string | null; unit: string | null; direct: boolean; in_at: string | null; out_at: string | null;
  late_min: number | null; early_min: number | null; on_leave: boolean; alerts_on: boolean; phone: string | null; mobile: string | null;
  bcp: { answer: string | null; answered_at: string | null; note: string | null; call_result: string | null; called_at: string | null } | null };

/** Team member list: today's attendance every day; during an alert, each person's answer, sorted so those to call come first. */
export async function teamList(hooks: Hooks): Promise<HTMLElement> {
  const { data, error } = await sb.rpc('team_members');
  if (error) return h('div', { class: 'banner bad' }, errText(error));
  const d = data as { event: { id: string; ref: string; drill: boolean; message: string; started_at: string } | null; people: Member[] };
  const ev = d.event;
  const people = [...d.people];
  if (ev) people.sort((a, b) => rank(a.bcp ?? { answer: null, call_result: null }) - rank(b.bcp ?? { answer: null, call_result: null }) || a.name.localeCompare(b.name));
  const today = (p: Member) => p.on_leave ? h('span', { class: 'pill blu' }, bt('onLeave'))
    : p.in_at ? h('span', { class: `pill ${p.late_min ? 'amb' : 'grn'}` }, `${bt('inAt')} ${hm(p.in_at)}`, p.late_min ? ` · ${bt('late')} ${p.late_min} ${bt('mins')}` : '',
        p.out_at ? ` · ${bt('outAt')} ${hm(p.out_at)}` : '', p.early_min ? ` · ${bt('early')} ${p.early_min} ${bt('mins')}` : '')
    : h('span', { class: 'pill' }, bt('notIn'));
  const rows = people.map((p) => h('li', { class: 'tmrow' },
    h('div', { class: 'grow' },
      h('div', null, h('span', { class: 'b' }, p.name), p.nickname ? h('span', { class: 'mut' }, ` (${p.nickname})`) : null),
      h('div', { class: 'xs mut' }, [p.position, p.unit].filter(Boolean).join(' · ')),
      h('div', { class: 'row wrap' }, ev && p.bcp ? answerPill(p.bcp) : null, today(p), !p.alerts_on && ev ? h('span', { class: 'pill' }, bt('alertsOff')) : null),
      ev && p.bcp?.note ? h('div', { class: 'sm' }, `“${p.bcp.note}”`) : null,
      h('div', { class: 'row wrap' }, ...phones(p)),
      ev && p.bcp && rank(p.bcp) < 3 ? callButtons(ev.id, p.id, hooks) : null)));
  return card(`${bt('team')} (${people.length})`, h('div', null,
    ev ? h('div', { class: ev.drill ? 'banner warn' : 'banner bad' }, h('b', null, `${ev.drill ? bt('drill') : bt('alert')} ${ev.ref}`), ` · ${hm(ev.started_at)} · ${ev.message}`) : null,
    people.length ? h('ul', { class: 'list' }, rows) : h('div', { class: 'empty' }, bt('teamNone')),
    h('p', { class: 'xs mut pad' }, bt('teamHelp'))), { flush: true });
}

/** Start an alert or a drill (Admin or BCP coordinator). */
export async function startSheet(hooks: Hooks, drill = false) {
  const [st, un] = await Promise.all([sb.from('sites').select('id, name').order('name'), sb.from('units').select('id, name').order('name')]);
  const scen = h('select', { required: true }, ...Object.keys(SCEN).map((k) => h('option', { value: k }, scenLabel(k))));
  const msg = h('textarea', { rows: 3, required: true, minlength: 3, maxlength: 500 });
  const who = h('select', null, h('option', { value: 'all' }, bt('everyone')), h('option', { value: 'site' }, bt('oneSite')), h('option', { value: 'unit' }, bt('oneUnit')));
  const site = h('select', { hidden: true }, ...((st.data ?? []) as { id: string; name: string }[]).map((s) => h('option', { value: s.id }, s.name)));
  const unit = h('select', { hidden: true }, ...((un.data ?? []) as { id: string; name: string }[]).map((u) => h('option', { value: u.id }, u.name)));
  who.onchange = () => { site.hidden = who.value !== 'site'; unit.hidden = who.value !== 'unit'; };
  const isDrill = h('input', { type: 'checkbox', checked: drill || undefined });
  const s = sheet(drill ? bt('startDrill') : bt('start'), [
    h('p', { class: 'sm' }, bt('startHelp')),
    field(bt('scenario'), scen), field(bt('message'), msg, { full: true }),
    field(bt('who'), h('div', null, who, site, unit)),
    h('label', { class: 'chk' }, isDrill, ' ', bt('isDrill')),
  ], [h('button', { class: 'btn d', type: 'submit' }, drill ? bt('startDrill') : bt('start'))], async () => {
    // a fresh Face ID, fingerprint or code every time, so a phone left unlocked cannot start one
    if (!(await confirmItsYou())) return;
    const p = { scenario: scen.value, message: msg.value.trim(), drill: isDrill.checked,
      sites: who.value === 'site' && site.value ? [site.value] : [], units: who.value === 'unit' && unit.value ? [unit.value] : [] };
    const { error } = await sb.rpc('bcp_activate', { p });
    if (error) { toast(errText(error), 'err'); return; }
    s.close(); toast(p.drill ? bt('drill') : bt('alert')); hooks.redraw();
  });
}

const kpi = (v: number | string, l: string, tone = '') => h('div', { class: tone ? `kpi ${tone}` : 'kpi' }, h('div', { class: 'v' }, String(v)), h('div', { class: 'l' }, l));
function summaryKpis(s: Summary) {
  return h('div', { class: 'kpis' }, kpi(s.total, bt('total')), kpi(s.reached, bt('reached'), 'grn'), kpi(s.no_answer, bt('stillOpen'), s.no_answer ? 'amb' : ''),
    kpi(s.help, bt('needHelp'), s.help ? 'red' : ''), s.min_to_80 != null ? kpi(s.min_to_80, bt('to80')) : null, s.min_to_all != null ? kpi(s.min_to_all, bt('toAll')) : null);
}

type BoardPerson = { id: string; name: string; unit: string | null; leader: string | null; answer: string | null; answered_at: string | null; note: string | null;
  call_result: string | null; called_by: string | null; called_at: string | null; pushed: boolean; phone: string | null; mobile: string | null };

/** The coordinator's live board for one alert: who is safe, who needs help, who to call; confirm and close. */
export async function boardView(evId: string, hooks: Hooks): Promise<HTMLElement> {
  const { data, error } = await sb.rpc('bcp_board', { p_event: evId });
  if (error) return h('div', { class: 'banner bad' }, errText(error));
  const d = data as { event: { id: string; ref: string; drill: boolean; scenario: string; message: string; status: string; started_at: string; started_by_name: string;
    confirmed_at: string | null; confirmed_by_name: string | null; unconfirmed: boolean; closed_at: string | null; close_note: string | null }; summary: Summary; people: BoardPerson[] };
  const ev = d.event, live = ev.status === 'active';
  const closeIt = () => {
    const note = h('textarea', { rows: 2, maxlength: 300 });
    const s = sheet(bt('close'), [field(bt('closeNote'), note, { full: true })], [h('button', { class: 'btn p', type: 'submit' }, bt('close'))], async () => {
      if (!(await hooks.mfa())) return;
      const { error: e } = await sb.rpc('bcp_close', { p_event: ev.id, p_note: note.value.trim() || null });
      if (e) toast(errText(e), 'err'); else { s.close(); toast(bt('closed')); hooks.redraw(); }
    });
  };
  const confirmIt = async () => {
    if (!(await hooks.mfa())) return;
    const { error: e } = await sb.rpc('bcp_confirm', { p_event: ev.id });
    if (e) toast(errText(e), 'err'); else hooks.redraw();
  };
  return h('div', null,
    h('div', { class: ev.drill ? 'banner warn' : 'banner bad' }, h('b', null, `${ev.drill ? bt('drill') : bt('alert')} ${ev.ref} · ${scenLabel(ev.scenario)}`), h('div', null, ev.message),
      h('div', { class: 'xs' }, `${bt('startedBy')} ${ev.started_by_name} · ${fmtDateTime(ev.started_at, lang)}`,
        ev.drill ? '' : ev.confirmed_at ? ` · ${bt('confirmed')}: ${ev.confirmed_by_name ?? ''}` : ` · ${bt('unconfirmed')}`,
        ev.closed_at ? ` · ${bt('closed')} ${fmtDateTime(ev.closed_at, lang)}` : ''),
      ev.close_note ? h('div', { class: 'sm' }, ev.close_note) : null),
    summaryKpis(d.summary),
    live ? h('div', { class: 'row wrap' },
      !ev.drill && !ev.confirmed_at ? h('button', { class: 'btn', type: 'button', onclick: confirmIt, title: bt('confirmHelp') }, bt('confirm')) : null,
      h('button', { class: 'btn p', type: 'button', onclick: closeIt }, bt('close'))) : null,
    card(bt('board'), h('ul', { class: 'list' }, d.people.map((p) => h('li', { class: 'tmrow' },
      h('div', { class: 'grow' },
        h('div', null, h('span', { class: 'b' }, p.name), h('span', { class: 'xs mut' }, ` · ${[p.unit, p.leader ? `${bt('leader')}: ${p.leader}` : null].filter(Boolean).join(' · ')}`)),
        h('div', { class: 'row wrap' }, answerPill(p), p.pushed ? null : h('span', { class: 'pill' }, bt('noPush')),
          p.called_by ? h('span', { class: 'xs mut' }, `${bt('called')}: ${p.called_by}`) : null),
        p.note ? h('div', { class: 'sm' }, `“${p.note}”`) : null,
        live ? h('div', { class: 'row wrap' }, ...phones(p)) : null,
        live && rank(p) < 3 ? callButtons(ev.id, p.id, hooks) : null)))), { flush: true }));
}

// ---------- this phone ----------
const b64 = (s: string) => { const p = '='.repeat((4 - (s.length % 4)) % 4); const raw = atob((s + p).replace(/-/g, '+').replace(/_/g, '/')); return Uint8Array.from(raw, (c) => c.charCodeAt(0)); };
const isIos = () => /iPhone|iPad|iPod/.test(navigator.userAgent);
const standalone = () => matchMedia('(display-mode: standalone)').matches || (navigator as unknown as { standalone?: boolean }).standalone === true;

async function currentSub(): Promise<PushSubscription | null> {
  if (!('serviceWorker' in navigator) || !('PushManager' in window)) return null;
  const reg = await navigator.serviceWorker.getRegistration();
  return reg ? reg.pushManager.getSubscription() : null;
}

/** "Emergency alerts on this phone" (field app, More): turn on, test, turn off; and the optional personal mobile. */
export async function alertsCard(m: BcpMe | null, redraw: () => void): Promise<HTMLElement> {
  const sub = await currentSub().catch(() => null);
  const supported = 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;
  const msg = h('p', { class: 'sm' });
  let body: Node[];
  const on = async () => {
    if (Notification.permission === 'denied') { msg.textContent = bt('blocked'); return; }
    const perm = await Notification.requestPermission();
    if (perm !== 'granted') { msg.textContent = bt('blocked'); return; }
    const key = await sb.rpc('bcp_vapid_public');
    if (key.error || !key.data) { toast(errText(key.error), 'err'); return; }
    const reg = await navigator.serviceWorker.ready;
    try {
      const s = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: b64(String(key.data)) });
      const j = s.toJSON();
      const { error } = await sb.rpc('bcp_push_save', { p_endpoint: s.endpoint, p_p256dh: j.keys?.p256dh, p_auth: j.keys?.auth, p_ua: navigator.userAgent });
      if (error) toast(errText(error), 'err'); else { toast(bt('alertsOnHere')); redraw(); }
    } catch (e) { toast(String((e as Error).message ?? e), 'err'); }
  };
  const off = async () => {
    if (sub) { await sb.rpc('bcp_push_delete', { p_endpoint: sub.endpoint }); await sub.unsubscribe().catch(() => false); }
    redraw();
  };
  const test = async () => {
    const { error } = await sb.rpc('bcp_push_test');
    if (error) toast(errText(error), 'err'); else toast(bt('testSent'));
  };
  // one switch: on subscribes this phone, off removes it (the browser asks for permission the first time)
  const isOn = Boolean(sub && supported && Notification.permission === 'granted');
  const canUse = supported && !(isIos() && !standalone());
  const sw = h('input', { type: 'checkbox', role: 'switch', class: 'switch', checked: isOn || undefined, disabled: !canUse || undefined,
    'aria-label': bt('phoneAlerts') }) as HTMLInputElement;
  sw.addEventListener('change', async () => { sw.disabled = true; if (sw.checked) await on(); else await off(); sw.disabled = false; redraw(); });
  body = [
    h('label', { class: 'swrow' }, h('span', { class: 'grow' }, h('span', { class: 'b sm' }, bt('alertsSwitch')),
      h('span', { class: 'xs mut' }, !supported ? bt('noSupport') : !canUse ? bt('iphoneFirst') : isOn ? bt('alertsOnHere') : bt('alertsOffHere'))), sw),
    isOn ? h('div', { class: 'row wrap' }, h('button', { class: 'btn sm', type: 'button', onclick: test }, bt('test'))) : null,
  ].filter(Boolean) as Node[];
  return card(bt('phoneAlerts'), h('div', { class: 'swlist' }, ...body, msg));
}

/** Personal mobile for emergencies, shown in My profile under Phone. Looks like the other profile fields
 *  (value, then Change), but the person changes it straight away: it is theirs and needs no HR approval. */
export function emergencyMobileField(): HTMLElement {
  const val = h('span', { class: 'grow' }, '—');
  let cur = '';
  const show = () => { val.textContent = cur || '—'; };
  void sb.rpc('bcp_me').then(({ data }) => { cur = (data as { mobile?: string | null } | null)?.mobile ?? ''; show(); });
  const change = () => {
    const mob = h('input', { type: 'tel', inputmode: 'tel', autocomplete: 'tel', maxlength: 20, value: cur }) as HTMLInputElement;
    const { close } = sheet(bt('myMobile'), [field(bt('myMobile'), mob, { full: true, help: bt('myMobileHelp') })],
      [h('button', { type: 'submit', class: 'btn p' }, bt('save'))], async () => {
        const { error } = await sb.rpc('bcp_contact_save', { p_mobile: mob.value });
        if (error) { toast(errText(error), 'err'); return; }
        cur = mob.value.trim(); show(); toast(bt('saved')); close();
      });
    mob.focus();
  };
  return h('div', { class: 'fl' }, h('label', null, bt('myMobile')),
    h('div', { class: 'row' }, val, h('button', { type: 'button', class: 'btn sm ghost', onclick: change }, bt('change'))));
}

/** Past alerts and drills, for HR and coordinators. */
export function historyCard(events: { id: string; ref: string; drill: boolean; scenario: string; message: string; status: string; started_at: string; started_by: string;
  confirmed_by: string | null; unconfirmed: boolean; closed_at: string | null; summary: Summary }[], open: (id: string) => void) {
  return card(bt('history'), events.length ? h('ul', { class: 'list' }, events.map((e) => h('li', null,
    h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, e.ref), ' ', e.drill ? h('span', { class: 'pill amb' }, bt('drillTag')) : null, ' ', scenLabel(e.scenario)),
      h('div', { class: 'xs mut' }, `${fmtDateTime(e.started_at, lang)} · ${e.started_by} · ${bt('reached')} ${e.summary.reached}/${e.summary.total}`,
        e.summary.min_to_80 != null ? ` · 80%: ${e.summary.min_to_80} ${bt('mins')}` : '')),
    h('span', { class: `pill ${e.status === 'active' ? 'red' : ''}` }, e.status === 'active' ? (e.drill ? bt('drill') : bt('alert')) : bt('closed')),
    h('button', { class: 'btn sm', type: 'button', onclick: () => open(e.id) }, bt('openBoard'))))) : h('div', { class: 'empty' }, bt('none')), { flush: events.length > 0 });
}
