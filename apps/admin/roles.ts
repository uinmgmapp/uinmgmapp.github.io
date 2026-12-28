// Admin > Users Management > Roles & rights, modelled on eGRC's role builder.
// Built-in roles are today's per-platform roles; own roles give rights in several platforms.
// A platform's rights can be changed only once that platform checks rights (listed in 'ready').
import { sb, errText } from '../../packages/shared/supabase';
import { h, toast } from '../../packages/shared/ui';
import { lang } from '../../packages/shared/i18n';
import { card, field } from '../../packages/shared/shell';
import { PLATFORMS } from './users';

export type Right = { platform: string; key: string; label: string; label_th: string | null; grp: string | null };
export type Role = { id: string; name: string; name_th: string | null; description: string | null; builtin: boolean; platform: string | null;
  rights: Record<string, string[]>; defaults?: Record<string, string[]> | null; people: number };
export type RoleData = { ready: string[]; rights: Right[]; roles: Role[]; assigned: Record<string, string[]> };

const T = {
  en: {
    intro: 'Click a role to see and change its rights. Built-in roles are the roles each platform has always had. Make your own role to give someone a mix of rights across platforms.',
    newRole: '+ Role', copy: 'Copy', del: 'Delete', admin: 'Platform admin', adminDesc: 'Every right in every platform, plus Admin. Always there and cannot be changed.',
    own: 'Your roles', builtin: 'Built-in roles', type: 'Type', ownPill: 'Own role', builtPill: 'Built in', platforms: 'Platforms', people: 'People', all: 'All',
    noOwn: 'No roles of your own yet. Press + Role, or Copy a built-in role.', noRights: 'No rights yet', viewOnly: 'view only',
    name: 'Role name', nameTh: 'Role name (Thai)', desc: 'What this role is for', save: 'Save role', saved: 'Role saved', deleted: 'Role deleted',
    delAsk: 'Delete this role?', copyOf: 'Copy of', tickAll: 'All', tickNone: 'None', tickDef: 'Default',
    notReady: 'This platform still uses its built-in roles. Its rights can be set here once it is switched over.',
    builtinOnly: 'A built-in role gives rights only in its own platform.', changed: 'Changed from default', back: '← All roles',
    of: '{0} of {1}', rightsN: '{0} rights', rightsOne: '1 right',
  },
  th: {
    intro: 'กดที่บทบาทเพื่อดูและแก้ไขสิทธิ์ บทบาทในระบบคือบทบาทเดิมของแต่ละแพลตฟอร์ม สร้างบทบาทของคุณเองเพื่อให้สิทธิ์ผสมจากหลายแพลตฟอร์ม',
    newRole: '+ บทบาท', copy: 'คัดลอก', del: 'ลบ', admin: 'ผู้ดูแลระบบ', adminDesc: 'ทุกสิทธิ์ในทุกแพลตฟอร์ม รวมถึงผู้ดูแลระบบ มีอยู่เสมอและแก้ไขไม่ได้',
    own: 'บทบาทของคุณ', builtin: 'บทบาทในระบบ', type: 'ประเภท', ownPill: 'สร้างเอง', builtPill: 'ในระบบ', platforms: 'แพลตฟอร์ม', people: 'คน', all: 'ทั้งหมด',
    noOwn: 'ยังไม่มีบทบาทที่สร้างเอง กด + บทบาท หรือคัดลอกบทบาทในระบบ', noRights: 'ยังไม่มีสิทธิ์', viewOnly: 'ดูอย่างเดียว',
    name: 'ชื่อบทบาท', nameTh: 'ชื่อบทบาท (ไทย)', desc: 'บทบาทนี้ใช้ทำอะไร', save: 'บันทึกบทบาท', saved: 'บันทึกบทบาทแล้ว', deleted: 'ลบบทบาทแล้ว',
    delAsk: 'ลบบทบาทนี้หรือไม่', copyOf: 'สำเนาของ', tickAll: 'ทั้งหมด', tickNone: 'ไม่มี', tickDef: 'ค่าเริ่มต้น',
    notReady: 'แพลตฟอร์มนี้ยังใช้บทบาทในระบบอยู่ จะกำหนดสิทธิ์ได้ที่นี่เมื่อเปลี่ยนมาใช้สิทธิ์แล้ว',
    builtinOnly: 'บทบาทในระบบให้สิทธิ์ได้เฉพาะแพลตฟอร์มของตัวเอง', changed: 'ต่างจากค่าเริ่มต้น', back: '← บทบาททั้งหมด',
    of: '{0} จาก {1}', rightsN: '{0} สิทธิ์', rightsOne: '1 สิทธิ์',
  },
};
const rx = (k: keyof typeof T.en, ...a: (string | number)[]) => T[lang][k].replace(/\{(\d)\}/g, (_, i) => String(a[+i]));
const pLabel = (k: string) => { const p = PLATFORMS.find((x) => x.key === k); return p ? p.label[lang === 'th' ? 1 : 0] : k; };
export const roleName = (r: Role) => (lang === 'th' && r.name_th) || r.name;
const rLabel = (r: Right) => (lang === 'th' && r.label_th) || r.label;

let open: string | null = null;   // role open in the editor ('' = new)
let draft: Role | null = null;

export function rolesTab(data: RoleData, again: () => void): Node[] {
  if (open !== null && draft) return editor(data, again);
  const sum = (r: Role) => {
    const ps = Object.entries(r.rights).filter(([p, ks]) => data.ready.includes(p) && ks.length);
    if (!ps.length) return h('span', { class: 'faint' }, r.builtin && !data.ready.includes(r.platform ?? '') ? '—' : rx('noRights'));
    return h('div', null, ps.map(([p]) => pLabel(p)).join(', '), h('div', { class: 'xs mut' }, (() => { const n = ps.reduce((a, [, ks]) => a + ks.length, 0); return n === 1 ? rx('rightsOne') : rx('rightsN', n); })()));
  };
  const row = (r: Role | null) => h('tr', { class: r ? 'r' : '', onclick: r ? () => openRole(r, again) : undefined },
    h('td', { class: 'wrapcell' }, h('b', null, r ? roleName(r) : rx('admin')), h('div', { class: 'xs mut' }, r ? (r.description ?? '') : rx('adminDesc'))),
    h('td', null, h('span', { class: `pill ${r && !r.builtin ? 'acc' : ''}` }, r && !r.builtin ? rx('ownPill') : rx('builtPill'))),
    h('td', { class: 'sm' }, r ? sum(r) : rx('all')),
    h('td', { class: 'n' }, r ? String(r.people) : ''),
    h('td', null, r ? h('span', { class: 'nowrap' },
      h('button', { class: 'btn sm', onclick: (e: Event) => { e.stopPropagation(); copyRole(r, again); } }, rx('copy')),
      !r.builtin ? h('button', { class: 'btn sm', onclick: async (e: Event) => { e.stopPropagation(); await delRole(r, again); } }, rx('del')) : null) : null));
  // every roles table shares the same column widths, so the columns line up from one section to the next
  const table = (rows: Node[]) => h('div', { class: 'tw' }, h('table', { class: 't rtab' },
    h('colgroup', null, h('col', { class: 'c-name' }), h('col', { class: 'c-type' }), h('col', { class: 'c-plat' }), h('col', { class: 'c-ppl' }), h('col', { class: 'c-act' })),
    h('thead', null, h('tr', null, h('th', null, rx('name')), h('th', null, rx('type')), h('th', null, rx('platforms')), h('th', { class: 'n' }, rx('people')), h('th', null, ''))),
    h('tbody', null, rows)));
  const own = data.roles.filter((r) => !r.builtin);
  const built = data.roles.filter((r) => r.builtin);
  return [
    h('div', { class: 'row' }, h('p', { class: 'sm mut grow' }, rx('intro')), h('button', { class: 'btn p', onclick: () => newRole(again) }, rx('newRole'))),
    card(null, table([row(null)]), { flush: true }),
    card(rx('own'), own.length ? table(own.map(row)) : h('div', { class: 'empty' }, rx('noOwn')), { flush: true }),
    ...PLATFORMS.map((p) => { const rs = built.filter((r) => r.platform === p.key); return rs.length ? card(`${rx('builtin')} · ${p.label[lang === 'th' ? 1 : 0]}`, table(rs.map(row)), { flush: true }) : null; })
      .filter(Boolean) as Node[],
  ];
}

function openRole(r: Role, again: () => void) { open = r.id; draft = JSON.parse(JSON.stringify(r)); again(); }
function newRole(again: () => void) {
  open = ''; draft = { id: '', name: '', name_th: null, description: null, builtin: false, platform: null, rights: {}, people: 0 }; again();
}
function copyRole(r: Role, again: () => void) {
  open = ''; draft = { id: '', name: `${rx('copyOf')} ${roleName(r)}`, name_th: null, description: r.description, builtin: false, platform: null,
    rights: JSON.parse(JSON.stringify(r.rights)), people: 0 };
  again();
}
async function delRole(r: Role, again: () => void) {
  if (!confirm(`${rx('delAsk')}\n${roleName(r)}`)) return;
  const { error } = await sb.rpc('admin_role_delete', { p_id: r.id });
  if (error) { toast(errText(error), 'err'); return; }
  toast(rx('deleted')); again();
}

function editor(data: RoleData, again: () => void): Node[] {
  const r = draft!;
  const name = h('input', { value: r.name, required: true, readonly: r.builtin || undefined }) as HTMLInputElement;
  const nameTh = h('input', { value: r.name_th ?? '', readonly: r.builtin || undefined }) as HTMLInputElement;
  const desc = h('input', { value: r.description ?? '' }) as HTMLInputElement;
  const sync = () => { if (!r.builtin) { r.name = name.value; r.name_th = nameTh.value; } r.description = desc.value; };
  for (const el of [name, nameTh, desc]) el.addEventListener('input', sync);
  const plats = PLATFORMS.filter((p) => !r.builtin || p.key === r.platform).filter((p) => p.key !== 'admin');
  const section = (pk: string) => {
    const rights = data.rights.filter((x) => x.platform === pk);
    const ready = data.ready.includes(pk);
    const cur = new Set(r.rights[pk] ?? []);
    const set = (ks: string[]) => { r.rights[pk] = ks; again(); };
    const groups = [...new Set(rights.map((x) => x.grp ?? ''))];
    const changed = r.builtin && r.defaults && JSON.stringify([...(r.defaults[pk] ?? [])].sort()) !== JSON.stringify([...cur].sort());
    const acts = ready && rights.length ? [
      h('button', { type: 'button', class: 'btn sm', onclick: () => set(rights.map((x) => x.key)) }, rx('tickAll')),
      h('button', { type: 'button', class: 'btn sm', onclick: () => set([]) }, rx('tickNone')),
      r.builtin && r.defaults ? h('button', { type: 'button', class: 'btn sm', onclick: () => set([...(r.defaults![pk] ?? [])]) }, rx('tickDef')) : null,
    ].filter(Boolean) as Node[] : [];
    const title = `${pLabel(pk)} · ${rx('of', cur.size, rights.length)}${changed ? ` · ${rx('changed')}` : ''}`;
    if (!ready || !rights.length) return card(pLabel(pk), h('div', { class: 'mut sm' }, rx('notReady')));
    return card(title, h('div', { class: 'rgroups' }, groups.map((g) => h('div', { class: 'rgroup' },
      g ? h('div', { class: 'dsec' }, g) : null,
      rights.filter((x) => (x.grp ?? '') === g).map((x) => {
        const b = h('input', { type: 'checkbox', checked: cur.has(x.key) || undefined }) as HTMLInputElement;
        b.addEventListener('change', () => { if (b.checked) cur.add(x.key); else cur.delete(x.key); r.rights[pk] = [...cur]; });
        return h('label', { class: 'chkline row' }, b, h('span', { class: 'grow sm' }, rLabel(x)));
      })))), { acts });
  };
  const doSave = async () => {
    sync();
    const { error } = await sb.rpc('admin_role_save', { p: { id: r.id || null, name: r.name, name_th: r.name_th, description: r.description, rights: r.rights } });
    if (error) { toast(errText(error), 'err'); return; }
    toast(rx('saved')); open = null; draft = null; again();
  };
  const save = () => h('button', { class: 'btn p', onclick: doSave }, rx('save'));
  return [
    h('div', { class: 'row' }, h('button', { class: 'btn sm ghost', onclick: () => { open = null; draft = null; again(); } }, rx('back')), h('span', { class: 'grow' }), save()),
    card(r.builtin ? `${roleName(r)} · ${rx('builtPill')}` : (r.id ? roleName(r) : rx('newRole').replace('+ ', '')), h('div', null,
      h('div', { class: 'fg' }, field(rx('name'), name), field(rx('nameTh'), nameTh), field(rx('desc'), desc, { full: true })),
      r.builtin ? h('div', { class: 'xs mut' }, rx('builtinOnly')) : null)),
    ...plats.map((p) => section(p.key)),
    h('div', { class: 'row' }, h('span', { class: 'grow' }), save()),
  ];
}

// load once per Users Management render
export async function loadRoles(): Promise<RoleData | null> {
  const { data, error } = await sb.rpc('admin_roles');
  if (error) { toast(errText(error), 'err'); return null; }
  return data as RoleData;
}
