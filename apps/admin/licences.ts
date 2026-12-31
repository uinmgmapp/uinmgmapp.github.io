// Admin > App licences (read-only since 2026-12-29: apps are added in Marketplace, uinmgm changes licences in App Backend). Each Functional App, with its Self Apps, needs an active
// licence; without one it is hidden from staff (portal, field app, Employee portal) and its site says it is not licensed.
// Workplace core (portal, Admin, field app, Employee portal, Report an incident, My phone, Profile) is always on.
import { sb, errText } from '../../packages/shared/supabase';
import { h, fmtDate, toast } from '../../packages/shared/ui';
import { ensureMfa } from '../../packages/shared/auth';
import { sheet } from '../../packages/shared/shell';
import { lang } from '../../packages/shared/i18n';
import { card } from '../../packages/shared/shell';

type Lic = { app: string; plan: string; licence_key: string; seats: number | null; starts_on: string; ends_on: string | null; active: boolean; note: string | null;
  state: 'active' | 'ending' | 'expired' | 'future' | 'off'; seats_used: number; updated_by_name: string | null; updated_at: string };

const T = {
  en: {
    help: 'What your company is licensed for. Each app needs an active licence. Without one, the app and its Self Apps are hidden from staff. When it expires, they show greyed out and can\'t be opened. Nothing is deleted, and everything comes back once the licence is on again. To add an app, start a free trial or ask to buy it in Marketplace. uinmgm changes plans, seats and end dates.',
    toMarket: 'Open Marketplace', empty: 'No apps added yet. Start a free trial or ask to buy one in Marketplace.',
    core: 'Workplace core, always included', coreList: 'Application portal, Admin, Field app, Employee portal, Report an incident, My phone, Profile',
    app: 'App', covers: 'Self Apps it includes', plan: 'Plan', seats: 'Seats', seatsHelp: 'Leave empty for unlimited. Used counts people given access to the app in Admin > Employees > Access.',
    period: 'Period', key: 'Licence key', keyHelp: 'Leave empty to make a new one.', starts: 'Starts', ends: 'Ends', endsHelp: 'Leave empty for no end date.', note: 'Note',
    activate: 'Turn on', renew: 'Change or renew', off: 'Turn off', offWhy: 'Why it is turned off', offQ: 'Turn off {a}? Staff stop seeing it and its Self Apps straight away.',
    saved: 'Saved.', used: 'used', unlimited: 'unlimited', noEnd: 'no end date', changed: 'Last change',
    st_active: 'Active', st_ending: 'Ends within 30 days', st_expired: 'Expired', st_future: 'Starts later', st_off: 'Off',
    p_free: 'Free', p_trial: 'Trial', p_standard: 'Standard', p_enterprise: 'Enterprise', none: '—',
    manage: 'Manage plan', current: 'Current plan', toFree: 'Switch to Free', toFreeQ: 'Switch {a} to the Free plan? It takes up to {n} people and leaves out: {f}. Your data stays.', toFreeDone: 'Switched to Free.',
    askBuy: 'Ask to buy Standard or Enterprise', pending: 'A buy request is waiting', fFree: 'Up to {n} people.', fWithout: 'Without', fAll: 'Every feature, no limit on people.',
    fTrial: 'Standard features for 30 days, once per app.', fEnt: 'The same features as Standard for now, with a higher price.', fNothingOff: 'Every feature.',
    egrcNote: 'eGRC is its own site: the licence hides its tile on the portal. Core keeps sending eGRC its events either way.',
  },
  th: {
    help: 'ไลเซนส์ที่บริษัทของคุณมี แต่ละแอปต้องมีไลเซนส์ที่ใช้งานได้ ถ้าไม่มี แอปและ Self App ของแอปจะถูกซ่อนจากพนักงาน ถ้าหมดอายุ จะแสดงเป็นสีจางและเปิดไม่ได้ ข้อมูลไม่ถูกลบ และจะกลับมาเมื่อไลเซนส์ใช้งานได้อีกครั้ง เพิ่มแอปได้โดยทดลองใช้ฟรีหรือขอซื้อในมาร์เก็ตเพลส uinmgm เป็นผู้เปลี่ยนแพ็กเกจ จำนวนผู้ใช้ และวันสิ้นสุด',
    toMarket: 'เปิดมาร์เก็ตเพลส', empty: 'ยังไม่ได้เพิ่มแอป ทดลองใช้ฟรีหรือขอซื้อได้ในมาร์เก็ตเพลส',
    core: 'ส่วนหลักของระบบ รวมอยู่เสมอ', coreList: 'พอร์ทัลแอปพลิเคชัน ผู้ดูแลระบบ แอปภาคสนาม พอร์ทัลพนักงาน แจ้งเหตุการณ์ โทรศัพท์ของฉัน โปรไฟล์',
    app: 'แอป', covers: 'Self App ที่รวมอยู่', plan: 'แพ็กเกจ', seats: 'จำนวนผู้ใช้', seatsHelp: 'เว้นว่างถ้าไม่จำกัด จำนวนที่ใช้คือผู้ที่ได้รับสิทธิ์แอปนี้ใน ผู้ดูแลระบบ > พนักงาน > สิทธิ์',
    period: 'ระยะเวลา', key: 'รหัสไลเซนส์', keyHelp: 'เว้นว่างเพื่อสร้างรหัสใหม่', starts: 'เริ่ม', ends: 'สิ้นสุด', endsHelp: 'เว้นว่างถ้าไม่มีวันสิ้นสุด', note: 'หมายเหตุ',
    activate: 'เปิด', renew: 'แก้ไขหรือต่ออายุ', off: 'ปิด', offWhy: 'เหตุผลที่ปิด', offQ: 'ปิด {a}? พนักงานจะไม่เห็นแอปนี้และ Self App ของแอปทันที',
    saved: 'บันทึกแล้ว', used: 'ใช้แล้ว', unlimited: 'ไม่จำกัด', noEnd: 'ไม่มีวันสิ้นสุด', changed: 'แก้ไขล่าสุด',
    st_active: 'ใช้งาน', st_ending: 'สิ้นสุดภายใน 30 วัน', st_expired: 'หมดอายุ', st_future: 'เริ่มภายหลัง', st_off: 'ปิด',
    p_free: 'ฟรี', p_trial: 'ทดลองใช้', p_standard: 'มาตรฐาน', p_enterprise: 'องค์กร', none: '—',
    manage: 'จัดการแพ็กเกจ', current: 'แพ็กเกจปัจจุบัน', toFree: 'เปลี่ยนเป็นฟรี', toFreeQ: 'เปลี่ยน {a} เป็นแพ็กเกจฟรี? ใช้ได้ไม่เกิน {n} คน และไม่มี: {f} ข้อมูลยังอยู่ครบ', toFreeDone: 'เปลี่ยนเป็นฟรีแล้ว',
    askBuy: 'ขอซื้อแพ็กเกจมาตรฐานหรือองค์กร', pending: 'มีคำขอซื้อรออยู่', fFree: 'ใช้ได้ไม่เกิน {n} คน', fWithout: 'ไม่มี', fAll: 'ทุกฟีเจอร์ ไม่จำกัดจำนวนคน',
    fTrial: 'ฟีเจอร์ของแพ็กเกจมาตรฐาน 30 วัน ได้ครั้งเดียวต่อแอป', fEnt: 'ตอนนี้ฟีเจอร์เท่ากับมาตรฐาน ราคาสูงกว่า', fNothingOff: 'ทุกฟีเจอร์',
    egrcNote: 'eGRC เป็นเว็บแยก ไลเซนส์จะซ่อนไทล์ในพอร์ทัล และระบบหลักยังส่งข้อมูลให้ eGRC ตามปกติ',
  },
} as const;
type K = keyof typeof T.en;
const lx = (k: K) => T[lang][k];
export const lk = (k: string) => (T[lang] as Record<string, string>)[k] ?? k;

// App names and the Self Apps each licence includes.
export const APPS: Record<string, { en: string; th: string; self: { en: string; th: string } }> = {
  egrc: { en: 'eGRC', th: 'eGRC', self: { en: '—', th: '—' } },
  hr: { en: 'HR', th: 'บุคคล', self: { en: 'Leave, Time attendance, My profile', th: 'การลา การลงเวลา ข้อมูลของฉัน' } },
  facility: { en: 'Facility', th: 'อาคารสถานที่', self: { en: 'Supplies, Visitors, field app Work (jobs, patrols, reports)', th: 'ขอเบิกวัสดุ ผู้มาติดต่อ งานในแอปภาคสนาม (งานซ่อม ตรวจตรา รายงาน)' } },
  assets: { en: 'Assets', th: 'ทรัพย์สิน', self: { en: 'My assets', th: 'ทรัพย์สินของฉัน' } },
  it: { en: 'IT', th: 'ไอที', self: { en: 'IT access', th: 'ขอสิทธิ์ไอที' } },
  training: { en: 'Training', th: 'ฝึกอบรม', self: { en: 'My training, Learning center', th: 'การอบรมของฉัน ศูนย์การเรียนรู้' } },
  procurement: { en: 'Procurement', th: 'จัดซื้อ', self: { en: 'Purchase request', th: 'ขอซื้อ' } },
  suppliers: { en: 'Suppliers', th: 'ผู้ขาย', self: { en: '—', th: '—' } },
  bizdev: { en: 'Business development', th: 'พัฒนาธุรกิจ', self: { en: '—', th: '—' } },
  projects: { en: 'Project management', th: 'บริหารโครงการ', self: { en: '—', th: '—' } },
  documents: { en: 'Document Center', th: 'ศูนย์เอกสาร', self: { en: 'Documents (library)', th: 'เอกสาร (ห้องสมุด)' } },
  counter: { en: 'Counter Service (business app, coming soon)', th: 'บริการเคาน์เตอร์ (แอปธุรกิจ เร็วๆ นี้)', self: { en: '—', th: '—' } },
  mailroom: { en: 'Mailroom Service (business app, coming soon)', th: 'บริการห้องรับส่งเอกสาร (แอปธุรกิจ เร็วๆ นี้)', self: { en: '—', th: '—' } },
  delivery: { en: 'Delivery Service (business app, coming soon)', th: 'บริการจัดส่ง (แอปธุรกิจ เร็วๆ นี้)', self: { en: '—', th: '—' } },
};
export const appName = (a: string) => (lang === 'th' ? APPS[a]?.th : APPS[a]?.en) ?? a;
const d = (iso: string | null) => (iso ? fmtDate(iso, lang) : '');

/** The tab's body; it loads itself and redraws through again(). */
export type PlanInfo = { free_seats: number; features: { app: string; feature: string; label: string; label_th: string | null }[] };
export const featuresOff = (pi: PlanInfo, app: string) => pi.features.filter((f) => f.app === app).map((f) => (lang === 'th' && f.label_th) || f.label);

export function licencesView(toMarket?: () => void, root?: HTMLElement, again?: () => void, buy?: (app: string) => void): Node[] {
  const box = h('div', null, h('div', { class: 'empty' }, h('span', { class: 'spin sm', role: 'status', 'aria-label': '…' })));
  void Promise.all([sb.rpc('admin_licences'), sb.rpc('plan_features'), sb.rpc('mk_info')]).then(([{ data, error }, pf, mk]) => {
    const pi = (pf.data ?? { free_seats: 3, features: [] }) as PlanInfo;
    const waiting = new Set(((mk.data as { requests?: { app: string; status: string }[] } | null)?.requests ?? []).filter((r) => r.status === 'pending').map((r) => r.app));
    if (error) { box.replaceChildren(h('div', { class: 'banner bad' }, errText(error))); return; }
    const ls = data as Lic[];
    if (!ls.length) { box.replaceChildren(card(null, h('div', { class: 'empty' }, lx('empty')))); return; }
    box.replaceChildren(card(null, h('div', { class: 'tw' }, h('table', { class: 't' },
      h('thead', null, h('tr', null, h('th', null, lx('app')), h('th', null, lx('covers')), h('th', null, lx('plan')), h('th', null, lx('seats')), h('th', null, lx('period')), h('th', null, ''), h('th', null, ''))),
      h('tbody', null, ls.map((l) => {
        const on = ['active', 'ending'].includes(l.state);
        return h('tr', null,
          h('td', null, h('b', null, appName(l.app)), h('div', { class: 'xs mut' }, l.licence_key)),
          h('td', { class: 'sm' }, lang === 'th' ? APPS[l.app]?.self.th : APPS[l.app]?.self.en),
          h('td', null, lk('p_' + l.plan)),
          h('td', null, `${l.seats_used} ${lx('used')} / ${l.seats ?? lx('unlimited')}`, l.seats && l.seats_used > l.seats ? h('span', { class: 'pill amb' }, '⚠') : null),
          h('td', { class: 'sm' }, `${d(l.starts_on)} – ${l.ends_on ? d(l.ends_on) : lx('noEnd')}`, l.note ? h('div', { class: 'xs mut' }, l.note) : null),
          h('td', null, h('span', { class: `pill ${on ? (l.state === 'ending' ? 'amb' : 'grn') : 'red'}` }, lk('st_' + l.state))),
          h('td', null, root && again ? h('button', { class: 'btn sm', type: 'button', onclick: () => managePlan(root, l, pi, waiting.has(l.app), again, buy) }, lx('manage')) : null));
      })))), { flush: true }));
  });
  return [
    h('div', { class: 'mut sm' }, lx('help'), toMarket ? h('div', { class: 'row' }, h('button', { class: 'btn sm', type: 'button', onclick: toMarket }, lx('toMarket'))) : null),
    card(lx('core'), h('div', { class: 'sm' }, lx('coreList'))),
    box,
    h('div', { class: 'mut sm' }, lx('egrcNote')),
  ];
}

export const licencesTitle = () => (lang === 'th' ? 'ไลเซนส์แอป' : 'App licences');

/** Manage plan (user 12-31): what each plan includes, switch back to Free, or ask to buy a paid plan. */
function managePlan(root: HTMLElement, l: Lic, pi: PlanInfo, waiting: boolean, again: () => void, buy?: (app: string) => void) {
  const off = featuresOff(pi, l.app);
  const n = String(pi.free_seats);
  const line = (plan: string, text: string) => h('li', null, h('div', { class: 'grow' }, h('div', { class: 'b' }, lk('p_' + plan), l.plan === plan ? h('span', { class: 'pill grn' }, ' ', lx('current')) : null),
    h('div', { class: 'xs mut' }, text)));
  const freeText = `${lx('fFree').replace('{n}', n)} ${off.length ? `${lx('fWithout')}: ${off.join(', ')}.` : lx('fNothingOff')}`;
  const { close } = sheet(`${lx('manage')} · ${appName(l.app)}`, [
    h('ul', { class: 'list' }, line('free', freeText), line('trial', lx('fTrial')), line('standard', lx('fAll')), line('enterprise', lx('fEnt'))),
    waiting ? h('div', { class: 'banner info sm' }, lx('pending')) : null,
  ].filter(Boolean) as Node[], [
    l.plan !== 'free' ? h('button', { type: 'button', class: 'btn', onclick: async () => {
      if (!confirm(lx('toFreeQ').replace('{a}', appName(l.app)).replace('{n}', n).replace('{f}', off.join(', ') || '—'))) return;
      if (!(await ensureMfa(root, again))) return;
      const { error } = await sb.rpc('mk_free', { p_app: l.app });
      if (error) { toast(errText(error), 'err'); return; }
      close(); toast(lx('toFreeDone')); again();
    } }, lx('toFree')) : null,
    buy && !waiting && ['free', 'trial'].includes(l.plan) ? h('button', { type: 'button', class: 'btn p', onclick: () => { close(); buy(l.app); } }, lx('askBuy')) : null,
  ].filter(Boolean) as Node[]);
}
