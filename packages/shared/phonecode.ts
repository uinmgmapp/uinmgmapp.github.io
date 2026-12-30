// Field app activation codes given for someone else (Admin when HR is off, or a supervisor from Team).
// The server decides who may give a code and logs every code; this file only shows it.
import QRCode from 'qrcode';
import { sb, errText } from './supabase';
import { h, toast, fmtDateTime } from './ui';
import { lang } from './i18n';
import { sheet } from './shell';
import { ensureMfa } from './auth';

const T = {
  en: {
    codeFor: 'Phone code for', steps: 'On their phone:', s1: 'Scan this with the phone’s camera to open the field app.',
    s2: 'Add it to the Home Screen (iPhone: Share, Add to Home Screen. Android: ⋮, Add to Home screen).',
    s3: 'Sign in with their own email and password.', s4: 'Type this code within 15 minutes:',
    logged: 'This code is logged with your name. It only works when they sign in themselves, and not on a phone that is someone else’s or that you have used.',
    history: 'Phone code history', none: 'No phone codes yet.', by: 'by', used: 'used on', refused: 'Refused', activated: 'Activated', waiting: 'Not used',
    as_self: 'themselves', as_hr: 'HR', as_admin: 'Admin', as_supervisor: 'supervisor',
  },
  th: {
    codeFor: 'รหัสโทรศัพท์สำหรับ', steps: 'บนโทรศัพท์ของเจ้าตัว:', s1: 'สแกนรหัสนี้ด้วยกล้องโทรศัพท์เพื่อเปิดแอปภาคสนาม',
    s2: 'เพิ่มไว้ที่หน้าจอโฮม (iPhone: แชร์ แล้วเพิ่มไปยังหน้าจอโฮม Android: ⋮ แล้วเพิ่มลงในหน้าจอหลัก)',
    s3: 'เข้าสู่ระบบด้วยอีเมลและรหัสผ่านของเจ้าตัวเอง', s4: 'กรอกรหัสนี้ภายใน 15 นาที:',
    logged: 'รหัสนี้ถูกบันทึกพร้อมชื่อของคุณ ใช้ได้เฉพาะเมื่อเจ้าตัวเข้าสู่ระบบเอง และใช้ไม่ได้กับโทรศัพท์ของคนอื่นหรือเครื่องที่คุณเคยใช้',
    history: 'ประวัติรหัสโทรศัพท์', none: 'ยังไม่มีรหัสโทรศัพท์', by: 'โดย', used: 'ใช้กับ', refused: 'ถูกปฏิเสธ', activated: 'เปิดใช้แล้ว', waiting: 'ยังไม่ได้ใช้',
    as_self: 'เจ้าตัว', as_hr: 'ฝ่ายบุคคล', as_admin: 'ผู้ดูแลระบบ', as_supervisor: 'หัวหน้างาน',
  },
};
const px = (k: keyof typeof T.en) => (lang === 'th' ? T.th : T.en)[k];

/** Make a code for someone and show it with the QR code and steps. */
export async function phoneCodeSheet(root: HTMLElement, name: string, empId: string, again: () => void) {
  if (!(await ensureMfa(root, again))) return;
  const { data, error } = await sb.rpc('activation_code_new', { p_employee: empId });
  if (error) { toast(errText(error), 'err'); return; }
  const code = (data as { code: string }).code;
  const url = location.origin + '/field/';
  const qr = h('div', { class: 'qrbox' });
  qr.innerHTML = await QRCode.toString(url, { type: 'svg', margin: 1, errorCorrectionLevel: 'M' });
  sheet(`${px('codeFor')} ${name}`, [
    h('div', { class: 'b' }, px('steps')),
    h('ol', { class: 'steps' }, h('li', null, px('s1'), qr, h('div', { class: 'xs mut mono' }, url)), h('li', null, px('s2')), h('li', null, px('s3')),
      h('li', null, px('s4'), h('div', { class: 'code6' }, code))),
    h('p', { class: 'xs mut' }, px('logged')),
  ], []);
}

type Log = { issued_at: string; issued_as: string; issued_by: string | null; used_at: string | null; device: string | null; outcome: string | null; note: string | null };

/** Every code given for this person: who gave it, when, and which phone used it. */
export async function phoneLogSheet(name: string, empId: string) {
  const { data, error } = await sb.rpc('phone_code_log', { p_employee: empId });
  if (error) { toast(errText(error), 'err'); return; }
  const list = (data ?? []) as Log[];
  sheet(`${px('history')} · ${name}`, [list.length ? h('ul', { class: 'list' }, list.map((l) => h('li', null,
    h('div', { class: 'grow' }, h('div', null, `${fmtDateTime(l.issued_at, lang)} · ${px('by')} ${l.issued_by ?? '—'} (${px(('as_' + l.issued_as) as keyof typeof T.en)})`),
      h('div', { class: 'xs mut' }, l.used_at ? `${px('used')} ${l.device ?? '—'} · ${fmtDateTime(l.used_at, lang)}${l.note ? ' · ' + l.note : ''}` : '')),
    h('span', { class: `pill ${l.outcome === 'activated' ? 'grn' : l.outcome === 'refused' ? 'red' : ''}` },
      l.outcome === 'activated' ? px('activated') : l.outcome === 'refused' ? px('refused') : px('waiting'))))) : h('div', { class: 'empty' }, px('none'))], []);
}
