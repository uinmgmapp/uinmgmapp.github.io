// Admin > Users Management > Roles & rights, modelled on eGRC's role builder.
// Built-in roles are today's per-platform roles; own roles give rights in several platforms.
// A platform's rights can be changed only once that platform checks rights (listed in 'ready').
import { sb, errText } from '../../packages/shared/supabase';
import { h, toast } from '../../packages/shared/ui';
import { lang } from '../../packages/shared/i18n';
import { card, field } from '../../packages/shared/shell';
import { PLATFORMS, isActive } from './users';

export type Right = { platform: string; key: string; label: string; label_th: string | null; grp: string | null; needs?: string | null };
export type Role = { id: string; name: string; name_th: string | null; description: string | null; builtin: boolean; platform: string | null;
  rights: Record<string, string[]>; defaults?: Record<string, string[]> | null; people: number };
export type RoleData = { ready: string[]; rights: Right[]; roles: Role[]; assigned: Record<string, string[]> };

const T = {
  en: {
    intro: 'Click a role to see and change its rights in each app. Only apps that are on are shown.',
    newRole: '+ Role', copy: 'Copy', del: 'Delete', admin: 'Platform admin', adminDesc: 'Every right in every app, plus Admin. Always there and cannot be changed.',
    type: 'Type', ownPill: 'Own role', builtPill: 'Built in', apps: 'Apps', people: 'People', all: 'All', role: 'Role',
    noRights: 'No rights yet', viewOnly: 'view only', canWork: 'can work in {0}',
    name: 'Role name', nameTh: 'Role name (Thai)', desc: 'What this role is for', save: 'Save role', saved: 'Role saved', deleted: 'Role deleted',
    delAsk: 'Delete this role?', copyOf: 'Copy of',
    notReady: 'This app still uses its built-in roles. Its rights can be set here once it is switched over.',
    builtinOnly: 'A built-in role gives rights only in its own app.', changed: 'Changed from default', back: '← All roles',
    of: '{0} of {1}', rightsOf: '{0} of {1} rights', rightsIn: 'Rights in each app',
    setEvery: 'Set every app…', set: 'Set…', sNone: 'No access', sView: 'View only', sAll: 'All rights', sDef: 'Default', noAccess: 'No access',
  },
  th: {
    intro: 'กดที่บทบาทเพื่อดูและแก้ไขสิทธิ์ในแต่ละแอป แสดงเฉพาะแอปที่เปิดใช้อยู่',
    newRole: '+ บทบาท', copy: 'คัดลอก', del: 'ลบ', admin: 'ผู้ดูแลระบบ', adminDesc: 'ทุกสิทธิ์ในทุกแอป รวมถึงผู้ดูแลระบบ มีอยู่เสมอและแก้ไขไม่ได้',
    type: 'ประเภท', ownPill: 'สร้างเอง', builtPill: 'ในระบบ', apps: 'แอป', people: 'คน', all: 'ทั้งหมด', role: 'บทบาท',
    noRights: 'ยังไม่มีสิทธิ์', viewOnly: 'ดูอย่างเดียว', canWork: 'ทำงานได้ใน {0}',
    name: 'ชื่อบทบาท', nameTh: 'ชื่อบทบาท (ไทย)', desc: 'บทบาทนี้ใช้ทำอะไร', save: 'บันทึกบทบาท', saved: 'บันทึกบทบาทแล้ว', deleted: 'ลบบทบาทแล้ว',
    delAsk: 'ลบบทบาทนี้หรือไม่', copyOf: 'สำเนาของ',
    notReady: 'แอปนี้ยังใช้บทบาทในระบบอยู่ จะกำหนดสิทธิ์ได้ที่นี่เมื่อเปลี่ยนมาใช้สิทธิ์แล้ว',
    builtinOnly: 'บทบาทในระบบให้สิทธิ์ได้เฉพาะแอปของตัวเอง', changed: 'ต่างจากค่าเริ่มต้น', back: '← บทบาททั้งหมด',
    of: '{0} จาก {1}', rightsOf: '{0} จาก {1} สิทธิ์', rightsIn: 'สิทธิ์ในแต่ละแอป',
    setEvery: 'ตั้งค่าทุกแอป…', set: 'ตั้งค่า…', sNone: 'ไม่มีสิทธิ์', sView: 'ดูอย่างเดียว', sAll: 'ทุกสิทธิ์', sDef: 'ค่าเริ่มต้น', noAccess: 'ไม่มีสิทธิ์',
  },
};
const rx = (k: keyof typeof T.en, ...a: (string | number)[]) => T[lang][k].replace(/\{(\d)\}/g, (_, i) => String(a[+i]));
const pLabel = (k: string) => { const p = PLATFORMS.find((x) => x.key === k); return p ? p.label[lang === 'th' ? 1 : 0] : k; };
export const roleName = (r: Role) => (lang === 'th' && r.name_th) || r.name;
const rLabel = (r: Right) => (lang === 'th' && r.label_th) || r.label;
// a right that only lets someone look (View, See …): used for "view only"
const isView = (k: string) => /(^|\.)view$/.test(k) || k.startsWith('see.');
// apps whose rights can be set here: on, and switched over to rights
const appsOn = (data: RoleData) => PLATFORMS.filter((p) => p.key !== 'admin' && isActive(p.key) && data.ready.includes(p.key)
  && data.rights.some((x) => x.platform === p.key)).map((p) => p.key);

let open: string | null = null;   // role open in the editor ('' = new)
let draft: Role | null = null;

export function rolesTab(data: RoleData, again: () => void, admins = 0): Node[] {
  // a field app right that belongs to another app (patrols with Facility, counts with Assets) shows once that app is on
  data = { ...data, rights: data.rights.filter((x) => !x.needs || isActive(x.needs)) };
  if (open !== null && draft) return editor(data, again);
  const on = appsOn(data);
  const total = (pk: string) => data.rights.filter((x) => x.platform === pk).length;
  const keysIn = (r: Role, pk: string) => (r.rights[pk] ?? []).filter((k) => data.rights.some((x) => x.platform === pk && x.key === k));
  const appsCell = (r: Role) => {
    if (r.builtin) {
      const pk = r.platform ?? '';
      return h('div', null, pLabel(pk), h('div', { class: 'xs mut' }, on.includes(pk) ? rx('rightsOf', keysIn(r, pk).length, total(pk)) : '—'));
    }
    const used = on.filter((pk) => keysIn(r, pk).length);
    if (!used.length) return h('span', { class: 'faint' }, rx('noRights'));
    const work = used.filter((pk) => keysIn(r, pk).some((k) => !isView(k))).length;
    return h('div', null, rx('of', used.length, on.length), h('div', { class: 'xs mut' }, work ? rx('canWork', work) : rx('viewOnly')));
  };
  const row = (r: Role | null) => h('tr', { class: r ? 'r' : '', onclick: r ? () => openRole(r, again) : undefined },
    h('td', { class: 'wrapcell' }, h('b', null, r ? roleName(r) : rx('admin')), h('div', { class: 'xs mut' }, r ? (r.description ?? '') : rx('adminDesc'))),
    h('td', null, h('span', { class: `pill ${r && !r.builtin ? 'acc' : ''}` }, r && !r.builtin ? rx('ownPill') : rx('builtPill'))),
    h('td', { class: 'sm' }, r ? appsCell(r) : rx('all')),
    h('td', { class: 'n' }, String(r ? r.people : admins)),
    h('td', null, r ? h('span', { class: 'nowrap' },
      h('button', { class: 'btn sm', onclick: (e: Event) => { e.stopPropagation(); copyRole(r, again); } }, rx('copy')),
      !r.builtin ? h('button', { class: 'btn sm', onclick: async (e: Event) => { e.stopPropagation(); await delRole(r, again); } }, rx('del')) : null) : null));
  // built-in roles of the apps that are on, in menu order, then the company's own roles
  const order = (k: string | null) => PLATFORMS.findIndex((p) => p.key === k);
  const built = data.roles.filter((r) => r.builtin && on.includes(r.platform ?? '')).sort((a, b) => order(a.platform) - order(b.platform));
  const own = data.roles.filter((r) => !r.builtin);
  return [
    h('div', { class: 'row' }, h('p', { class: 'sm mut grow' }, rx('intro')), h('button', { class: 'btn p', onclick: () => newRole(again) }, rx('newRole'))),
    card(null, h('div', { class: 'tw' }, h('table', { class: 't rtab' },
      h('colgroup', null, h('col', { class: 'c-name' }), h('col', { class: 'c-type' }), h('col', { class: 'c-plat' }), h('col', { class: 'c-ppl' }), h('col', { class: 'c-act' })),
      h('thead', null, h('tr', null, h('th', null, rx('role')), h('th', null, rx('type')), h('th', null, rx('apps')), h('th', { class: 'n' }, rx('people')), h('th', null, ''))),
      h('tbody', null, row(null), built.map(row), own.map(row)))), { flush: true }),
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

type Pick = 'none' | 'view' | 'all' | 'def';

function editor(data: RoleData, again: () => void): Node[] {
  data = { ...data, rights: data.rights.filter((x) => !x.needs || isActive(x.needs)) };
  const r = draft!;
  const name = h('input', { value: r.name, required: true, readonly: r.builtin || undefined }) as HTMLInputElement;
  const nameTh = h('input', { value: r.name_th ?? '', readonly: r.builtin || undefined }) as HTMLInputElement;
  const desc = h('input', { value: r.description ?? '' }) as HTMLInputElement;
  const sync = () => { if (!r.builtin) { r.name = name.value; r.name_th = nameTh.value; } r.description = desc.value; };
  for (const el of [name, nameTh, desc]) el.addEventListener('input', sync);
  // rights of the apps that are on; a built-in role only its own app. Rights in apps that are off stay as they are.
  const apps = appsOn(data).filter((pk) => !r.builtin || pk === r.platform);
  const pickKeys = (keys: string[], pick: Pick, defs: string[]) => pick === 'all' ? keys : pick === 'view' ? keys.filter(isView) : pick === 'def' ? keys.filter((k) => defs.includes(k)) : [];
  const setKeys = (pk: string, scope: string[], pick: Pick) => {
    const keep = (r.rights[pk] ?? []).filter((k) => !scope.includes(k));
    r.rights[pk] = [...keep, ...pickKeys(scope, pick, r.defaults?.[pk] ?? [])];
    again();
  };
  const pickSel = (label: string, opts: Pick[], onPick: (p: Pick) => void) => {
    const sel = h('select', { class: 'setsel' }, h('option', { value: '' }, label),
      opts.map((o) => h('option', { value: o }, o === 'none' ? rx('sNone') : o === 'view' ? rx('sView') : o === 'all' ? rx('sAll') : rx('sDef')))) as HTMLSelectElement;
    sel.addEventListener('change', () => { if (sel.value) onPick(sel.value as Pick); });
    return sel;
  };
  const summary = (keys: string[], cur: Set<string>) => {
    const n = keys.filter((k) => cur.has(k)).length;
    return !n ? rx('noAccess') : n === keys.length ? rx('all') : keys.filter((k) => cur.has(k)).every(isView) ? rx('viewOnly') : rx('of', n, keys.length);
  };
  const rows: Node[] = [];
  for (const pk of apps) {
    const rights = data.rights.filter((x) => x.platform === pk);
    const cur = new Set(r.rights[pk] ?? []);
    const appSum = h('span', { class: 'xs mut' });
    const drawApp = () => {
      const changed = r.builtin && r.defaults && JSON.stringify([...(r.defaults[pk] ?? [])].sort()) !== JSON.stringify([...cur].sort());
      appSum.textContent = `${rx('of', [...cur].filter((k) => rights.some((x) => x.key === k)).length, rights.length)}${changed ? ` · ${rx('changed')}` : ''}`;
    };
    drawApp();
    const allKeys = rights.map((x) => x.key);
    rows.push(h('div', { class: 'rr-area' }, h('span', { class: 'b' }, pLabel(pk)), appSum, h('span', { class: 'grow' }),
      pickSel(rx('set'), [...(r.builtin && r.defaults ? ['def' as Pick] : []), 'none', ...(allKeys.some(isView) ? ['view' as Pick] : []), 'all'], (p) => setKeys(pk, allKeys, p))));
    for (const g of [...new Set(rights.map((x) => x.grp ?? ''))]) {
      const inG = rights.filter((x) => (x.grp ?? '') === g);
      const keys = inG.map((x) => x.key);
      const sum = h('div', { class: 'xs mut' }, summary(keys, cur));
      rows.push(h('div', { class: 'rr-row' },
        h('div', { class: 'rr-name' }, h('div', { class: 'b sm' }, g || pLabel(pk)), sum),
        h('div', { class: 'rr-ticks' }, inG.map((x) => {
          const b = h('input', { type: 'checkbox', checked: cur.has(x.key) || undefined }) as HTMLInputElement;
          b.addEventListener('change', () => {
            if (b.checked) cur.add(x.key); else cur.delete(x.key);
            r.rights[pk] = [...cur]; sum.textContent = summary(keys, cur); drawApp();
          });
          return h('label', { class: 'rr-tick' }, b, h('span', null, rLabel(x)));
        })),
        h('div', { class: 'rr-set' }, pickSel(rx('set'), ['none', ...(keys.some(isView) ? ['view' as Pick] : []), 'all'], (p) => setKeys(pk, keys, p)))));
    }
  }
  const everyOpts: Pick[] = [...(r.builtin && r.defaults ? ['def' as Pick] : []), 'none', 'view', 'all'];
  const every = pickSel(rx('setEvery'), everyOpts, (p) => {
    for (const pk of apps) r.rights[pk] = pickKeys(data.rights.filter((x) => x.platform === pk).map((x) => x.key), p, r.defaults?.[pk] ?? []);
    again();
  });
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
    card(rx('rightsIn'), apps.length ? h('div', { class: 'rr' }, rows) : h('div', { class: 'mut sm' }, rx('notReady')), { flush: true, acts: apps.length ? [every] : [] }),
    h('div', { class: 'row' }, h('span', { class: 'grow' }), save()),
  ];
}

// load once per Users Management render
export async function loadRoles(): Promise<RoleData | null> {
  const { data, error } = await sb.rpc('admin_roles');
  if (error) { toast(errText(error), 'err'); return null; }
  return data as RoleData;
}
