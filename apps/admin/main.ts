import '../../packages/shared/styles.css';
import { sb, whoami, errText } from '../../packages/shared/supabase';
import { requireSession, ensureMfa, signOut } from '../../packages/shared/auth';
import { h, mount, toast } from '../../packages/shared/ui';
import { t, toggleLang, lang } from '../../packages/shared/i18n';

type Unit = { id: string; code: string; name: string; name_th: string | null; parent_id: string | null; active: boolean };
type Emp = { id: string; employee_no: string | null; full_name: string; full_name_th: string | null; email: string; phone: string | null;
  unit_id: string | null; position: string | null; supervisor_id: string | null; status: string; joined_on: string | null; has_account: boolean };
type Acc = { employee_id: string; platform: string; role: string };
type Site = { id: string; code: string; name: string; name_th: string | null; lat: number | null; lng: number | null; radius_m: number; active: boolean };

const root = document.getElementById('app')!;
let tab: 'employees' | 'units' | 'sites' = 'employees';
let units: Unit[] = [], emps: Emp[] = [], access: Acc[] = [], sites: Site[] = [];

// Platforms and the roles each one knows about in phase 1.
const PLATFORMS: Record<string, string[]> = {
  portal: ['member', 'grc'],
  field: ['technician', 'supervisor'],
  admin: ['admin'],
};

async function start() {
  await requireSession(root);
  const me = await whoami();
  if (!me.access.admin) {
    mount(root, h('div', { class: 'card narrow' }, h('p', null, t('notLinked')), h('a', { href: '../' }, '←')));
    return;
  }
  if (!(await ensureMfa(root, () => (location.href = '../')))) return;
  await load();
  render();
}

async function load() {
  const [u, e, a, s] = await Promise.all([
    sb.from('units').select('*').order('code'),
    sb.from('employees').select('*').order('full_name'),
    sb.from('access').select('employee_id, platform, role'),
    sb.from('sites').select('*').order('code'),
  ]);
  for (const r of [u, e, a, s]) if (r.error) throw r.error;
  units = u.data as Unit[]; emps = e.data as Emp[]; access = a.data as Acc[]; sites = s.data as Site[];
}

function opt(value: string, label: string, selected: boolean) {
  return h('option', { value, selected: selected || undefined }, label);
}

async function rpc(fn: string, args: Record<string, unknown>) {
  const { data, error } = await sb.rpc(fn, args);
  if (error) { toast(errText(error), 'err'); throw error; }
  return data;
}

function render() {
  const sub = (k: typeof tab, label: string) => h('button', { class: tab === k ? 'on' : '', onclick: () => { tab = k; render(); } }, label);
  mount(root,
    h('div', { class: 'topbar' },
      h('h1', null, t('admin')),
      h('div', { class: 'row actions' },
        h('a', { href: '../' }, '← ' + t('appName')),
        h('button', { onclick: () => { toggleLang(); render(); } }, t('language')),
        h('button', { onclick: signOut }, t('signOut')))),
    h('div', { class: 'subtabs' }, sub('employees', t('employees')), sub('units', t('units')), sub('sites', t('sites'))),
    tab === 'employees' ? employeesView() : tab === 'units' ? unitsView() : sitesView());
}

// ---------- employees ----------
function employeesView() {
  const unitName = (id: string | null) => units.find((u) => u.id === id)?.name ?? '';
  const accOf = (id: string) => access.filter((a) => a.employee_id === id).map((a) => `${a.platform}:${a.role}`).join(', ');
  return h('div', { class: 'card' },
    h('div', { class: 'topbar' }, h('h2', null, `${t('employees')} (${emps.length})`), h('button', { class: 'primary', onclick: () => editEmployee() }, t('add'))),
    h('table', null,
      h('thead', null, h('tr', null, h('th', null, t('name')), h('th', null, t('unit')), h('th', null, t('status')), h('th', null, t('access')), h('th', null, ''))),
      h('tbody', null, emps.map((e) => h('tr', null,
        h('td', null, e.full_name, h('div', { class: 'muted small' }, e.email)),
        h('td', null, unitName(e.unit_id)),
        h('td', null, t(e.status === 'left' ? 'leftStatus' : (e.status as 'active' | 'invited'))),
        h('td', { class: 'small' }, accOf(e.id)),
        h('td', null, h('button', { onclick: () => editEmployee(e) }, t('edit'))))))));
}

function editEmployee(e?: Emp) {
  const f = {
    full_name: h('input', { value: e?.full_name ?? '', required: true }),
    full_name_th: h('input', { value: e?.full_name_th ?? '' }),
    email: h('input', { type: 'email', value: e?.email ?? '', required: true }),
    employee_no: h('input', { value: e?.employee_no ?? '' }),
    phone: h('input', { value: e?.phone ?? '' }),
    position: h('input', { value: e?.position ?? '' }),
    joined_on: h('input', { type: 'date', value: e?.joined_on ?? '' }),
    unit_id: h('select', null, opt('', t('none'), !e?.unit_id), units.map((u) => opt(u.id, `${u.code} ${u.name}`, u.id === e?.unit_id))),
    supervisor_id: h('select', null, opt('', t('none'), !e?.supervisor_id),
      emps.filter((x) => x.id !== e?.id && x.status !== 'left').map((x) => opt(x.id, x.full_name, x.id === e?.supervisor_id))),
    status: h('select', null, ['invited', 'active', 'left'].map((s) => opt(s, t(s === 'left' ? 'leftStatus' : (s as 'active' | 'invited')), (e?.status ?? 'invited') === s))),
  };
  const roleSel: Record<string, HTMLSelectElement> = {};
  for (const [p, roles] of Object.entries(PLATFORMS)) {
    const cur = access.find((a) => a.employee_id === e?.id && a.platform === p)?.role ?? '';
    roleSel[p] = h('select', null, opt('', '—', !cur), roles.map((r) => opt(r, r, r === cur)));
  }
  const dlg = h('dialog', null,
    h('form', {
      method: 'dialog',
      onsubmit: async (ev: Event) => {
        ev.preventDefault();
        const payload: Record<string, string> = { id: e?.id ?? '' };
        for (const [k, el] of Object.entries(f)) payload[k] = el.value.trim();
        if (!payload.id) delete payload.id;
        const saved = await rpc('admin_save_employee', { p: payload }) as Emp;
        for (const [p, sel] of Object.entries(roleSel)) {
          const cur = access.find((a) => a.employee_id === saved.id && a.platform === p)?.role ?? '';
          if (sel.value !== cur) await rpc('admin_set_access', { p_employee: saved.id, p_platform: p, p_role: sel.value || null });
        }
        toast(t('saved'));
        dlg.close(); dlg.remove();
        await load(); render();
      },
    },
      h('h2', null, e ? t('edit') : t('add')),
      h('div', { class: 'row' }, h('label', null, t('name'), f.full_name), h('label', null, t('nameTh'), f.full_name_th)),
      h('div', { class: 'row' }, h('label', null, t('email'), f.email), h('label', null, t('empNo'), f.employee_no)),
      h('div', { class: 'row' }, h('label', null, t('position'), f.position), h('label', null, t('phone'), f.phone)),
      h('div', { class: 'row' }, h('label', null, t('unit'), f.unit_id), h('label', null, t('supervisor'), f.supervisor_id)),
      h('div', { class: 'row' }, h('label', null, t('status'), f.status), h('label', null, t('joined'), f.joined_on)),
      h('h2', null, t('access')),
      h('div', { class: 'row' }, Object.keys(PLATFORMS).map((p) => h('label', null, p, roleSel[p]))),
      h('div', { class: 'row' },
        h('button', { class: 'primary', type: 'submit' }, t('save')),
        e && !e.has_account && e.status !== 'left' ? h('button', { type: 'button', onclick: () => invite(e.email) }, t('invite')) : null,
        h('button', { type: 'button', onclick: () => { dlg.close(); dlg.remove(); } }, t('close')))));
  document.body.appendChild(dlg);
  dlg.showModal();
}

async function invite(email: string) {
  const { data, error } = await sb.functions.invoke('core-invite', { body: { email, redirectTo: location.origin + '/' } });
  if (error || (data && data.error)) { toast(errText(error || data.error), 'err'); return; }
  toast(t('inviteSent'));
}

// ---------- units ----------
function unitsView() {
  return h('div', { class: 'card' },
    h('div', { class: 'topbar' }, h('h2', null, `${t('units')} (${units.length})`), h('button', { class: 'primary', onclick: () => editUnit() }, t('add'))),
    h('ul', { class: 'list' }, units.map((u) => h('li', { class: 'row' },
      h('span', null, h('strong', null, u.code), ' ', lang === 'th' && u.name_th ? u.name_th : u.name,
        u.parent_id ? h('span', { class: 'muted small' }, ' · ' + (units.find((x) => x.id === u.parent_id)?.code ?? '')) : null),
      h('button', { class: 'actions', onclick: () => editUnit(u) }, t('edit'))))));
}

function editUnit(u?: Unit) {
  const code = h('input', { value: u?.code ?? '', required: true });
  const name = h('input', { value: u?.name ?? '', required: true });
  const nameTh = h('input', { value: u?.name_th ?? '' });
  const parent = h('select', null, opt('', t('none'), !u?.parent_id), units.filter((x) => x.id !== u?.id).map((x) => opt(x.id, x.code, x.id === u?.parent_id)));
  const dlg = h('dialog', null, h('form', {
    onsubmit: async (ev: Event) => {
      ev.preventDefault();
      await rpc('admin_save_unit', { p: { id: u?.id, code: code.value.trim(), name: name.value.trim(), name_th: nameTh.value.trim() || null, parent_id: parent.value, active: true } });
      dlg.close(); dlg.remove(); toast(t('saved')); await load(); render();
    },
  }, h('h2', null, u ? t('edit') : t('add')),
    h('div', { class: 'row' }, h('label', null, t('code'), code), h('label', null, t('unit'), parent)),
    h('div', { class: 'row' }, h('label', null, t('name'), name), h('label', null, t('nameTh'), nameTh)),
    h('div', { class: 'row' }, h('button', { class: 'primary' }, t('save')), h('button', { type: 'button', onclick: () => { dlg.close(); dlg.remove(); } }, t('close')))));
  document.body.appendChild(dlg); dlg.showModal();
}

// ---------- sites ----------
function sitesView() {
  const box = h('div', { class: 'card' },
    h('div', { class: 'topbar' }, h('h2', null, `${t('sites')} (${sites.length})`), h('button', { class: 'primary', onclick: () => editSite() }, t('add'))),
    h('ul', { class: 'list' }, sites.map((s) => h('li', { class: 'row' },
      h('span', null, h('strong', null, s.code), ' ', s.name, h('div', { class: 'muted small' },
        s.lat != null ? `${s.lat.toFixed(5)}, ${s.lng?.toFixed(5)} · ${s.radius_m} m` : '—')),
      h('button', { class: 'actions', onclick: () => editSite(s) }, t('edit'))))));
  return box;
}

async function editSite(s?: Site) {
  const code = h('input', { value: s?.code ?? '', required: true });
  const name = h('input', { value: s?.name ?? '', required: true });
  const nameTh = h('input', { value: s?.name_th ?? '' });
  const lat = h('input', { type: 'number', step: 'any', value: s?.lat ?? '' });
  const lng = h('input', { type: 'number', step: 'any', value: s?.lng ?? '' });
  const radius = h('input', { type: 'number', min: 20, max: 5000, value: s?.radius_m ?? 150 });
  const gate = h('p', { class: 'mono' }, '');
  const memberBox = h('div', null);
  if (s) {
    const codes = (await rpc('admin_site_codes', {})) as { site_id: string; gate_code: string }[];
    gate.textContent = codes.find((c) => c.site_id === s.id)?.gate_code ?? '';
    const { data } = await sb.from('employees').select('id, full_name, status').neq('status', 'left').order('full_name');
    const current = new Set<string>(await siteMembers(s.id));
    memberBox.replaceChildren(...(data ?? []).map((e: { id: string; full_name: string }) => h('label', { class: 'row' },
      h('input', { type: 'checkbox', checked: current.has(e.id), onchange: async (ev: Event) => {
        await rpc('admin_set_site_member', { p_site: s.id, p_employee: e.id, p_member: (ev.target as HTMLInputElement).checked });
      } }), e.full_name)));
  }
  const dlg = h('dialog', null, h('form', {
    onsubmit: async (ev: Event) => {
      ev.preventDefault();
      await rpc('admin_save_site', { p: { id: s?.id, code: code.value.trim(), name: name.value.trim(), name_th: nameTh.value.trim(),
        lat: lat.value, lng: lng.value, radius_m: radius.value, active: true } });
      dlg.close(); dlg.remove(); toast(t('saved')); await load(); render();
    },
  }, h('h2', null, s ? t('edit') : t('add')),
    h('div', { class: 'row' }, h('label', null, t('code'), code), h('label', null, t('radius'), radius)),
    h('div', { class: 'row' }, h('label', null, t('name'), name), h('label', null, t('nameTh'), nameTh)),
    h('div', { class: 'row' }, h('label', null, t('lat'), lat), h('label', null, t('lng'), lng)),
    h('button', { type: 'button', class: 'link', onclick: () => navigator.geolocation.getCurrentPosition((p) => {
      lat.value = p.coords.latitude.toFixed(6); lng.value = p.coords.longitude.toFixed(6);
    }, (err) => toast(err.message, 'err'), { enableHighAccuracy: true, timeout: 15000 }) }, t('useMyLocation')),
    s ? h('div', null, h('h2', null, t('gateCode')), gate,
      h('button', { type: 'button', onclick: async () => { gate.textContent = (await rpc('admin_new_gate_code', { p_site: s.id })) as string; } }, t('newCode')),
      h('h2', null, t('members')), memberBox) : null,
    h('div', { class: 'row' }, h('button', { class: 'primary' }, t('save')), h('button', { type: 'button', onclick: () => { dlg.close(); dlg.remove(); } }, t('close')))));
  document.body.appendChild(dlg); dlg.showModal();
}

async function siteMembers(siteId: string): Promise<string[]> {
  const { data, error } = await sb.rpc('admin_site_members', { p_site: siteId });
  if (error) { toast(errText(error), 'err'); return []; }
  return (data as { employee_id: string }[]).map((r) => r.employee_id);
}

start().catch((e) => mount(root, h('div', { class: 'card' }, errText(e), h('button', { onclick: () => location.reload() }, t('retry')))));
