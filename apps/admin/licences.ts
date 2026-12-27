// Admin > App licences: a mock of selling the workplace as SaaS. Each Functional App, with its Self Apps, needs an active
// licence; without one it is hidden from staff (portal, field app, Employee portal) and its site says it is not licensed.
// Workplace core (portal, Admin, field app, Employee portal, Report an incident, My phone, Profile) is always on.
import { sb, errText } from '../../packages/shared/supabase';
import { ensureMfa } from '../../packages/shared/auth';
import { h, toast, fmtDate } from '../../packages/shared/ui';
import { lang } from '../../packages/shared/i18n';
import { card, field, sheet } from '../../packages/shared/shell';

type Lic = { app: string; plan: string; licence_key: string; seats: number | null; starts_on: string; ends_on: string | null; active: boolean; note: string | null;
  state: 'active' | 'ending' | 'expired' | 'future' | 'off'; seats_used: number; updated_by_name: string | null; updated_at: string };

const T = {
  en: {
    help: 'A mock of selling the workplace as a subscription. Each app below needs an active licence. If a licence was never bought or is turned off, the app and its Self Apps are hidden from staff. If it has expired, they show greyed out and cannot be opened. Either way the app\'s own site says so. Nothing is deleted: turning a licence on again brings everything back. There is no payment here.',
    core: 'Workplace core, always included', coreList: 'Application portal, Admin, Field app, Employee portal, Report an incident, My phone, Profile',
    app: 'App', covers: 'Self Apps it includes', plan: 'Plan', seats: 'Seats', seatsHelp: 'Leave empty for unlimited. Used counts people given access to the app in Admin > Employees > Access.',
    period: 'Period', key: 'Licence key', keyHelp: 'Leave empty to make a new one.', starts: 'Starts', ends: 'Ends', endsHelp: 'Leave empty for no end date.', note: 'Note',
    activate: 'Turn on', renew: 'Change or renew', off: 'Turn off', offWhy: 'Why it is turned off', offQ: 'Turn off {a}? Staff stop seeing it and its Self Apps straight away.',
    saved: 'Saved.', used: 'used', unlimited: 'unlimited', noEnd: 'no end date', changed: 'Last change',
    st_active: 'Active', st_ending: 'Ends within 30 days', st_expired: 'Expired', st_future: 'Starts later', st_off: 'Off',
    p_trial: 'Trial', p_standard: 'Standard', p_enterprise: 'Enterprise', none: '—',
    egrcNote: 'eGRC is its own site: the licence hides its tile on the portal. Core keeps sending eGRC its events either way.',
  },
  th: {
    help: 'จำลองการขายระบบแบบสมัครสมาชิก แต่ละแอปด้านล่างต้องมีไลเซนส์ที่ใช้งานได้ ถ้าไม่เคยซื้อหรือถูกปิด แอปและ Self App ของแอปจะถูกซ่อนจากพนักงาน ถ้าหมดอายุ จะแสดงเป็นสีจางและเปิดไม่ได้ เว็บของแอปจะแจ้งไว้เช่นกัน ข้อมูลไม่ถูกลบ เปิดไลเซนส์อีกครั้งทุกอย่างจะกลับมา ไม่มีการชำระเงินในหน้านี้',
    core: 'ส่วนหลักของระบบ รวมอยู่เสมอ', coreList: 'พอร์ทัลแอปพลิเคชัน ผู้ดูแลระบบ แอปภาคสนาม พอร์ทัลพนักงาน แจ้งเหตุการณ์ โทรศัพท์ของฉัน โปรไฟล์',
    app: 'แอป', covers: 'Self App ที่รวมอยู่', plan: 'แพ็กเกจ', seats: 'จำนวนผู้ใช้', seatsHelp: 'เว้นว่างถ้าไม่จำกัด จำนวนที่ใช้คือผู้ที่ได้รับสิทธิ์แอปนี้ใน ผู้ดูแลระบบ > พนักงาน > สิทธิ์',
    period: 'ระยะเวลา', key: 'รหัสไลเซนส์', keyHelp: 'เว้นว่างเพื่อสร้างรหัสใหม่', starts: 'เริ่ม', ends: 'สิ้นสุด', endsHelp: 'เว้นว่างถ้าไม่มีวันสิ้นสุด', note: 'หมายเหตุ',
    activate: 'เปิด', renew: 'แก้ไขหรือต่ออายุ', off: 'ปิด', offWhy: 'เหตุผลที่ปิด', offQ: 'ปิด {a}? พนักงานจะไม่เห็นแอปนี้และ Self App ของแอปทันที',
    saved: 'บันทึกแล้ว', used: 'ใช้แล้ว', unlimited: 'ไม่จำกัด', noEnd: 'ไม่มีวันสิ้นสุด', changed: 'แก้ไขล่าสุด',
    st_active: 'ใช้งาน', st_ending: 'สิ้นสุดภายใน 30 วัน', st_expired: 'หมดอายุ', st_future: 'เริ่มภายหลัง', st_off: 'ปิด',
    p_trial: 'ทดลองใช้', p_standard: 'มาตรฐาน', p_enterprise: 'องค์กร', none: '—',
    egrcNote: 'eGRC เป็นเว็บแยก ไลเซนส์จะซ่อนไทล์ในพอร์ทัล และระบบหลักยังส่งข้อมูลให้ eGRC ตามปกติ',
  },
} as const;
type K = keyof typeof T.en;
const lx = (k: K) => T[lang][k];
export const lk = (k: string) => (T[lang] as Record<string, string>)[k] ?? k;

// App names and the Self Apps each licence includes.
const APPS: Record<string, { en: string; th: string; self: { en: string; th: string } }> = {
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
const opt = (v: string, label: string, sel = false) => h('option', { value: v, selected: sel || undefined }, label);
const today = () => new Date(Date.now() + 7 * 3600e3).toISOString().slice(0, 10);

/** The tab's body; it loads itself and redraws through again(). */
export function licencesView(root: HTMLElement, again: () => void): Node[] {
  const box = h('div', null, h('div', { class: 'empty' }, h('span', { class: 'spin sm', role: 'status', 'aria-label': '…' })));
  void sb.rpc('admin_licences').then(({ data, error }) => {
    if (error) { box.replaceChildren(h('div', { class: 'banner bad' }, errText(error))); return; }
    const ls = data as Lic[];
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
          h('td', null, h('div', { class: 'row' },
            h('button', { class: 'btn sm', onclick: () => editLicence(root, l, again) }, on ? lx('renew') : lx('activate')),
            l.active ? h('button', { class: 'btn sm ghost d', onclick: () => turnOff(root, l, again) }, lx('off')) : null)));
      })))), { flush: true }));
  });
  return [
    h('div', { class: 'mut sm' }, lx('help')),
    card(lx('core'), h('div', { class: 'sm' }, lx('coreList'))),
    box,
    h('div', { class: 'mut sm' }, lx('egrcNote')),
  ];
}

function editLicence(root: HTMLElement, l: Lic, again: () => void) {
  const plan = h('select', null, ['trial', 'standard', 'enterprise'].map((p) => opt(p, lk('p_' + p), p === l.plan))) as HTMLSelectElement;
  const seats = h('input', { type: 'number', min: '1', value: l.seats ? String(l.seats) : '' }) as HTMLInputElement;
  const starts = h('input', { type: 'date', value: l.state === 'expired' || l.state === 'off' ? today() : l.starts_on }) as HTMLInputElement;
  const nextYear = new Date(Date.now() + 7 * 3600e3 + 365 * 86400e3).toISOString().slice(0, 10);
  const ends = h('input', { type: 'date', value: l.state === 'expired' || l.state === 'off' ? nextYear : (l.ends_on ?? '') }) as HTMLInputElement;
  const key = h('input', { value: l.licence_key }) as HTMLInputElement;
  const note = h('input', { value: l.state === 'off' ? '' : (l.note ?? '') }) as HTMLInputElement;
  const { close } = sheet(`${appName(l.app)} · ${lx('renew')}`, [h('div', { class: 'fg' }, field(lx('plan'), plan), field(lx('seats'), seats, { help: lx('seatsHelp') }),
    field(lx('starts'), starts), field(lx('ends'), ends, { help: lx('endsHelp') }), field(lx('key'), key, { help: lx('keyHelp'), full: true }), field(lx('note'), note, { full: true }))],
    [h('button', { type: 'submit', class: 'btn p' }, lx('activate'))], async () => {
      if (!(await ensureMfa(root, again))) return;
      const { error } = await sb.rpc('admin_licence_save', { p: { app: l.app, plan: plan.value, seats: seats.value || null, starts_on: starts.value || null, ends_on: ends.value || null,
        licence_key: key.value, note: note.value } });
      if (error) { toast(errText(error), 'err'); return; }
      close(); toast(lx('saved')); again();
    });
}

function turnOff(root: HTMLElement, l: Lic, again: () => void) {
  const why = h('textarea', { rows: 2, required: true }) as HTMLTextAreaElement;
  const { close } = sheet(`${appName(l.app)} · ${lx('off')}`, [h('div', { class: 'banner warn' }, lx('offQ').replace('{a}', appName(l.app))), field(lx('offWhy'), why, { full: true })],
    [h('button', { type: 'submit', class: 'btn d' }, lx('off'))], async () => {
      if (!(await ensureMfa(root, again))) return;
      const { error } = await sb.rpc('admin_licence_off', { p_app: l.app, p_note: why.value });
      if (error) { toast(errText(error), 'err'); return; }
      close(); toast(lx('saved')); again();
    });
}

export const licencesTitle = () => (lang === 'th' ? 'ไลเซนส์แอป' : 'App licences');
