import '../../packages/shared/fonts';
import '../../packages/shared/styles.css';
import { sb, whoami, errText, type Whoami } from '../../packages/shared/supabase';
import { requireSession, ensureMfa, notice } from '../../packages/shared/auth';
import { h, mount, toast } from '../../packages/shared/ui';
import { t, lang } from '../../packages/shared/i18n';
import { shell, card, field, sheet } from '../../packages/shared/shell';
import { navGroups } from '../../packages/shared/nav';

type Unit = { id: string; code: string; name: string; name_th: string | null; parent_id: string | null; active: boolean };
type Emp = { id: string; employee_no: string | null; full_name: string; full_name_th: string | null; email: string; phone: string | null;
  unit_id: string | null; position: string | null; supervisor_id: string | null; status: string; joined_on: string | null; has_account: boolean };
type Acc = { employee_id: string; platform: string; role: string };
type Site = { id: string; code: string; name: string; name_th: string | null; lat: number | null; lng: number | null; radius_m: number; active: boolean };

const root = document.getElementById('app')!;
let me: Whoami;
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
  me = await whoami();
  if (!me.access.admin) { notice(root, t('admin'), t('notLinked'), h('a', { class: 'go', href: '../' }, '← ' + t('appName'))); return; }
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

const opt = (value: string, label: string, selected: boolean) => h('option', { value, selected: selected || undefined }, label);
const statusPill = (s: string) => h('span', { class: `pill ${s === 'active' ? 'grn' : s === 'invited' ? 'amb' : ''}` },
  t(s === 'left' ? 'leftStatus' : (s as 'active' | 'invited')));

async function rpc(fn: string, args: Record<string, unknown>) {
  const { data, error } = await sb.rpc(fn, args);
  if (error) { toast(errText(error), 'err'); throw error; }
  return data;
}

function render() {
  const addBtn = h('button', { class: 'btn p', onclick: () => (tab === 'employees' ? editEmployee() : tab === 'units' ? editUnit() : editSite()) }, '+ ' + t('add'));
  const view = shell({
    root, active: 'admin', groups: navGroups(me, '../'), title: t(tab), crumb: t('admin'), user: me.employee?.email ?? '',
    acts: [addBtn], onLang: render, tab,
    tabs: (['employees', 'units', 'sites'] as const).map((k) => ({ key: k, label: t(k), onclick: () => { tab = k; render(); } })),
  });
  mount(view, tab === 'employees' ? employeesView() : tab === 'units' ? unitsView() : sitesView());
}

// ---------- employees ----------
function employeesView() {
  const unitName = (id: string | null) => units.find((u) => u.id === id)?.code ?? '';
  const accOf = (id: string) => access.filter((a) => a.employee_id === id);
  const counts = { active: emps.filter((e) => e.status === 'active').length, invited: emps.filter((e) => e.status === 'invited').length };
  return [
    h('div', { class: 'kpis' },
      h('div', { class: 'kpi grn' }, h('div', { class: 'v' }, counts.active), h('div', { class: 'l' }, t('active'))),
      h('div', { class: 'kpi amb' }, h('div', { class: 'v' }, counts.invited), h('div', { class: 'l' }, t('invited'))),
      h('div', { class: 'kpi' }, h('div', { class: 'v' }, sites.length), h('div', { class: 'l' }, t('sites')))),
    card(`${t('employees')} (${emps.length})`, emps.length ? h('div', { class: 'tw' }, h('table', { class: 't' },
      h('thead', null, h('tr', null, h('th', null, t('name')), h('th', null, t('unit')), h('th', null, t('position')), h('th', null, t('status')), h('th', null, t('access')))),
      h('tbody', null, emps.map((e) => h('tr', { class: 'r', onclick: () => editEmployee(e) },
        h('td', null, h('div', { class: 'b' }, e.full_name), h('div', { class: 'mut xs' }, e.email)),
        h('td', null, h('span', { class: 'ref' }, unitName(e.unit_id))),
        h('td', { class: 'sm' }, e.position ?? ''),
        h('td', null, statusPill(e.status)),
        h('td', null, h('div', { class: 'row' }, accOf(e.id).map((a) => h('span', { class: 'pill acc' }, `${a.platform} · ${a.role}`))))))))) :
      h('div', { class: 'empty' }, t('nothing')), { flush: true }),
  ];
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
    unit_id: h('select', null, opt('', t('none'), !e?.unit_id), units.map((u) => opt(u.id, `${u.code} · ${u.name}`, u.id === e?.unit_id))),
    supervisor_id: h('select', null, opt('', t('none'), !e?.supervisor_id),
      emps.filter((x) => x.id !== e?.id && x.status !== 'left').map((x) => opt(x.id, x.full_name, x.id === e?.supervisor_id))),
    status: h('select', null, ['invited', 'active', 'left'].map((s) => opt(s, t(s === 'left' ? 'leftStatus' : (s as 'active' | 'invited')), (e?.status ?? 'invited') === s))),
  };
  const roleSel: Record<string, HTMLSelectElement> = {};
  for (const [p, roles] of Object.entries(PLATFORMS)) {
    const cur = access.find((a) => a.employee_id === e?.id && a.platform === p)?.role ?? '';
    roleSel[p] = h('select', null, opt('', '—', !cur), roles.map((r) => opt(r, r, r === cur)));
  }
  const { close } = sheet(e ? `${t('edit')} · ${e.full_name}` : `${t('add')} · ${t('employees')}`, [
    h('div', { class: 'fg' },
      field(t('name'), f.full_name), field(t('nameTh'), f.full_name_th),
      field(t('email'), f.email), field(t('empNo'), f.employee_no),
      field(t('position'), f.position), field(t('phone'), f.phone),
      field(t('unit'), f.unit_id), field(t('supervisor'), f.supervisor_id),
      field(t('status'), f.status), field(t('joined'), f.joined_on)),
    h('div', { class: 'dsec' }, t('access')),
    h('div', { class: 'fg' }, Object.keys(PLATFORMS).map((p) => field(p, roleSel[p]))),
  ], [
    e && !e.has_account && e.status !== 'left' ? h('button', { type: 'button', class: 'btn', onclick: () => invite(e.email) }, t('invite')) : null,
    h('button', { type: 'submit', class: 'btn p' }, t('save')),
  ] as Node[], async () => {
    const payload: Record<string, string> = { id: e?.id ?? '' };
    for (const [k, el] of Object.entries(f)) payload[k] = el.value.trim();
    if (!payload.id) delete payload.id;
    const saved = await rpc('admin_save_employee', { p: payload }) as Emp;
    for (const [p, sel] of Object.entries(roleSel)) {
      const cur = access.find((a) => a.employee_id === saved.id && a.platform === p)?.role ?? '';
      if (sel.value !== cur) await rpc('admin_set_access', { p_employee: saved.id, p_platform: p, p_role: sel.value || null });
    }
    toast(t('saved')); close();
    await load(); render();
  });
}

async function invite(email: string) {
  const { data, error } = await sb.functions.invoke('core-invite', { body: { email } });
  if (error || (data && data.error)) { toast(errText(error || data.error), 'err'); return; }
  toast(t('inviteSent'));
}

// ---------- units ----------
function unitsView() {
  return card(`${t('units')} (${units.length})`, units.length ? h('div', { class: 'tw' }, h('table', { class: 't' },
    h('thead', null, h('tr', null, h('th', null, t('code')), h('th', null, t('name')), h('th', null, t('unit')))),
    h('tbody', null, units.map((u) => h('tr', { class: 'r', onclick: () => editUnit(u) },
      h('td', null, h('span', { class: 'ref' }, u.code)),
      h('td', null, lang === 'th' && u.name_th ? u.name_th : u.name),
      h('td', { class: 'mut sm' }, units.find((x) => x.id === u.parent_id)?.code ?? '')))))) :
    h('div', { class: 'empty' }, t('nothing')), { flush: true });
}

function editUnit(u?: Unit) {
  const code = h('input', { value: u?.code ?? '', required: true });
  const name = h('input', { value: u?.name ?? '', required: true });
  const nameTh = h('input', { value: u?.name_th ?? '' });
  const parent = h('select', null, opt('', t('none'), !u?.parent_id), units.filter((x) => x.id !== u?.id).map((x) => opt(x.id, x.code, x.id === u?.parent_id)));
  const { close } = sheet(u ? `${t('edit')} · ${u.code}` : `${t('add')} · ${t('units')}`, [
    h('div', { class: 'fg' }, field(t('code'), code), field(t('unit'), parent), field(t('name'), name), field(t('nameTh'), nameTh)),
  ], [h('button', { type: 'submit', class: 'btn p' }, t('save'))], async () => {
    await rpc('admin_save_unit', { p: { id: u?.id, code: code.value.trim(), name: name.value.trim(), name_th: nameTh.value.trim() || null, parent_id: parent.value, active: true } });
    close(); toast(t('saved')); await load(); render();
  });
}

// ---------- sites ----------
function sitesView() {
  return card(`${t('sites')} (${sites.length})`, sites.length ? h('div', { class: 'tw' }, h('table', { class: 't' },
    h('thead', null, h('tr', null, h('th', null, t('code')), h('th', null, t('name')), h('th', null, `${t('lat')}, ${t('lng')}`), h('th', null, t('radius')))),
    h('tbody', null, sites.map((s) => h('tr', { class: 'r', onclick: () => editSite(s) },
      h('td', null, h('span', { class: 'ref' }, s.code)),
      h('td', null, lang === 'th' && s.name_th ? s.name_th : s.name),
      h('td', { class: 'mono sm' }, s.lat != null ? `${s.lat.toFixed(5)}, ${s.lng?.toFixed(5)}` : '—'),
      h('td', { class: 'mono sm' }, s.radius_m)))))) :
    h('div', { class: 'empty' }, t('nothing')), { flush: true });
}

async function editSite(s?: Site) {
  const code = h('input', { value: s?.code ?? '', required: true });
  const name = h('input', { value: s?.name ?? '', required: true });
  const nameTh = h('input', { value: s?.name_th ?? '' });
  const lat = h('input', { type: 'number', step: 'any', value: s?.lat ?? '' });
  const lng = h('input', { type: 'number', step: 'any', value: s?.lng ?? '' });
  const radius = h('input', { type: 'number', min: 20, max: 5000, value: s?.radius_m ?? 150 });
  const gate = h('span', { class: 'ref' }, '');
  const memberBox = h('div', { class: 'checks' });
  if (s) {
    const codes = (await rpc('admin_site_codes', {})) as { site_id: string; gate_code: string }[];
    gate.textContent = codes.find((c) => c.site_id === s.id)?.gate_code ?? '';
    const current = new Set<string>(await siteMembers(s.id));
    memberBox.replaceChildren(...emps.filter((e) => e.status !== 'left').map((e) => h('label', null,
      h('input', { type: 'checkbox', checked: current.has(e.id), onchange: async (ev: Event) => {
        await rpc('admin_set_site_member', { p_site: s.id, p_employee: e.id, p_member: (ev.target as HTMLInputElement).checked });
      } }), e.full_name)));
  }
  const { close } = sheet(s ? `${t('edit')} · ${s.code}` : `${t('add')} · ${t('sites')}`, [
    h('div', { class: 'fg' },
      field(t('code'), code), field(t('radius'), radius),
      field(t('name'), name), field(t('nameTh'), nameTh),
      field(t('lat'), lat), field(t('lng'), lng)),
    h('button', { type: 'button', class: 'lnk', onclick: () => navigator.geolocation.getCurrentPosition((p) => {
      lat.value = p.coords.latitude.toFixed(6); lng.value = p.coords.longitude.toFixed(6);
    }, (err) => toast(err.message, 'err'), { enableHighAccuracy: true, timeout: 15000 }) }, t('useMyLocation')),
    s ? h('div', null,
      h('div', { class: 'dsec' }, t('gateCode')),
      h('div', { class: 'row' }, gate, h('button', { type: 'button', class: 'btn sm', onclick: async () => { gate.textContent = (await rpc('admin_new_gate_code', { p_site: s.id })) as string; } }, t('newCode'))),
      h('div', { class: 'dsec' }, t('members')), memberBox) : null,
  ] as Node[], [h('button', { type: 'submit', class: 'btn p' }, t('save'))], async () => {
    await rpc('admin_save_site', { p: { id: s?.id, code: code.value.trim(), name: name.value.trim(), name_th: nameTh.value.trim(),
      lat: lat.value, lng: lng.value, radius_m: radius.value, active: true } });
    close(); toast(t('saved')); await load(); render();
  });
}

async function siteMembers(siteId: string): Promise<string[]> {
  const { data, error } = await sb.rpc('admin_site_members', { p_site: siteId });
  if (error) { toast(errText(error), 'err'); return []; }
  return (data as { employee_id: string }[]).map((r) => r.employee_id);
}

start().catch((e) => mount(root, h('div', { class: 'auth' }, h('div', { class: 'box' }, errText(e), h('button', { class: 'go', onclick: () => location.reload() }, t('retry'))))));
