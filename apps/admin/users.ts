// Admin > Users Management and Organisation, modelled on eGRC Administration > Users & access and Organisation > Profile.
// Admin manages platform users (account, sign-in, access to each platform). The employee record stays in HR.
import { sb, errText, owners, keptIn, appName, type OwnerKey } from '../../packages/shared/supabase';
import { h, mount, toast, fmtDateTime, fmtDate } from '../../packages/shared/ui';
import { lang, t } from '../../packages/shared/i18n';
import { card, field, sheet } from '../../packages/shared/shell';
import { confirmItsYou } from '../../packages/shared/auth';
import './users.css';
import { rolesTab as roleBuilder, loadRoles, roleName, type RoleData } from './roles';
import { billingSettingsView } from './billing';
import { phoneCodeSheet, phoneLogSheet } from '../../packages/shared/phonecode';

export type PUser = { id: string; name: string; email: string | null; employee_no: string | null; status: string; left_on: string | null; unit: string | null;
  account: boolean; signed_up: boolean; invited_at: string | null; last_sign_in: string | null; code: boolean; passkeys: number;
  computer_seen: string | null; phone_seen: string | null };
export type Acc = { employee_id: string; platform: string; role: string };

const T = {
  en: {
    users: 'Users Management', org: 'Organisation', tUsers: 'Users', tRoles: 'Roles & rights', tInvite: 'Invite', tReview: 'Access review',
    usersNote: 'Admin manages each person\'s platform account and what they can open. Their employee details (name, unit, position, status) are kept in HR.',
    search: 'Search name, email or employee ID', searchNoHr: 'Search name or email',
    addUser: '+ Add user', addTitle: 'Add a user', fName: 'Full name', fNameTh: 'Full name (Thai, optional)', fEmail: 'Email',
    addHelp: 'They get Workplace first. Give them more access, then send the invite from the Invite tab.', added: 'User added',
    invNone: 'No invitations yet. Add a user, then send them an invite here.', invNoneHr: 'No invitations yet. People added in HR show here until they sign in.',
    invAccepted: 'Accepted', invPending: 'Invited', invNot: 'Not invited yet', invSent: 'Sent', invList: 'Invitations', sendAgain: 'Send again', user: 'User', account: 'Account', access: 'Access', signIn: 'Second step', lastIn: 'Last sign-in',
    aActive: 'Active', aInvited: 'Invited', aNone: 'No account', aLeft: 'Left the company', noAccess: 'No access', editAccess: 'Edit access',
    passkey: 'Passkey', code: 'Code', notSet: 'Not set up', never: 'Never', computer: 'Computer', phone: 'Phone',
    details: 'Employee details', editInHr: 'Edit in HR', accessHelp: 'What their roles give them on each platform. Rights from all their roles add up.', from: 'From', rightsCol: 'Rights', platformCol: 'Platform', allRights: 'All', ofRights: '{0} of {1}', platformRoles: 'Platform roles (built in)', platformRolesHelp: 'One per platform. Untick to take it away.', adminAll: 'Every platform',
    roleSec: 'Roles', ownRole: 'Their roles', ownRoleHelp: 'Tick every role they hold. Each role adds the rights you ticked for it in Roles & rights.', ownRoleNone: 'Make a role in Roles & rights first.',
    sendEmail: 'Send invitation email', copyLink: 'Copy invite link', linkFor: 'Invite link for', copy: 'Copy', copied: 'Copied',
    linkHelp: 'This link lets this one person sign in and choose a password. Send it only to them, in a private chat. It works once and expires after a day.',
    inviteSent: 'Invitation sent.', noSmtp: 'Company email is not set up yet, so the email may not arrive. Copy the invite link instead.',
    inviteNote: 'Pick someone HR has added who has no account yet. They get a link, choose a password and set up the second step, then open the platforms you give them.',
    invitePick: 'Person', inviteNone: 'Everyone in HR already has an account. Add new people in HR first.', addInHr: 'Add a person in HR',
    roleCol: 'Role', gives: 'What it gives', people: 'People',
    reviewNote: 'Check every person who can open a platform: remove access people no longer need, and anyone who has left. Then record the review. eGRC asks for this every quarter.',
    reviewDue: 'Access review is due', reviewLast: 'Last review', reviewNone: 'No access review recorded yet.',
    fLeft: 'Has left but still has access', fIdle: 'No sign-in for 90 days', fNever: 'Never signed in', fAdmin: 'Admin',
    reviewNoteLbl: 'Note', recordReview: 'Record review', reviewDone: 'Access review recorded', history: 'Past reviews',
    reviewedBy: 'By', changes: 'Access changes', toCheck: 'To check',
    oName: 'Organisation name', oLegal: 'Legal name', oReg: 'Registration number', oWeb: 'Website', oAddr: 'Address', oEmail: 'General email', oPhone: 'General phone',
    oLang: 'Language for new users', oLangHelp: 'Each person can change it later.', saveProfile: 'Save profile', profile: 'Profile', saved: 'Saved',
    delOrg: 'Delete organization', delOrgNote: 'Deletes the whole company after 30 days: every person\'s data, uploaded files and logins in Workplace, the platforms and the field app. From the moment you confirm, nobody can use Workplace, and everyone sees a countdown. Until the date, you can ask uinmgm to restore it. After the date it can\'t be undone, and starting again needs a new setup invitation.',
    delOrgBackup: 'Back up your data first. Download the documents, reports and records you need to keep before you confirm. Once the company is deleted, nothing can be recovered from Workplace.',
    delOrgBtn: 'Delete organization…', delOrgType: 'Type the company name to confirm: {n}', delOrgGo: 'Delete in 30 days', delOrgDone: 'The company will be deleted on {d}.',
  },
  th: {
    users: 'จัดการผู้ใช้', org: 'องค์กร', tUsers: 'ผู้ใช้', tRoles: 'บทบาทและสิทธิ์', tInvite: 'เชิญ', tReview: 'ทบทวนสิทธิ์',
    usersNote: 'ผู้ดูแลระบบจัดการบัญชีของแต่ละคนและสิทธิ์ที่เปิดได้ ข้อมูลพนักงาน (ชื่อ หน่วยงาน ตำแหน่ง สถานะ) อยู่ที่ฝ่ายบุคคล',
    search: 'ค้นหาชื่อ อีเมล หรือรหัสพนักงาน', searchNoHr: 'ค้นหาชื่อหรืออีเมล',
    addUser: '+ เพิ่มผู้ใช้', addTitle: 'เพิ่มผู้ใช้', fName: 'ชื่อ-นามสกุล', fNameTh: 'ชื่อ-นามสกุล (ภาษาไทย ไม่บังคับ)', fEmail: 'อีเมล',
    addHelp: 'เขาจะได้ใช้ Workplace ก่อน ให้สิทธิ์เพิ่ม แล้วส่งคำเชิญจากแท็บเชิญ', added: 'เพิ่มผู้ใช้แล้ว',
    invNone: 'ยังไม่มีคำเชิญ เพิ่มผู้ใช้ แล้วส่งคำเชิญที่นี่', invNoneHr: 'ยังไม่มีคำเชิญ คนที่ฝ่ายบุคคลเพิ่มจะแสดงที่นี่จนกว่าจะเข้าระบบ',
    invAccepted: 'ตอบรับแล้ว', invPending: 'เชิญแล้ว', invNot: 'ยังไม่ได้เชิญ', invSent: 'ส่งเมื่อ', invList: 'คำเชิญ', sendAgain: 'ส่งอีกครั้ง', user: 'ผู้ใช้', account: 'บัญชี', access: 'สิทธิ์', signIn: 'ยืนยันขั้นที่สอง', lastIn: 'เข้าระบบล่าสุด',
    aActive: 'ใช้งาน', aInvited: 'เชิญแล้ว', aNone: 'ยังไม่มีบัญชี', aLeft: 'ลาออกแล้ว', noAccess: 'ไม่มีสิทธิ์', editAccess: 'แก้ไขสิทธิ์',
    passkey: 'พาสคีย์', code: 'รหัส', notSet: 'ยังไม่ได้ตั้งค่า', never: 'ไม่เคย', computer: 'คอมพิวเตอร์', phone: 'โทรศัพท์',
    details: 'ข้อมูลพนักงาน', editInHr: 'แก้ไขที่ฝ่ายบุคคล', accessHelp: 'สิ่งที่บทบาทของเขาให้ในแต่ละแพลตฟอร์ม สิทธิ์จากทุกบทบาทรวมกัน', from: 'ได้จาก', rightsCol: 'สิทธิ์', platformCol: 'แพลตฟอร์ม', allRights: 'ทั้งหมด', ofRights: '{0} จาก {1}', platformRoles: 'บทบาทของแพลตฟอร์ม (ในระบบ)', platformRolesHelp: 'แพลตฟอร์มละหนึ่งบทบาท เอาติ๊กออกเพื่อยกเลิก', adminAll: 'ทุกแพลตฟอร์ม',
    roleSec: 'บทบาท', ownRole: 'บทบาทของเขา', ownRoleHelp: 'ติ๊กทุกบทบาทที่เขามี แต่ละบทบาทเพิ่มสิทธิ์ตามที่ติ๊กไว้ในบทบาทและสิทธิ์', ownRoleNone: 'สร้างบทบาทในบทบาทและสิทธิ์ก่อน',
    sendEmail: 'ส่งอีเมลเชิญ', copyLink: 'คัดลอกลิงก์เชิญ', linkFor: 'ลิงก์เชิญสำหรับ', copy: 'คัดลอก', copied: 'คัดลอกแล้ว',
    linkHelp: 'ลิงก์นี้ให้คนนี้คนเดียวเข้าระบบและตั้งรหัสผ่าน ส่งให้เขาเท่านั้นทางแชทส่วนตัว ใช้ได้ครั้งเดียวและหมดอายุใน 1 วัน',
    inviteSent: 'ส่งคำเชิญแล้ว', noSmtp: 'ยังไม่ได้ตั้งค่าอีเมลบริษัท อีเมลอาจไม่ถึง ให้คัดลอกลิงก์เชิญแทน',
    inviteNote: 'เลือกคนที่ฝ่ายบุคคลเพิ่มไว้และยังไม่มีบัญชี เขาจะได้ลิงก์ ตั้งรหัสผ่าน และตั้งค่าขั้นที่สอง แล้วเปิดแพลตฟอร์มที่คุณให้สิทธิ์ได้',
    invitePick: 'บุคคล', inviteNone: 'ทุกคนในฝ่ายบุคคลมีบัญชีแล้ว เพิ่มคนใหม่ที่ฝ่ายบุคคลก่อน', addInHr: 'เพิ่มบุคคลที่ฝ่ายบุคคล',
    roleCol: 'บทบาท', gives: 'สิ่งที่ได้', people: 'คน',
    reviewNote: 'ตรวจทุกคนที่เปิดแพลตฟอร์มได้ ถอนสิทธิ์ที่ไม่จำเป็นและของคนที่ลาออกแล้ว แล้วบันทึกการทบทวน eGRC กำหนดให้ทำทุกไตรมาส',
    reviewDue: 'ถึงกำหนดทบทวนสิทธิ์', reviewLast: 'ทบทวนล่าสุด', reviewNone: 'ยังไม่มีการบันทึกการทบทวนสิทธิ์',
    fLeft: 'ลาออกแล้วแต่ยังมีสิทธิ์', fIdle: 'ไม่ได้เข้าระบบ 90 วัน', fNever: 'ยังไม่เคยเข้าระบบ', fAdmin: 'ผู้ดูแลระบบ',
    reviewNoteLbl: 'หมายเหตุ', recordReview: 'บันทึกการทบทวน', reviewDone: 'บันทึกการทบทวนสิทธิ์แล้ว', history: 'การทบทวนที่ผ่านมา',
    reviewedBy: 'โดย', changes: 'การเปลี่ยนสิทธิ์', toCheck: 'ต้องตรวจ',
    oName: 'ชื่อองค์กร', oLegal: 'ชื่อตามกฎหมาย', oReg: 'เลขทะเบียนนิติบุคคล', oWeb: 'เว็บไซต์', oAddr: 'ที่อยู่', oEmail: 'อีเมลกลาง', oPhone: 'โทรศัพท์กลาง',
    oLang: 'ภาษาสำหรับผู้ใช้ใหม่', oLangHelp: 'แต่ละคนเปลี่ยนเองได้ภายหลัง', saveProfile: 'บันทึกข้อมูล', profile: 'ข้อมูลองค์กร', saved: 'บันทึกแล้ว',
    delOrg: 'ลบองค์กร', delOrgNote: 'ลบข้อมูลทั้งบริษัทหลังจาก 30 วัน ได้แก่ ข้อมูลของทุกคน ไฟล์ที่อัปโหลด และบัญชีเข้าใช้ใน Workplace แพลตฟอร์มต่าง ๆ และแอปภาคสนาม ทันทีที่ยืนยัน จะไม่มีใครใช้ Workplace ได้ และทุกคนจะเห็นการนับถอยหลัง ก่อนถึงวันนั้นคุณขอให้ uinmgm เปิดใช้งานคืนได้ หลังจากวันนั้นจะย้อนกลับไม่ได้ และการเริ่มใหม่ต้องใช้คำเชิญตั้งค่าใหม่',
    delOrgBackup: 'สำรองข้อมูลก่อน ดาวน์โหลดเอกสาร รายงาน และข้อมูลที่ต้องเก็บไว้ก่อนยืนยัน เมื่อลบบริษัทแล้วจะกู้คืนจาก Workplace ไม่ได้',
    delOrgBtn: 'ลบองค์กร…', delOrgType: 'พิมพ์ชื่อบริษัทเพื่อยืนยัน: {n}', delOrgGo: 'ลบใน 30 วัน', delOrgDone: 'บริษัทจะถูกลบในวันที่ {d}',
  },
};
export const ux = (k: keyof typeof T.en) => T[lang][k];

// Platforms, their roles and what each role gives, in the order people see them.
export const PLATFORMS: { key: string; label: [string, string]; roles: [string, string, string][] }[] = [
  { key: 'portal', label: ['Workplace', 'Workplace'], roles: [['member', 'Opens Workplace and the Self apps', 'เปิด Workplace และแอปส่วนตัว'], ['grc', 'Also sees eGRC links and GRC tasks', 'เห็นลิงก์ eGRC และงาน GRC เพิ่ม']] },
  { key: 'field', label: ['Field app', 'แอปภาคสนาม'], roles: [['technician', 'Works jobs, patrols and reports on a phone', 'ทำงาน ตรวจตรา และรายงานบนโทรศัพท์'], ['supervisor', 'Also assigns and checks jobs', 'มอบหมายและตรวจงานได้เพิ่ม']] },
  { key: 'admin', label: ['Admin', 'ผู้ดูแลระบบ'], roles: [['admin', 'Every platform, users, devices, licences and settings', 'ทุกแพลตฟอร์ม ผู้ใช้ อุปกรณ์ ใบอนุญาต และการตั้งค่า']] },
  { key: 'hr', label: ['HR', 'ฝ่ายบุคคล'], roles: [['member', 'People, units, sites, leave, attendance, points and the call tree', 'พนักงาน หน่วยงาน สถานที่ การลา การลงเวลา คะแนน และผังการติดต่อ']] },
  { key: 'documents', label: ['Document Center', 'ศูนย์เอกสาร'], roles: [['admin', 'Settings, templates and every document', 'การตั้งค่า แม่แบบ และเอกสารทั้งหมด'], ['member', 'Drafts and reviews documents for their unit', 'ร่างและทบทวนเอกสารของหน่วยงาน']] },
  { key: 'assets', label: ['Assets', 'ทรัพย์สิน'], roles: [['admin', 'Every asset group, asset teams and settings', 'ทุกกลุ่มทรัพย์สิน ทีม และการตั้งค่า']] },
  { key: 'it', label: ['IT', 'ไอที'], roles: [['member', 'Access requests, access reviews, leavers and the change log', 'คำขอสิทธิ์ การทบทวนสิทธิ์ ผู้ลาออก และบันทึกการเปลี่ยนแปลง']] },
  { key: 'facility', label: ['Facility', 'อาคารสถานที่'], roles: [['member', 'Equipment, PM plans, jobs, visitors, keys, patrols, stock and archive', 'อุปกรณ์ แผนบำรุงรักษา งาน ผู้มาติดต่อ กุญแจ การตรวจตรา สต็อก และคลังเอกสาร']] },
  { key: 'bizdev', label: ['Business Development', 'พัฒนาธุรกิจ'], roles: [['sales', 'Own leads and quotations', 'ลูกค้าเป้าหมายและใบเสนอราคาของตนเอง'], ['implementation', 'Handover and contracts to deliver', 'งานส่งมอบและสัญญาที่ต้องดำเนินการ'], ['salesadmin', 'Catalog, defaults and every quotation', 'แคตตาล็อก ค่าเริ่มต้น และใบเสนอราคาทั้งหมด'], ['head', 'Approves quotations and sees the team', 'อนุมัติใบเสนอราคาและเห็นทั้งทีม']] },
  { key: 'training', label: ['Training', 'ฝึกอบรม'], roles: [['admin', 'Courses, licences and results', 'หลักสูตร ใบอนุญาต และผลการอบรม'], ['trainer', 'Runs classes and records results', 'จัดอบรมและบันทึกผล']] },
  { key: 'projects', label: ['Project Management', 'บริหารโครงการ'], roles: [['admin', 'Settings and every project', 'การตั้งค่าและทุกโครงการ'], ['salesadmin', 'Starts project requests', 'เริ่มคำขอโครงการ'], ['member', 'Reviews requests for their department', 'ทบทวนคำขอของแผนก']] },
  { key: 'procurement', label: ['Procurement', 'จัดซื้อ'], roles: [['admin', 'Settings and every request and order', 'การตั้งค่าและทุกคำขอและใบสั่งซื้อ'], ['accounting', 'Works requests into purchase orders', 'ทำคำขอเป็นใบสั่งซื้อ'], ['viewer', 'Reads requests and orders', 'อ่านคำขอและใบสั่งซื้อ']] },
  { key: 'suppliers', label: ['Suppliers', 'ผู้ขาย'], roles: [['admin', 'Settings and every supplier', 'การตั้งค่าและผู้ขายทั้งหมด'], ['manager', 'Adds and updates suppliers', 'เพิ่มและแก้ไขผู้ขาย'], ['viewer', 'Reads suppliers', 'อ่านข้อมูลผู้ขาย']] },
];
// Apps that are on: Workplace, Admin, the field app when enabled, and the licensed apps. Everything else is hidden here.
let ACTIVE = new Set<string>(['portal', 'admin']);
export const isActive = (k: string) => ACTIVE.has(k);
const hrOn = () => ACTIVE.has('hr');
const pName = (k: string) => { const p = PLATFORMS.find((x) => x.key === k); return p ? p.label[lang === 'th' ? 1 : 0] : k; };

const opt = (value: string, label: string, selected: boolean) => h('option', { value, selected: selected || undefined }, label);
const DAY = 864e5;

export function accountState(u: PUser): { label: string; cls: string } {
  if (u.status === 'left') return { label: ux('aLeft'), cls: 'red' };
  if (u.account && u.signed_up) return { label: ux('aActive'), cls: 'grn' };
  if (u.account || u.invited_at) return { label: ux('aInvited'), cls: 'amb' };
  return { label: ux('aNone'), cls: '' };
}
const accPills = (acc: Acc[], id: string) => {
  const mine = acc.filter((a) => a.employee_id === id && isActive(a.platform));
  return mine.length ? mine.map((a) => h('span', { class: 'pill acc' }, `${pName(a.platform)} · ${a.role}`)) : [h('span', { class: 'faint xs' }, ux('noAccess'))];
};
const stepText = (u: PUser) => [u.passkeys ? `${ux('passkey')}${u.passkeys > 1 ? ' ×' + u.passkeys : ''}` : '', u.code ? ux('code') : ''].filter(Boolean).join(' · ') || ux('notSet');

// ---------- users ----------
let roles: RoleData | null = null;
const ownRolesOf = (id: string) => (roles?.assigned[id] ?? []).map((rid) => roles?.roles.find((r) => r.id === rid)).filter(Boolean) as RoleData['roles'];
export type Ctx = { root: HTMLElement; acc: Acc[]; active: string[]; reload: () => Promise<void>; render: () => void; onChange: () => void };
let openAfter: string | null = null;   // a user just added: open their access sheet once the list is back

export function usersView(ctx: Ctx, sub: string, setSub: (s: string) => void): Node {
  ACTIVE = new Set(['portal', 'admin', ...ctx.active]);
  const box = h('div', null, h('div', { class: 'empty' }, h('span', { class: 'spin sm', role: 'status', 'aria-label': '…' })));
  const tabs: [string, string][] = [['users', ux('tUsers')], ['roles', ux('tRoles')], ['invite', ux('tInvite')], ['review', ux('tReview')]];
  const chips = h('div', { class: 'ptabs' }, tabs.map(([k, l]) => h('button', { type: 'button', class: sub === k ? 'on' : '', onclick: () => setSub(k) }, l)));
  void Promise.all([sb.rpc('admin_users'), sub === 'review' ? sb.rpc('admin_access_reviews') : Promise.resolve({ data: [], error: null }), loadRoles()]).then(([r, rv, rd]) => {
    if (r.error || rv.error) { mount(box, h('div', { class: 'banner bad' }, errText(r.error ?? rv.error))); return; }
    const users = r.data as PUser[];
    roles = rd;
    mount(box, sub === 'roles' ? (rd ? roleBuilder(rd, () => ctx.render(), ctx.acc.filter((a) => a.platform === 'admin').length) : []) : sub === 'invite' ? inviteTab(ctx, users) : sub === 'review' ? reviewTab(ctx, users, rv.data as Review[]) : usersTab(ctx, users));
  });
  return h('div', null, chips, box);
}

function usersTab(ctx: Ctx, users: PUser[]): Node[] {
  const q = h('input', { class: 'inp', type: 'search', placeholder: hrOn() ? ux('search') : ux('searchNoHr') }) as HTMLInputElement;
  const body = h('tbody');
  const shown = users.filter((u) => u.account || u.invited_at || ctx.acc.some((a) => a.employee_id === u.id) || u.status !== 'left');
  const draw = () => {
    const s = q.value.trim().toLowerCase();
    body.replaceChildren(...shown.filter((u) => !s || [u.name, u.email ?? '', u.employee_no ?? ''].some((x) => x.toLowerCase().includes(s))).map((u) => {
      const st = accountState(u);
      return h('tr', { class: 'r', onclick: () => editAccess(ctx, u) },
        h('td', null, h('div', { class: 'b' }, u.name), h('div', { class: 'xs mut' }, [u.email, hrOn() ? u.employee_no : null].filter(Boolean).join(' · '))),
        h('td', null, h('span', { class: `pill ${st.cls}` }, st.label)),
        h('td', { class: 'wrapcell' }, h('div', { class: 'row' }, ownRolesOf(u.id).map((r) => h('span', { class: 'pill grn' }, roleName(r))), accPills(ctx.acc, u.id))),
        h('td', { class: 'sm' }, u.account ? stepText(u) : ''),
        h('td', { class: 'sm' }, u.last_sign_in ? fmtDateTime(u.last_sign_in, lang) : h('span', { class: 'faint' }, ux('never'))),
        h('td', null, h('div', { class: 'row' },
          h('button', { class: 'btn sm', onclick: (e: Event) => { e.stopPropagation(); editAccess(ctx, u); } }, ux('editAccess')),
          // First field app phone when the HR app is off (with HR on, HR gives it); the server checks and logs
          u.account && u.status !== 'left' && isActive('field') ? h('button', { class: 'btn sm', title: lang === 'th' ? 'ออกรหัสเปิดใช้แอปภาคสนาม' : 'Field app activation code',
            onclick: (e: Event) => { e.stopPropagation(); void phoneCodeSheet(ctx.root, u.name, u.id, ctx.render); } }, lang === 'th' ? 'รหัสโทรศัพท์' : 'Phone code') : null,
          u.account && isActive('field') ? h('button', { class: 'btn sm ghost', onclick: (e: Event) => { e.stopPropagation(); void phoneLogSheet(u.name, u.id); } }, lang === 'th' ? 'ประวัติ' : 'History') : null)));
    }));
  };
  q.addEventListener('input', draw); draw();
  if (openAfter) { const u = users.find((x) => x.id === openAfter); openAfter = null; if (u) setTimeout(() => editAccess(ctx, u), 0); }
  const n = (f: (u: PUser) => boolean) => users.filter(f).length;
  return [
    h('div', { class: 'kpis' },
      h('div', { class: 'kpi grn' }, h('div', { class: 'v' }, n((u) => u.account && u.signed_up && u.status !== 'left')), h('div', { class: 'l' }, ux('aActive'))),
      h('div', { class: 'kpi amb' }, h('div', { class: 'v' }, n((u) => accountState(u).cls === 'amb')), h('div', { class: 'l' }, ux('aInvited'))),
      h('div', { class: 'kpi' }, h('div', { class: 'v' }, n((u) => !u.account && u.status !== 'left')), h('div', { class: 'l' }, ux('aNone')))),
    h('div', { class: 'ubar row' }, q, h('span', { class: 'grow' }),
      // 2026-12-30 user: Admin adds users until the HR app is on; then people are added in HR
      hrOn() ? null : h('button', { class: 'btn p', onclick: () => addUser(ctx) }, ux('addUser'))),
    card(`${ux('tUsers')} (${shown.length})`, h('div', { class: 'tw' }, h('table', { class: 't' },
      h('thead', null, h('tr', null, h('th', null, ux('user')), h('th', null, ux('account')), h('th', null, ux('access')), h('th', null, ux('signIn')), h('th', null, ux('lastIn')), h('th', null, ''))),
      body)), { flush: true }),
  ];
}

const fmt = (k: keyof typeof T.en, ...a: (string | number)[]) => ux(k).replace(/\{(\d)\}/g, (_, i) => String(a[+i]));

/** While HR is off, Admin keeps each person's position, department and supervisor (used for approvals and phone codes). */
function detailsBox(u: PUser): Node {
  const th = lang === 'th';
  const box = h('div', null, h('div', { class: 'dsec' }, th ? 'ตำแหน่ง หน่วยงาน และหัวหน้างาน' : 'Position, department and supervisor'), h('span', { class: 'spin sm' }));
  type D = { position: string | null; supervisor_id: string | null; unit_id: string | null; people: { id: string; name: string }[]; units: { id: string; code: string; name: string }[] };
  void sb.rpc('admin_user_details', { p_employee: u.id }).then(({ data, error }) => {
    if (error || !data) { box.lastChild?.remove(); return; }
    const d = data as D;
    const pos = h('input', { value: d.position ?? '' }) as HTMLInputElement;
    const unit = h('select', null, opt('', '—', !d.unit_id), d.units.map((x) => opt(x.id, `${x.code} · ${x.name}`, x.id === d.unit_id))) as HTMLSelectElement;
    const sup = h('select', null, opt('', '—', !d.supervisor_id), d.people.map((x) => opt(x.id, x.name, x.id === d.supervisor_id))) as HTMLSelectElement;
    box.lastChild?.remove();
    box.append(h('div', { class: 'fg' }, field(th ? 'ตำแหน่ง' : 'Position', pos), field(th ? 'หน่วยงาน' : 'Department', unit), field(th ? 'หัวหน้างาน' : 'Supervisor', sup),
      h('div', { class: 'row', style: 'align-items:end' }, h('button', { type: 'button', class: 'btn sm', onclick: async () => {
        const { error: err } = await sb.rpc('admin_user_details_save', { p_employee: u.id, p: { position: pos.value, unit_id: unit.value, supervisor_id: sup.value } });
        if (err) { toast(errText(err), 'err'); return; }
        toast(ux('saved'));
      } }, th ? 'บันทึกรายละเอียด' : 'Save details'))),
      h('div', { class: 'help' }, th ? 'เมื่อเปิดแอป HR ข้อมูลเหล่านี้จะแก้ไขใน HR' : 'Once the HR app is on, these are kept in HR.'));
  });
  return box;
}

function editAccess(ctx: Ctx, u: PUser) {
  const all = roles?.roles ?? [];
  const own = all.filter((r) => !r.builtin);
  const curOwn = new Set(roles?.assigned[u.id] ?? []);
  const curBuilt: Record<string, string> = {};
  for (const a of ctx.acc.filter((x) => x.employee_id === u.id)) curBuilt[a.platform] = a.role;
  // what is ticked now: own roles, and at most one built-in role per platform
  const ownTick: Record<string, HTMLInputElement> = {};
  const builtTick: Record<string, Record<string, HTMLInputElement>> = {};
  const access = h('tbody');
  const totalOf = (p: string) => (roles?.rights ?? []).filter((r) => r.platform === p && (!r.needs || isActive(r.needs))).length;
  const builtName = (p: string, role: string) => { const r = all.find((x) => x.id === `${p}.${role}`); return r ? roleName(r) : role.charAt(0).toUpperCase() + role.slice(1); };
  const draw = () => {
    const isAdmin = Boolean(builtTick.admin?.admin?.checked);
    access.replaceChildren(...PLATFORMS.filter((p) => p.key !== 'admin' && isActive(p.key)).map((p) => {
      const built = Object.entries(builtTick[p.key] ?? {}).find(([, el]) => el.checked)?.[0];
      const ownHere = own.filter((r) => ownTick[r.id]?.checked && (r.rights?.[p.key]?.length ?? 0) > 0);
      const keys = new Set<string>([...(built ? all.find((x) => x.id === `${p.key}.${built}`)?.rights?.[p.key] ?? [] : []), ...ownHere.flatMap((r) => r.rights[p.key])]);
      const from = [isAdmin ? ux('adminAll') : '', built ? builtName(p.key, built) : '', ...ownHere.map((r) => roleName(r))].filter(Boolean);
      const total = totalOf(p.key);
      const has = isAdmin || built || keys.size > 0;
      return h('tr', { class: has ? '' : 'faint' },
        h('td', null, p.label[lang === 'th' ? 1 : 0]),
        h('td', { class: 'wrapcell' }, has ? h('div', { class: 'row' }, from.map((f) => h('span', { class: 'pill acc' }, f))) : ux('noAccess')),
        h('td', { class: 'sm' }, isAdmin ? ux('allRights') : !has ? '—' : total ? fmt('ofRights', keys.size, total) : '—'));
    }));
  };
  for (const r of own) ownTick[r.id] = h('input', { type: 'checkbox', checked: curOwn.has(r.id) || undefined, onchange: draw }) as HTMLInputElement;
  for (const p of PLATFORMS) {
    builtTick[p.key] = {};
    const names = [...p.roles.map(([r]) => r), ...(curBuilt[p.key] && !p.roles.some(([r]) => r === curBuilt[p.key]) ? [curBuilt[p.key]] : [])];
    for (const r of names) {
      const el = h('input', { type: 'checkbox', checked: curBuilt[p.key] === r || undefined }) as HTMLInputElement;
      el.addEventListener('change', () => { if (el.checked) for (const [k, o] of Object.entries(builtTick[p.key])) if (k !== r) o.checked = false; draw(); });
      builtTick[p.key][r] = el;
    }
  }
  const tickLine = (el: HTMLInputElement, label: string, note?: string) => h('label', { class: 'fl chkline' }, el, h('span', null, label, note ? h('div', { class: 'xs mut' }, note) : null));
  const builtBox = h('details', { class: 'pdet', open: Object.keys(curBuilt).length ? true : undefined },
    h('summary', null, ux('platformRoles')), h('div', { class: 'mut xs' }, ux('platformRolesHelp')),
    h('div', { class: 'rgroups' }, PLATFORMS.filter((p) => isActive(p.key)).map((p) => h('div', { class: 'rgroup' }, h('div', { class: 'dsec' }, p.label[lang === 'th' ? 1 : 0]),
      Object.entries(builtTick[p.key]).map(([r, el]) => tickLine(el, builtName(p.key, r), (p.roles.find(([k]) => k === r) ?? [])[lang === 'th' ? 2 : 1]))))));
  draw();
  const st = accountState(u);
  const dl = (k: string, v: Node | string) => [h('dt', null, k), h('dd', null, v)];
  const { close } = sheet(`${ux('editAccess')} · ${u.name}`, [
    ...(hrOn() ? [h('div', { class: 'dsec row' }, h('span', { class: 'grow' }, ux('details')), h('a', { class: 'btn sm', href: '../hr/#people' }, ux('editInHr')))] : []),
    h('dl', { class: 'dl' },
      dl(t('email'), u.email ?? '—'), hrOn() ? dl(t('empNo'), u.employee_no ?? '—') : [], hrOn() ? dl(t('unit'), u.unit ?? '—') : [],
      dl(ux('account'), h('span', { class: `pill ${st.cls}` }, st.label)),
      u.account ? dl(ux('signIn'), stepText(u)) : [],
      u.account ? dl(ux('lastIn'), u.last_sign_in ? fmtDateTime(u.last_sign_in, lang) : ux('never')) : [],
      u.computer_seen || u.phone_seen ? dl(t('devices'), [u.computer_seen ? `${ux('computer')} ${fmtDateTime(u.computer_seen, lang)}` : '', u.phone_seen ? `${ux('phone')} ${fmtDateTime(u.phone_seen, lang)}` : ''].filter(Boolean).join(' · ')) : []),
    ...(hrOn() ? [] : [detailsBox(u)]),
    h('div', { class: 'dsec' }, ux('roleSec')),
    h('div', { class: 'fl full' }, h('label', null, ux('ownRole')),
      own.length ? h('div', { class: 'rgroups' }, own.map((r) => tickLine(ownTick[r.id], roleName(r), r.description ?? undefined))) : null,
      h('div', { class: 'help' }, own.length ? ux('ownRoleHelp') : ux('ownRoleNone'))),
    builtBox,
    h('div', { class: 'dsec' }, ux('access')),
    h('div', { class: 'mut sm' }, ux('accessHelp')),
    h('div', { class: 'tw' }, h('table', { class: 't atab' },
      h('thead', null, h('tr', null, h('th', null, ux('platformCol')), h('th', null, ux('from')), h('th', null, ux('rightsCol')))), access)),
  ], [
    u.email && !u.signed_up && u.status !== 'left' ? h('button', { type: 'button', class: 'btn', onclick: () => inviteLink(u) }, ux('copyLink')) : null,
    h('button', { type: 'submit', class: 'btn p' }, t('save')),
  ] as Node[], async () => {
    let changed = 0;
    const want = own.filter((r) => ownTick[r.id].checked).map((r) => r.id).sort();
    if (want.join() !== [...curOwn].sort().join()) {
      const { error } = await sb.rpc('admin_user_roles_set', { p_employee: u.id, p_roles: want });
      if (error) { toast(errText(error), 'err'); return; }
      changed++;
    }
    for (const p of PLATFORMS) {
      const cur = curBuilt[p.key] ?? '';
      const now = Object.entries(builtTick[p.key]).find(([, el]) => el.checked)?.[0] ?? '';
      if (now === cur) continue;
      const { error } = await sb.rpc('admin_set_access', { p_employee: u.id, p_platform: p.key, p_role: now || null });
      if (error) { toast(errText(error), 'err'); return; }
      changed++;
    }
    if (changed) ctx.onChange();
    toast(ux('saved')); close();
    await ctx.reload(); ctx.render();
  });
}

async function fnError(err: unknown) {
  const c = (err as { context?: Response }).context;
  try { const j = c ? await c.json() : null; if (j?.error) return String(j.error); } catch { /* fall through */ }
  return errText(err);
}

async function inviteLink(u: PUser) {
  const { data, error } = await sb.functions.invoke('core-invite', { body: { email: u.email, mode: 'link' } });
  const err = error ? await fnError(error) : (data as { error?: string })?.error;
  if (err) { toast(err, 'err'); return; }
  const link = (data as { link: string }).link;
  const box = h('textarea', { class: 'linkbox', rows: 4, readonly: true }, link) as HTMLTextAreaElement;
  sheet(`${ux('linkFor')} ${u.name}`, [h('div', { class: 'banner warn' }, ux('linkHelp')), box], [
    h('button', { type: 'button', class: 'btn p', onclick: async () => {
      try { await navigator.clipboard.writeText(link); } catch { box.select(); document.execCommand('copy'); }
      toast(ux('copied'));
    } }, ux('copy')),
  ]);
  box.select();
}

async function inviteEmail(u: PUser) {
  const { data, error } = await sb.functions.invoke('core-invite', { body: { email: u.email } });
  const err = error ? await fnError(error) : (data as { error?: string })?.error;
  if (err) { toast(err, 'err'); return; }
  toast(`${ux('inviteSent')} ${ux('noSmtp')}`);
}

// ---------- add a user (while the HR app is off) ----------
function addUser(ctx: Ctx) {
  const name = h('input', { required: true, maxlength: 120 }) as HTMLInputElement;
  const nameTh = h('input', { maxlength: 120 }) as HTMLInputElement;
  const email = h('input', { type: 'email', required: true, autocomplete: 'off' }) as HTMLInputElement;
  const { close } = sheet(ux('addTitle'), [
    h('div', { class: 'fg' }, field(ux('fName'), name, { full: true }), field(ux('fNameTh'), nameTh, { full: true }), field(ux('fEmail'), email, { full: true })),
    h('div', { class: 'help' }, ux('addHelp')),
  ], [h('button', { type: 'submit', class: 'btn p' }, t('save'))], async () => {
    const { data, error } = await sb.rpc('admin_user_add', { p: { full_name: name.value, full_name_th: nameTh.value, email: email.value } });
    if (error) { toast(errText(error), 'err'); return; }
    toast(ux('added')); close();
    openAfter = (data as { id: string }).id;
    ctx.onChange();
    await ctx.reload(); ctx.render();
  });
  name.focus();
}

// ---------- invite: the list of invitations ----------
function inviteTab(ctx: Ctx, users: PUser[]): Node[] {
  // everyone without a finished sign-up, plus those who accepted an invitation
  const rank = (u: PUser) => (u.signed_up ? 2 : u.account || u.invited_at ? 0 : 1);
  const list = users.filter((u) => u.email && u.status !== 'left' && (!u.signed_up || u.invited_at)).sort((x, y) => rank(x) - rank(y) || x.name.localeCompare(y.name));
  if (!list.length) return [card(ux('invList'), h('div', { class: 'empty' }, hrOn() ? ux('invNoneHr') : ux('invNone')))];
  const state = (u: PUser) => u.signed_up ? h('span', { class: 'pill grn' }, ux('invAccepted'))
    : u.account || u.invited_at ? h('span', { class: 'pill amb' }, ux('invPending')) : h('span', { class: 'pill' }, ux('invNot'));
  return [
    h('div', { class: 'banner warn sm' }, ux('noSmtp')),
    card(`${ux('invList')} (${list.length})`, h('div', { class: 'tw' }, h('table', { class: 't' },
      h('thead', null, h('tr', null, h('th', null, ux('user')), h('th', null, ux('account')), h('th', null, ux('invSent')), h('th', null, ''))),
      h('tbody', null, list.map((u) => h('tr', null,
        h('td', null, h('div', { class: 'b' }, u.name), h('div', { class: 'xs mut' }, u.email ?? '')),
        h('td', null, state(u)),
        h('td', { class: 'sm' }, u.invited_at ? fmtDateTime(u.invited_at, lang) : '—'),
        h('td', null, u.signed_up ? null : h('div', { class: 'row' },
          h('button', { class: 'btn sm p', onclick: () => inviteLink(u) }, ux('copyLink')),
          h('button', { class: 'btn sm', onclick: () => inviteEmail(u) }, u.invited_at ? ux('sendAgain') : ux('sendEmail')),
          h('button', { class: 'btn sm ghost', onclick: () => editAccess(ctx, u) }, ux('editAccess'))))))))), { flush: true }),
  ];
}

// ---------- access review ----------
type Review = { date: string; by_name: string | null; people: number; changes: number; note: string | null };
let changesSinceOpen = 0;
export const noteChange = () => { changesSinceOpen++; };

function reviewTab(ctx: Ctx, users: PUser[], hist: Review[]): Node[] {
  const withAcc = users.filter((u) => ctx.acc.some((a) => a.employee_id === u.id));
  const flags = (u: PUser) => {
    const f: [string, string][] = [];
    if (u.status === 'left') f.push([ux('fLeft'), 'red']);
    if (u.account && !u.last_sign_in) f.push([ux('fNever'), 'amb']);
    else if (u.last_sign_in && Date.now() - Date.parse(u.last_sign_in) > 90 * DAY) f.push([ux('fIdle'), 'amb']);
    if (ctx.acc.some((a) => a.employee_id === u.id && a.platform === 'admin')) f.push([ux('fAdmin'), '']);
    return f;
  };
  const last = hist[hist.length - 1];
  const due = !last || Date.now() - Date.parse(last.date) > 92 * DAY;
  const note = h('input', { class: 'inp' }) as HTMLInputElement;
  const toCheck = withAcc.filter((u) => flags(u).some(([, c]) => c)).length;
  return [
    due ? h('div', { class: 'banner warn' }, `${ux('reviewDue')}. ${last ? `${ux('reviewLast')}: ${fmtDate(last.date, lang)}` : ux('reviewNone')}`) : null,
    h('div', { class: 'mut sm' }, ux('reviewNote')),
    card(`${ux('access')} (${withAcc.length})${toCheck ? ` · ${ux('toCheck')} ${toCheck}` : ''}`, h('div', { class: 'tw' }, h('table', { class: 't' },
      h('thead', null, h('tr', null, h('th', null, ux('user')), h('th', null, ux('access')), h('th', null, ux('lastIn')), h('th', null, ''), h('th', null, ''))),
      h('tbody', null, withAcc.map((u) => h('tr', null,
        h('td', null, h('div', { class: 'b' }, u.name), h('div', { class: 'xs mut' }, u.email ?? '')),
        h('td', { class: 'wrapcell' }, h('div', { class: 'row' }, accPills(ctx.acc, u.id))),
        h('td', { class: 'sm' }, u.last_sign_in ? fmtDate(u.last_sign_in, lang) : ux('never')),
        h('td', null, h('div', { class: 'row' }, flags(u).map(([l, c]) => h('span', { class: `pill ${c}` }, l)))),
        h('td', null, h('button', { class: 'btn sm', onclick: () => editAccess(ctx, u) }, ux('editAccess')))))))), { flush: true }),
    card(ux('recordReview'), h('div', null,
      h('div', { class: 'fg' }, field(ux('reviewNoteLbl'), note, { full: true })),
      h('div', { class: 'row' }, h('button', { class: 'btn p', onclick: async () => {
        const { error } = await sb.rpc('admin_access_review_done', { p_note: note.value, p_people: withAcc.length, p_changes: changesSinceOpen });
        if (error) { toast(errText(error), 'err'); return; }
        changesSinceOpen = 0; toast(ux('reviewDone')); ctx.render();
      } }, ux('recordReview'))))),
    hist.length ? card(ux('history'), h('div', { class: 'tw' }, h('table', { class: 't' },
      h('thead', null, h('tr', null, h('th', null, (lang === 'th' ? 'วันที่' : 'Date')), h('th', null, ux('reviewedBy')), h('th', { class: 'n' }, ux('people')), h('th', { class: 'n' }, ux('changes')), h('th', null, ux('reviewNoteLbl')))),
      h('tbody', null, hist.slice().reverse().map((x) => h('tr', null, h('td', null, fmtDateTime(x.date, lang)), h('td', null, x.by_name ?? ''), h('td', { class: 'n' }, String(x.people)), h('td', { class: 'n' }, String(x.changes)), h('td', { class: 'sm' }, x.note ?? '')))))), { flush: true }) : null,
  ].filter(Boolean) as Node[];
}

// ---------- organisation profile ----------
export function orgView(sub: 'profile' | 'billing' | 'units' | 'sites' = 'profile', setSub: (s: string) => void = () => {}, root: HTMLElement = document.body): Node {
  // Organization tabs: Profile (with Delete organization and which app keeps shared data), Departments, Sites, Billing settings
  const th = lang === 'th';
  const tabs = h('div', { class: 'ptabs' }, ([['profile', ux('profile')], ['units', th ? 'หน่วยงาน' : 'Departments'], ['sites', th ? 'สถานที่' : 'Sites'],
    ['billing', th ? 'ตั้งค่าการเรียกเก็บเงิน' : 'Billing settings']] as const).map(([k, l]) =>
    h('button', { type: 'button', class: sub === k ? 'on' : '', onclick: () => setSub(k) }, l)));
  if (sub === 'units' || sub === 'sites') return h('div', null, tabs, orgListView(sub));
  if (sub === 'billing') return h('div', null, tabs, billingSettingsView(root));
  const box = h('div', null, h('div', { class: 'empty' }, h('span', { class: 'spin sm', role: 'status', 'aria-label': '…' })));
  void sb.rpc('org_profile').then(({ data, error }) => {
    if (error) { mount(box, h('div', { class: 'banner bad' }, errText(error))); return; }
    const o = (data ?? {}) as Record<string, string | null>;
    const inp = (k: string, type = 'text') => h('input', { type, value: o[k] ?? '' }) as HTMLInputElement;
    const f = { name: inp('name'), legal_name: inp('legal_name'), reg_no: inp('reg_no'), website: inp('website', 'url'),
      address: h('textarea', { rows: 3 }, o.address ?? '') as HTMLTextAreaElement, email: inp('email', 'email'), phone: inp('phone', 'tel'),
      lang: h('select', null, opt('en', 'English', (o.lang ?? 'en') === 'en'), opt('th', 'ไทย (Thai)', o.lang === 'th')) as HTMLSelectElement };
    f.name.required = true;
    mount(box, card(ux('profile'), h('form', { onsubmit: async (e: Event) => {
      e.preventDefault();
      const p: Record<string, string> = {};
      for (const [k, el] of Object.entries(f)) p[k] = el.value;
      const { error: err } = await sb.rpc('admin_org_save', { p });
      if (err) { toast(errText(err), 'err'); return; }
      toast(ux('saved'));
    } },
      h('div', { class: 'fg' }, field(ux('oName'), f.name), field(ux('oLegal'), f.legal_name), field(ux('oReg'), f.reg_no), field(ux('oWeb'), f.website),
        field(ux('oAddr'), f.address, { full: true }), field(ux('oEmail'), f.email), field(ux('oPhone'), f.phone), field(ux('oLang'), f.lang, { help: ux('oLangHelp') })),
      h('div', { class: 'row' }, h('button', { type: 'submit', class: 'btn p' }, ux('saveProfile'))))),
      card(ux('delOrg'), [h('p', { class: 'sm mut' }, ux('delOrgNote')), h('p', { class: 'sm' }, ux('delOrgBackup')),
        h('div', { class: 'row' }, h('button', { type: 'button', class: 'btn d', onclick: () => deleteOrgSheet(o.name ?? '') }, ux('delOrgBtn')))]),
      ownersCard());
  });
  return h('div', null, tabs, box);
}

const OWN_ROWS: [OwnerKey, string, string][] = [
  ['people', 'People, positions and supervisors', 'บุคคล ตำแหน่ง และหัวหน้างาน'], ['units', 'Departments', 'หน่วยงาน'], ['sites', 'Sites', 'สถานที่'],
  ['suppliers', 'Suppliers', 'ผู้ขาย'], ['assets', 'Assets and equipment', 'ทรัพย์สินและอุปกรณ์'], ['documents', 'Documents and policy links', 'เอกสารและลิงก์นโยบาย'],
  ['purchase', 'Order details on assets', 'ข้อมูลการสั่งซื้อของทรัพย์สิน'], ['customers', 'Customers', 'ลูกค้า'], ['projects', 'Projects', 'โครงการ'], ['systems', 'IT systems', 'ระบบไอที'],
];

/** Which app keeps each kind of shared data right now. Every other app shows it read-only. */
function ownersCard(): Node {
  const th = lang === 'th';
  const list = h('ul', { class: 'list' });
  void owners().then((o) => list.replaceChildren(...OWN_ROWS.map(([k, en, tth]) => {
    const app = o[k] ?? '';
    const label = app === 'none' ? (th ? 'ยังไม่มีแอปที่ใช้' : 'No app uses it yet') : app === 'typed' ? (th ? 'พิมพ์ลิงก์ในแต่ละแอป' : 'A link typed in each app') : appName(app, lang);
    return h('li', null, h('span', { class: 'grow' }, th ? tth : en), h('span', { class: `pill ${app === 'admin' ? 'grn' : 'blu'}` }, label));
  })));
  return card(th ? 'แอปที่เก็บข้อมูลร่วม' : 'Which app keeps shared data', [h('p', { class: 'sm mut', style: 'padding:0 14px' },
    th ? 'แอปแรกที่เปิดใช้ในลำดับจะเป็นผู้แก้ไขข้อมูลนั้น แอปอื่นแสดงแบบอ่านอย่างเดียว เมื่อไม่มีแอปเจ้าของเปิดอยู่ ให้แก้ไขที่นี่ในหน้าองค์กร'
      : 'The first app in each order that is on edits that data, and every other app shows it read-only. When no owner app is on, Admin keeps departments and sites here in Organization.'), list]);
}

type OrgRow = { id: string; code: string; name: string; name_th: string | null; active: boolean; status?: string; address?: string | null; parent_id?: string | null };

/** Departments or sites: editable here only while no owner app is on (HR for departments; Facility, HR or Assets for sites). */
function orgListView(kind: 'units' | 'sites'): Node {
  const th = lang === 'th';
  const box = h('div', null, h('div', { class: 'empty' }, h('span', { class: 'spin sm' })));
  const draw = async () => {
    const [o, rows] = await Promise.all([owners(), sb.from(kind).select('*').order('code')]);
    const mine = o[kind] === 'admin';
    const list = (rows.data ?? []) as unknown as OrgRow[];
    const title = kind === 'units' ? (th ? 'หน่วยงาน' : 'Departments') : (th ? 'สถานที่' : 'Sites');
    mount(box, mine ? null : h('div', { class: 'banner info' }, keptIn(o[kind] ?? '', lang)),
      card(`${title} (${list.length})`, list.length ? h('ul', { class: 'list' }, list.map((r) => h('li', { class: mine ? 'r' : '', onclick: () => mine && edit(r) },
        h('span', { class: 'ref' }, r.code), h('span', { class: 'grow' }, th && r.name_th ? r.name_th : r.name), (kind === 'sites' ? r.status !== 'Closed' : r.active) ? null : h('span', { class: 'pill' }, th ? 'ไม่ใช้งาน' : 'Inactive'))))
        : h('div', { class: 'empty' }, th ? 'ยังไม่มีรายการ' : 'Nothing here yet.'),
        { acts: mine ? [h('button', { class: 'btn sm p', onclick: () => edit(null) }, '+ ' + (th ? 'เพิ่ม' : 'Add'))] : [] }));
    function edit(r: OrgRow | null) {
      const code = h('input', { value: r?.code ?? '', required: kind === 'units' || undefined, placeholder: kind === 'sites' ? 'SITE-001' : '' }) as HTMLInputElement;
      const name = h('input', { value: r?.name ?? '', required: true }) as HTMLInputElement, nameTh = h('input', { value: r?.name_th ?? '' }) as HTMLInputElement;
      const addr = h('textarea', { rows: 2 }, r?.address ?? '') as HTMLTextAreaElement;
      const parent = h('select', null, opt('', '—', !r?.parent_id), list.filter((x) => x.id !== r?.id).map((x) => opt(x.id, `${x.code} · ${x.name}`, x.id === r?.parent_id))) as HTMLSelectElement;
      const on = kind === 'sites' ? (r?.status ?? 'Active') !== 'Closed' : r?.active !== false;
      const active = h('select', null, opt('true', th ? 'ใช้งาน' : 'Active', on), opt('false', th ? 'ไม่ใช้งาน' : 'Inactive', !on)) as HTMLSelectElement;
      const d = sheet(r ? `${th ? 'แก้ไข' : 'Edit'} · ${r.name}` : (th ? 'เพิ่ม' : 'Add'), [h('div', { class: 'fg' },
        field(th ? 'รหัส' : 'Code', code), field(th ? 'ชื่อ' : 'Name', name), field(th ? 'ชื่อ (ไทย)' : 'Name (Thai)', nameTh),
        kind === 'units' ? field(th ? 'อยู่ภายใต้' : 'Part of', parent) : field(th ? 'ที่อยู่' : 'Address', addr, { full: true }), field(th ? 'สถานะ' : 'Status', active))],
      [h('button', { type: 'submit', class: 'btn p' }, th ? 'บันทึก' : 'Save')], async () => {
        // sites keep their other fields (map location, clock-in radius) as they were
        const p = kind === 'units' ? { id: r?.id ?? '', code: code.value, name: name.value, name_th: nameTh.value, active: active.value === 'true', parent_id: parent.value }
          : { ...(r ?? {}), id: r?.id ?? '', code: code.value, name: name.value, name_th: nameTh.value, address: addr.value, status: active.value === 'true' ? 'Active' : 'Closed' };
        const { error } = await sb.rpc(kind === 'units' ? 'admin_org_unit_save' : 'admin_org_site_save', { p });
        if (error) { toast(errText(error), 'err'); return; }
        d.close(); toast(ux('saved')); void draw();
      });
    }
  };
  void draw();
  return box;
}


function deleteOrgSheet(name: string) {
  const typed = h('input', { autocomplete: 'off' }) as HTMLInputElement;
  const d = sheet(ux('delOrg'), [h('div', { class: 'banner bad' }, ux('delOrgBackup')), h('p', { class: 'sm' }, ux('delOrgNote')), field(ux('delOrgType').replace('{n}', name), typed)],
    [h('button', { type: 'submit', class: 'btn d' }, ux('delOrgGo'))], async () => {
      if (typed.value.trim().toLowerCase() !== name.trim().toLowerCase()) { toast(ux('delOrgType').replace('{n}', name), 'err'); return; }
      if (!(await confirmItsYou())) return;
      const { data, error } = await sb.rpc('org_delete_start', { p_name: typed.value });
      if (error) { toast(errText(error), 'err'); return; }
      d.close();
      toast(ux('delOrgDone').replace('{d}', fmtDate((data as { delete_on: string }).delete_on, lang)));
      setTimeout(() => location.reload(), 1500);
    });
}
