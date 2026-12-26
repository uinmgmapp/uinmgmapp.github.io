import '../../packages/shared/fonts';
import '../../packages/shared/styles.css';
import { sb, whoami, errText, type Whoami } from '../../packages/shared/supabase';
import { requireSession, ensureMfa, notice } from '../../packages/shared/auth';
import { h, mount, toast, fmtDateTime } from '../../packages/shared/ui';
import { t, lang } from '../../packages/shared/i18n';
import { shell, card, field, sheet } from '../../packages/shared/shell';
import { navGroups } from '../../packages/shared/nav';
import { licencesView, licencesTitle } from './licences';
import { billingView, billingTitle } from './billing';
import { type Key } from '../../packages/shared/i18n';

type Unit = { id: string; code: string; name: string; name_th: string | null; parent_id: string | null; active: boolean;
  email: string | null; description: string | null; doc_code: string | null };
type Emp = { id: string; employee_no: string | null; full_name: string; full_name_th: string | null; email: string; phone: string | null;
  unit_id: string | null; position: string | null; supervisor_id: string | null; status: string; joined_on: string | null; has_account: boolean };
type Acc = { employee_id: string; platform: string; role: string };
type Site = { id: string; code: string; name: string; name_th: string | null; lat: number | null; lng: number | null; radius_m: number; active: boolean;
  unit_id: string | null; site_type: string | null; status: string; address: string | null; province: string | null; postcode: string | null; country: string | null };

// Same lists eGRC uses, so both apps show the same choices.
const SITE_TYPES = ['Head office', 'Branch office', 'Data centre', 'Co-location / DR site', 'Warehouse', 'Factory / plant', 'Retail outlet', 'Remote / satellite office', 'Other'];
const SITE_STATUS: [string, 'stActive' | 'stPlanned' | 'stRenovation' | 'stClosed'][] = [['Active', 'stActive'], ['Planned', 'stPlanned'], ['Under renovation', 'stRenovation'], ['Closed', 'stClosed']];

const root = document.getElementById('app')!;
let me: Whoami;
const TABS = ['employees', 'units', 'sites', 'plans', 'jobs', 'fieldapp', 'devices', 'licences', 'billing', 'data'] as const;
let tab: typeof TABS[number] = (TABS as readonly string[]).includes(location.hash.slice(1)) ? location.hash.slice(1) as typeof TABS[number] : 'employees';
let units: Unit[] = [], emps: Emp[] = [], access: Acc[] = [], sites: Site[] = [];
type Asset = { id: string; code: string; name: string; name_th: string | null; category: string; site_id: string | null; site_name: string | null;
  location: string | null; make: string | null; model: string | null; serial_no: string | null; installed_on: string | null;
  criticality: string; status: string; notes: string | null };
type CItem = { key: string; label: string; label_th?: string; kind: 'check' | 'number' | 'text' | 'choice'; required?: boolean; unit?: string; options?: string[] };
type Checklist = { id: string; name: string; name_th: string | null; items: CItem[]; active: boolean };
type Plan = { id: string; code: string; name: string; name_th: string | null; asset_id: string | null; asset_code: string | null; asset_name: string | null;
  site_id: string | null; site_name: string | null; checklist_id: string | null; checklist_name: string | null; every_n: number; every_unit: string;
  next_due: string; lead_days: number; assignee_id: string | null; assignee_name: string | null; priority: string; active: boolean };
type Job = { id: string; ref: string; kind: string; status: string; priority: string; title: string; site_name: string | null; asset_code: string | null;
  due_on: string | null; assignee_name: string | null; completed_at: string | null; verified_at: string | null; updated_at: string };
let assets: Asset[] = [], checklists: Checklist[] = [], plans: Plan[] = [], jobs: Job[] = [];
let settings: Record<string, unknown> = {};

// Platforms and the roles each one knows about in phase 1.
const PLATFORMS: Record<string, string[]> = {
  portal: ['member', 'grc'],
  field: ['technician', 'supervisor'],
  admin: ['admin'],
  hr: ['member'],
  it: ['member'],
  facility: ['member'],
  bizdev: ['sales', 'implementation', 'salesadmin', 'head'],
  training: ['admin', 'trainer'],
  projects: ['admin', 'salesadmin', 'member'],
  procurement: ['admin', 'accounting', 'viewer'],
  suppliers: ['admin', 'manager', 'viewer'],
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
  const since = new Date(Date.now() - 30 * 864e5).toISOString();
  const [u, e, a, s, as, cl, pl, jb] = await Promise.all([
    sb.from('units').select('*').order('code'),
    sb.from('employees').select('*').order('full_name'),
    sb.from('access').select('employee_id, platform, role'),
    sb.from('sites').select('*').order('code'),
    sb.from('assets').select('*').order('code'),
    sb.from('checklists').select('*').order('name'),
    sb.from('pm_plans').select('*').order('next_due'),
    sb.from('work_orders').select('id, ref, kind, status, priority, title, site_name, asset_code, due_on, assignee_name, completed_at, verified_at, updated_at')
      .or(`status.in.(open,in_progress,on_hold,done),updated_at.gte.${since}`).order('created_at', { ascending: false }).limit(500),
  ]);
  for (const r of [u, e, a, s, as, cl, pl, jb]) if (r.error) throw r.error;
  const st = await sb.rpc('field_settings');
  settings = (st.data ?? {}) as Record<string, unknown>;
  units = u.data as Unit[]; emps = e.data as Emp[]; access = a.data as Acc[]; sites = s.data as Site[];
  assets = as.data as Asset[]; checklists = cl.data as Checklist[]; plans = pl.data as Plan[]; jobs = jb.data as Job[];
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
  const addBtn = h('button', { class: 'btn p', onclick: () => (tab === 'employees' ? editEmployee() : tab === 'units' ? editUnit() : tab === 'sites' ? editSite()
    : tab === 'plans' ? editPlan() : newJob()) }, '+ ' + (tab === 'jobs' ? t('newJob') : t('add')));
  if (tab === 'fieldapp' || tab === 'devices' || tab === 'plans' || tab === 'jobs' || tab === 'data' || tab === 'licences' || tab === 'billing') addBtn.hidden = true;
  const view = shell({
    root, active: 'admin', groups: navGroups(me, '../'), brand: t('tileAdmin'), title: tab === 'billing' ? billingTitle() : tab === 'licences' ? licencesTitle() : tab === 'fieldapp' ? t('tileField') : tab === 'devices' ? t('devices') : tab === 'data' ? t('clearData') : t(tab), crumb: t('admin'), user: me.employee?.email ?? '',
    acts: [addBtn], onLang: render, tab,
    tabs: TABS.map((k) => ({ key: k, label: k === 'billing' ? billingTitle() : k === 'licences' ? licencesTitle() : k === 'fieldapp' ? t('tileField') : k === 'devices' ? t('devices') : k === 'data' ? t('clearData') : t(k), onclick: () => { tab = k; history.replaceState(null, '', '#' + k); render(); } })),
  });
  mount(view, tab === 'employees' ? employeesView() : tab === 'units' ? unitsView() : tab === 'sites' ? sitesView()
    : tab === 'plans' || tab === 'jobs' ? movedView() : tab === 'devices' ? devicesView() : tab === 'billing' ? billingView(root, () => render()) : tab === 'licences' ? licencesView(root, async () => { me = await whoami(); render(); }) : tab === 'data' ? clearView() : fieldAppView());
}

// ---------- employees ----------
function employeesView() {
  const unitName = (id: string | null) => units.find((u) => u.id === id)?.code ?? '';
  const accOf = (id: string) => access.filter((a) => a.employee_id === id);
  const counts = { active: emps.filter((e) => e.status === 'active').length, invited: emps.filter((e) => e.status === 'invited').length };
  return [
    h('div', { class: 'banner row' }, h('span', { class: 'grow' }, t('hrMoved')), h('a', { class: 'btn sm', href: '../hr/' }, t('tileHr'))),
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
// Units in tree order, each with its depth, so the list reads like an org chart.
function unitTree(): { u: Unit; d: number }[] {
  const out: { u: Unit; d: number }[] = []; const seen = new Set<string>();
  const walk = (pid: string | null, d: number) => {
    for (const u of units.filter((x) => x.parent_id === pid).sort((x, y) => x.code.localeCompare(y.code))) {
      if (seen.has(u.id) || d > 20) continue; seen.add(u.id); out.push({ u, d }); walk(u.id, d + 1);
    }
  };
  walk(null, 0);
  for (const u of units) if (!seen.has(u.id)) out.push({ u, d: 0 });
  return out;
}

// The page's security policy blocks style attributes, so indent through the style object.
function indent<T extends HTMLElement>(el: T, depth: number): T { el.style.paddingLeft = `${depth * 16}px`; return el; }

function syncCard() {
  const msg = h('div', { class: 'sm mut' }, t('loading'));
  sb.rpc('admin_egrc_sync_status').then(({ data, error }) => {
    if (error) { msg.textContent = errText(error); return; }
    const d = data as { sent: number; failed: number };
    msg.textContent = d.failed > 0 ? t('egrcSyncFail') : d.sent > 0 ? t('egrcSyncOk') : t('egrcSyncNone');
    if (d.failed > 0) msg.className = 'sm bad';
  });
  const evMsg = h('div', { class: 'sm mut' });
  sb.rpc('admin_egrc_event_status').then(({ data, error }) => {
    if (error) return;
    const d = data as { waiting: number; sent_today: number };
    evMsg.textContent = `${t('fieldEvents')}: ${d.sent_today} ${t('sentToday')}${d.waiting ? ` · ${d.waiting} ${t('waiting')}` : ''}`;
    if (d.waiting > 0) evMsg.className = 'sm bad';
  });
  return card(t('egrcSync'), h('div', null, h('p', { class: 'sm' }, t('syncNote')), msg, evMsg), {
    acts: [h('button', { class: 'btn sm', onclick: async () => { await rpc('admin_resend_to_egrc', {}); toast(t('resent')); render(); } }, t('resendAll'))],
  });
}

function unitsView() {
  const tree = unitTree();
  return [syncCard(), card(`${t('units')} (${units.length})`, units.length ? h('div', { class: 'tw' }, h('table', { class: 't' },
    h('thead', null, h('tr', null, h('th', null, t('code')), h('th', null, t('name')), h('th', null, t('docCode')), h('th', null, t('unitEmail')))),
    h('tbody', null, tree.map(({ u, d }) => h('tr', { class: 'r', onclick: () => editUnit(u) },
      h('td', null, h('span', { class: 'ref' }, u.code)),
      h('td', null, indent(h('span', null, lang === 'th' && u.name_th ? u.name_th : u.name), d)),
      h('td', { class: 'mono sm' }, u.doc_code ?? ''),
      h('td', { class: 'sm mut' }, u.email ?? '')))))) :
    h('div', { class: 'empty' }, t('nothing')), { flush: true })];
}

function editUnit(u?: Unit) {
  const code = h('input', { value: u?.code ?? '', required: true });
  const name = h('input', { value: u?.name ?? '', required: true });
  const nameTh = h('input', { value: u?.name_th ?? '' });
  const email = h('input', { type: 'email', value: u?.email ?? '' });
  const docCode = h('input', { value: u?.doc_code ?? '' });
  const desc = h('textarea', { rows: 3 }, u?.description ?? '');
  const parent = h('select', null, opt('', t('none'), !u?.parent_id),
    unitTree().filter(({ u: x }) => x.id !== u?.id).map(({ u: x, d }) => opt(x.id, `${'\u00a0\u00a0'.repeat(d)}${x.code} · ${x.name}`, x.id === u?.parent_id)));
  const { close } = sheet(u ? `${t('edit')} · ${u.code}` : `${t('add')} · ${t('units')}`, [
    h('div', { class: 'fg' }, field(t('code'), code), field(t('parentUnit'), parent), field(t('name'), name), field(t('nameTh'), nameTh),
      field(t('unitEmail'), email), field(t('docCode'), docCode), field(t('description'), desc, { full: true })),
  ], [h('button', { type: 'submit', class: 'btn p' }, t('save'))], async () => {
    await rpc('admin_save_unit', { p: { id: u?.id, code: code.value.trim(), name: name.value.trim(), name_th: nameTh.value.trim() || null,
      parent_id: parent.value, active: u?.active ?? true, email: email.value.trim(), doc_code: docCode.value.trim(), description: desc.value.trim() } });
    close(); toast(t('saved')); await load(); render();
  });
}

// ---------- sites ----------
const statusOf = (st: string) => h('span', { class: `pill ${st === 'Active' ? 'grn' : st === 'Closed' ? '' : 'amb'}` }, t(SITE_STATUS.find((x) => x[0] === st)?.[1] ?? 'stActive'));

function sitesView() {
  return [syncCard(), card(`${t('sites')} (${sites.length})`, sites.length ? h('div', { class: 'tw' }, h('table', { class: 't' },
    h('thead', null, h('tr', null, h('th', null, t('code')), h('th', null, t('name')), h('th', null, t('unit')), h('th', null, t('status')), h('th', null, t('fence')))),
    h('tbody', null, sites.map((s) => h('tr', { class: 'r', onclick: () => editSite(s) },
      h('td', null, h('span', { class: 'ref' }, s.code)),
      h('td', null, h('div', null, lang === 'th' && s.name_th ? s.name_th : s.name), h('div', { class: 'mut xs' }, s.site_type ?? '')),
      h('td', { class: 'sm' }, units.find((u) => u.id === s.unit_id)?.name ?? ''),
      h('td', null, statusOf(s.status)),
      h('td', { class: 'mono sm' }, s.lat != null ? `${s.radius_m} m` : '—')))))) :
    h('div', { class: 'empty' }, t('nothing')), { flush: true })];
}

async function editSite(s?: Site) {
  const code = h('input', { value: s?.code ?? '', required: s ? true : undefined, placeholder: s ? '' : 'SITE-' + String(Math.max(0, ...sites.map((x) => +(x.code.match(/^SITE-(\d+)$/)?.[1] ?? 0))) + 1).padStart(3, '0') });
  const name = h('input', { value: s?.name ?? '', required: true });
  const nameTh = h('input', { value: s?.name_th ?? '' });
  const lat = h('input', { type: 'number', step: 'any', value: s?.lat ?? '' });
  const lng = h('input', { type: 'number', step: 'any', value: s?.lng ?? '' });
  const radius = h('input', { type: 'number', min: 20, max: 5000, value: s?.radius_m ?? 150 });
  const unit = h('select', null, opt('', t('none'), !s?.unit_id), unitTree().map(({ u, d }) => opt(u.id, `${'\u00a0\u00a0'.repeat(d)}${u.code} · ${u.name}`, u.id === s?.unit_id)));
  const stype = h('select', null, opt('', t('none'), !s?.site_type), SITE_TYPES.map((x) => opt(x, x, x === s?.site_type)));
  const status = h('select', null, SITE_STATUS.map(([v, k]) => opt(v, t(k), v === (s?.status ?? 'Active'))));
  const address = h('textarea', { rows: 2 }, s?.address ?? '');
  const province = h('input', { value: s?.province ?? '' });
  const postcode = h('input', { value: s?.postcode ?? '' });
  const country = h('input', { value: s?.country ?? 'Thailand' });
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
      field(t('code'), code), field(t('status'), status),
      field(t('name'), name), field(t('nameTh'), nameTh),
      field(t('siteType'), stype), field(t('unit'), unit),
      field(t('address'), address, { full: true }),
      field(t('province'), province), field(t('postcode'), postcode), field(t('country'), country)),
    h('div', { class: 'dsec' }, t('fence')),
    h('div', { class: 'fg' }, field(t('lat'), lat), field(t('lng'), lng), field(t('radius'), radius)),
    h('button', { type: 'button', class: 'lnk', onclick: () => navigator.geolocation.getCurrentPosition((p) => {
      lat.value = p.coords.latitude.toFixed(6); lng.value = p.coords.longitude.toFixed(6);
    }, (err) => toast(err.message, 'err'), { enableHighAccuracy: true, timeout: 15000 }) }, t('useMyLocation')),
    s ? h('div', null,
      h('div', { class: 'dsec' }, t('gateCode')),
      h('div', { class: 'row' }, gate, h('button', { type: 'button', class: 'btn sm', onclick: async () => { gate.textContent = (await rpc('admin_new_gate_code', { p_site: s.id })) as string; } }, t('newCode'))),
      h('div', { class: 'dsec' }, t('members')), memberBox) : null,
  ] as Node[], [h('button', { type: 'submit', class: 'btn p' }, t('save'))], async () => {
    await rpc('admin_save_site', { p: { id: s?.id, code: code.value.trim(), name: name.value.trim(), name_th: nameTh.value.trim(),
      lat: lat.value, lng: lng.value, radius_m: radius.value, unit_id: unit.value, site_type: stype.value, status: status.value,
      address: address.value.trim(), province: province.value.trim(), postcode: postcode.value.trim(), country: country.value.trim() } });
    close(); toast(t('saved')); await load(); render();
  });
}

async function siteMembers(siteId: string): Promise<string[]> {
  const { data, error } = await sb.rpc('admin_site_members', { p_site: siteId });
  if (error) { toast(errText(error), 'err'); return []; }
  return (data as { employee_id: string }[]).map((r) => r.employee_id);
}

// ---------- assets ----------
// Assets are added and changed in the Assets platform (/assets/); PM plans below still pick from them.
const siteOpts = (sel?: string | null) => [opt('', t('none'), !sel), ...sites.map((x) => opt(x.id, `${x.code} · ${x.name}`, x.id === sel))];

// ---------- maintenance moved to Facility ----------
function movedView() {
  return h('div', { class: 'banner info row' }, h('span', { class: 'grow' }, t('facMoved')),
    h('a', { class: 'btn sm', href: `../facility/#${tab}` }, t('tileFac')));
}

// ---------- PM plans and checklists ----------
const everyKey = (u: string) => ({ day: 'unitDay', week: 'unitWeek', month: 'unitMonth', year: 'unitYear' } as Record<string, Key>)[u] ?? 'unitMonth';
const prioKey = (p: string) => ({ low: 'pLow', normal: 'pNormal', high: 'pHigh', urgent: 'pUrgent' } as Record<string, Key>)[p] ?? 'pNormal';
const fieldPeople = () => emps.filter((e) => e.status === 'active' && access.some((x) => x.employee_id === e.id && x.platform === 'field'));

function plansView() {
  return [
    card(`${t('plans')} (${plans.length})`, plans.length ? h('div', { class: 'tw' }, h('table', { class: 't' },
      h('thead', null, h('tr', null, h('th', null, t('code')), h('th', null, t('name')), h('th', null, t('every')), h('th', null, t('nextDue')), h('th', null, t('assignee')))),
      h('tbody', null, plans.map((p) => h('tr', { class: 'r', onclick: () => editPlan(p) },
        h('td', null, h('span', { class: 'ref' }, p.code)),
        h('td', null, h('div', null, p.name), h('div', { class: 'mut xs' }, [p.asset_code, p.site_name, p.checklist_name].filter(Boolean).join(' · '))),
        h('td', { class: 'sm' }, `${p.every_n} ${t(everyKey(p.every_unit))}`),
        h('td', { class: 'mono sm' }, p.next_due),
        h('td', { class: 'sm' }, p.active ? (p.assignee_name ?? '') : h('span', { class: 'pill' }, '—'))))))) :
      h('div', { class: 'empty' }, t('nothing')), {
      flush: true,
      acts: [h('button', { class: 'btn sm', onclick: async () => { const n = await rpc('admin_run_pm', {}); toast(`${t('pmMade')}: ${n}`); await load(); render(); } }, t('runPm'))],
    }),
    card(`${t('checklists')} (${checklists.length})`, checklists.length ? h('ul', { class: 'list' }, checklists.map((c) => h('li', { class: 'r', onclick: () => editChecklist(c) },
      h('div', { class: 'grow' }, h('div', { class: 'b' }, c.name), h('div', { class: 'xs mut' }, `${c.items.length} ${t('items')}`))))) :
      h('div', { class: 'empty' }, t('nothing')), { flush: true, acts: [h('button', { class: 'btn sm', onclick: () => editChecklist() }, '+ ' + t('add'))] }),
  ];
}

function editPlan(p?: Plan) {
  const today = new Date().toISOString().slice(0, 10);
  const f = {
    code: h('input', { value: p?.code ?? '', required: true, autocapitalize: 'characters' }),
    name: h('input', { value: p?.name ?? '', required: true }),
    asset_id: h('select', null, opt('', t('none'), !p?.asset_id), assets.map((a) => opt(a.id, `${a.code} · ${a.name}`, a.id === p?.asset_id))),
    site_id: h('select', null, siteOpts(p?.asset_id ? null : p?.site_id)),
    checklist_id: h('select', null, opt('', t('none'), !p?.checklist_id), checklists.map((c) => opt(c.id, c.name, c.id === p?.checklist_id))),
    every_n: h('input', { type: 'number', min: 1, max: 366, value: p?.every_n ?? 1, required: true }),
    every_unit: h('select', null, ['day', 'week', 'month', 'year'].map((u) => opt(u, t(everyKey(u)), u === (p?.every_unit ?? 'month')))),
    next_due: h('input', { type: 'date', value: p?.next_due ?? today, required: true }),
    lead_days: h('input', { type: 'number', min: 0, max: 60, value: p?.lead_days ?? 3 }),
    assignee_id: h('select', null, opt('', t('none'), !p?.assignee_id), fieldPeople().map((e) => opt(e.id, e.full_name, e.id === p?.assignee_id))),
    priority: h('select', null, ['low', 'normal', 'high', 'urgent'].map((x) => opt(x, t(prioKey(x)), x === (p?.priority ?? 'normal')))),
  };
  const active = h('input', { type: 'checkbox', checked: p ? p.active : true });
  const { close } = sheet(p ? `${t('edit')} · ${p.code}` : `${t('add')} · ${t('plans')}`, [
    h('div', { class: 'fg' }, field(t('code'), f.code), field(t('name'), f.name), field(t('asset'), f.asset_id), field(t('site'), f.site_id),
      field(t('checklist'), f.checklist_id), field(t('priority'), f.priority), field(t('every'), f.every_n), field(' ', f.every_unit),
      field(t('nextDue'), f.next_due), field(t('leadDays'), f.lead_days), field(t('assignee'), f.assignee_id),
      h('label', { class: 'fl chkline' }, active, ' ', t('active'))),
  ], [h('button', { type: 'submit', class: 'btn p' }, t('save'))], async () => {
    const body: Record<string, unknown> = { id: p?.id ?? '', active: active.checked };
    for (const [k, el] of Object.entries(f)) body[k] = el.value.trim();
    if (!body.asset_id && !body.site_id) { toast(`${t('asset')} / ${t('site')}`, 'err'); return; }
    await rpc('admin_save_plan', { p: body });
    close(); toast(t('saved')); await load(); render();
  });
}

function editChecklist(c?: Checklist) {
  const name = h('input', { value: c?.name ?? '', required: true });
  const nameTh = h('input', { value: c?.name_th ?? '' });
  const rows = h('div', { class: 'items' });
  const kinds: [CItem['kind'], Key][] = [['check', 'kCheck'], ['number', 'kNumber'], ['text', 'kText'], ['choice', 'kChoice']];
  const addRow = (it?: CItem) => {
    const r = {
      label: h('input', { value: it?.label ?? '', placeholder: t('itemLabel'), required: true }),
      label_th: h('input', { value: it?.label_th ?? '', placeholder: t('nameTh') }),
      kind: h('select', null, kinds.map(([k, l]) => opt(k, t(l), k === (it?.kind ?? 'check')))),
      unit: h('input', { value: it?.unit ?? '', placeholder: t('unitOfMeasure') }),
      options: h('input', { value: (it?.options ?? []).join(', '), placeholder: t('options') }),
      required: h('input', { type: 'checkbox', checked: it ? it.required !== false : true }),
    };
    const row = h('div', { class: 'itemrow' }, r.label, r.label_th, r.kind, r.unit, r.options,
      h('label', { class: 'chkline' }, r.required, ' ', t('required')),
      h('button', { type: 'button', class: 'btn sm ghost', onclick: () => row.remove() }, '✕'));
    (row as HTMLElement & { data?: typeof r }).data = r;
    rows.appendChild(row);
  };
  (c?.items ?? []).forEach(addRow);
  if (!c) addRow();
  const { close } = sheet(c ? `${t('edit')} · ${c.name}` : `${t('add')} · ${t('checklists')}`, [
    h('div', { class: 'fg' }, field(t('name'), name), field(t('nameTh'), nameTh)),
    h('div', { class: 'dsec' }, t('items')), rows,
    h('button', { type: 'button', class: 'btn sm', onclick: () => addRow() }, '+ ' + t('addItem')),
  ], [h('button', { type: 'submit', class: 'btn p' }, t('save'))], async () => {
    const items: CItem[] = Array.from(rows.children).map((row, i) => {
      const r = (row as HTMLElement & { data: { [k: string]: HTMLInputElement | HTMLSelectElement } }).data;
      const kind = r.kind.value as CItem['kind'];
      const old = c?.items[i];
      const it: CItem = { key: old && old.label === r.label.value.trim() ? old.key : `i${Date.now().toString(36)}${i}`, label: r.label.value.trim(), kind,
        required: (r.required as HTMLInputElement).checked };
      if (r.label_th.value.trim()) it.label_th = r.label_th.value.trim();
      if (kind === 'number' && r.unit.value.trim()) it.unit = r.unit.value.trim();
      if (kind === 'choice') it.options = r.options.value.split(',').map((x) => x.trim()).filter(Boolean);
      return it;
    });
    await rpc('admin_save_checklist', { p: { id: c?.id ?? '', name: name.value.trim(), name_th: nameTh.value.trim(), items, active: true } });
    close(); toast(t('saved')); await load(); render();
  });
}

// ---------- jobs ----------
const woKey = (st: string) => `wo_${st}` as Key;
function jobsView() {
  const open = jobs.filter((j) => ['open', 'in_progress', 'on_hold', 'done'].includes(j.status));
  const closed = jobs.filter((j) => !open.includes(j));
  const table = (rows: Job[]) => h('div', { class: 'tw' }, h('table', { class: 't' },
    h('thead', null, h('tr', null, h('th', null, 'Ref'), h('th', null, t('title')), h('th', null, t('assignee')), h('th', null, t('dueOn')), h('th', null, t('status')), h('th', null, ''))),
    h('tbody', null, rows.map((j) => h('tr', null,
      h('td', null, h('span', { class: 'ref' }, j.ref)),
      h('td', null, h('div', null, j.title), h('div', { class: 'mut xs' }, [t(`kind_${j.kind}` as Key), j.asset_code, j.site_name].filter(Boolean).join(' · '))),
      h('td', { class: 'sm' }, j.assignee_name ?? t('unassigned')),
      h('td', { class: `mono sm ${j.due_on && j.due_on < new Date().toISOString().slice(0, 10) && !['done', 'closed', 'cancelled'].includes(j.status) ? 'bad' : ''}` }, j.due_on ?? ''),
      h('td', null, h('span', { class: `pill ${j.status === 'closed' ? 'grn' : j.status === 'done' ? 'blu' : j.status === 'cancelled' ? '' : 'amb'}` }, t(woKey(j.status)))),
      h('td', null, ['open', 'in_progress', 'on_hold'].includes(j.status) ? h('button', { class: 'btn sm d', onclick: async () => {
        const why = prompt(t('cancelWhy')); if (!why) return;
        await rpc('admin_cancel_work', { p_id: j.id, p_reason: why }); toast(t('saved')); await load(); render();
      } }, t('cancelJob')) : null))))));
  return [
    card(`${t('allOpen')} (${open.length})`, open.length ? table(open) : h('div', { class: 'empty' }, t('nothing')), { flush: true }),
    card(`${t('recentClosed')} (${closed.length})`, closed.length ? table(closed) : h('div', { class: 'empty' }, t('nothing')), { flush: true }),
  ];
}

function newJob() {
  const f = {
    title: h('input', { required: true, minlength: 3 }),
    kind: h('select', null, ['inspection', 'corrective', 'pm'].map((k) => opt(k, t(`kind_${k}` as Key), k === 'inspection'))),
    asset_id: h('select', null, opt('', t('none'), true), assets.map((a) => opt(a.id, `${a.code} · ${a.name}`, false))),
    site_id: h('select', null, siteOpts()),
    checklist_id: h('select', null, opt('', t('none'), true), checklists.map((c) => opt(c.id, c.name, false))),
    due_on: h('input', { type: 'date' }),
    assignee_id: h('select', null, opt('', t('none'), true), fieldPeople().map((e) => opt(e.id, e.full_name, false))),
    priority: h('select', null, ['low', 'normal', 'high', 'urgent'].map((x) => opt(x, t(prioKey(x)), x === 'normal'))),
    description: h('textarea', { rows: 3 }),
  };
  const { close } = sheet(t('newJob'), [h('div', { class: 'fg' },
    field(t('title'), f.title, { full: true }), field(t('kind'), f.kind), field(t('priority'), f.priority), field(t('asset'), f.asset_id), field(t('site'), f.site_id),
    field(t('checklist'), f.checklist_id), field(t('dueOn'), f.due_on), field(t('assignee'), f.assignee_id), field(t('details'), f.description, { full: true }))],
  [h('button', { type: 'submit', class: 'btn p' }, t('save'))], async () => {
    const p: Record<string, string> = {};
    for (const [k, el] of Object.entries(f)) p[k] = el.value.trim();
    if (!p.site_id && p.asset_id) p.site_id = assets.find((a) => a.id === p.asset_id)?.site_id ?? '';
    await rpc('admin_new_work', { p });
    close(); toast(t('saved')); await load(); render();
  });
}

// ---------- field app settings ----------
function fieldAppView() {
  const mins = h('input', { type: 'number', min: 0, max: 1440, step: 1, value: String(settings['field.relock_minutes'] ?? 5), required: true });
  return card(t('fieldSettings'), h('form', { onsubmit: async (e: Event) => {
    e.preventDefault();
    settings = await rpc('admin_save_setting', { p_key: 'field.relock_minutes', p_value: Number(mins.value) }) as Record<string, unknown>;
    toast(t('saved')); render();
  } },
    h('div', { class: 'fg' }, field(t('relockMinutes'), mins, { help: t('relockHelp') })),
    h('div', { class: 'row' }, h('button', { type: 'submit', class: 'btn p' }, t('save')))));
}

// ---------- devices ----------
function devTable(list: ADev[], err: unknown) {
  if (err) return h('div', { class: 'banner bad' }, errText(err));
  if (!list.length) return h('div', { class: 'empty' }, t('noDevices'));
  const head = h('tr', null, h('th', null, t('name')), h('th', null, t('devices')), h('th', null, t('signedInAt')), h('th', null, t('lastSeen')), h('th', null, ''));
  const rows = list.map((d) => {
    const out = h('button', { class: 'btn sm d', onclick: async () => { await rpc('device_signout', { p_session: d.session_id }); toast(t('saved')); render(); } }, t('signOutDevice'));
    return h('tr', null,
      h('td', null, h('div', null, d.full_name ?? '—'), h('div', { class: 'xs mut' }, d.email ?? '')),
      h('td', null, h('div', null, d.label ?? '—'), h('div', { class: 'xs mut' }, d.kind === 'field' ? t('fieldApp') : t('webApp'))),
      h('td', null, fmtDateTime(d.signed_in, lang)), h('td', null, fmtDateTime(d.last_seen, lang)), h('td', null, out));
  });
  return h('div', { class: 'tw' }, h('table', { class: 't' }, h('thead', null, head), h('tbody', null, rows)));
}

type ADev = { session_id: string; employee_id: string | null; full_name: string | null; email: string | null; kind: string; label: string | null; signed_in: string; last_seen: string };
function devicesView() {
  const box = h('div', null, h('div', { class: 'empty' }, '…'));
  (async () => {
    const [{ data: pol }, devs] = await Promise.all([sb.rpc('device_policy'), sb.rpc('admin_devices')]);
    const p = (pol ?? {}) as { one_web?: boolean; one_field?: boolean; one_total?: boolean; field_activation?: boolean };
    const yn = (v: boolean) => h('select', null, opt('true', t('yes'), v), opt('false', t('no'), !v));
    const web = yn(p.one_web !== false), fld = yn(p.one_field !== false), tot = yn(Boolean(p.one_total)), act = yn(p.field_activation !== false);
    const list = (devs.data ?? []) as ADev[];
    mount(box,
      card(t('devPolicy'), h('form', { onsubmit: async (e: Event) => {
        e.preventDefault();
        await rpc('device_policy_save', { p: { one_web: web.value === 'true', one_field: fld.value === 'true', one_total: tot.value === 'true', field_activation: act.value === 'true' } });
        toast(t('saved')); render();
      } },
        h('div', { class: 'fg' }, field(t('oneWeb'), web), field(t('oneField'), fld), field(t('oneTotal'), tot), field(t('fieldActivation'), act)),
        h('div', { class: 'mut sm' }, t('devPolicyHelp')),
        h('div', { class: 'row' }, h('button', { type: 'submit', class: 'btn p' }, t('save'))))),
      card(`${t('allDevices')} (${list.length})`, devTable(list, devs.error), { flush: true }));
  })();
  return box;
}

// ---------- clear data (like eGRC's Clear data) ----------
type CGroup = { key: string; area: string; label: string; label_th: string; needs: string[]; master: boolean; rows: number };
function clearView() {
  const box = h('div', null, h('div', { class: 'empty' }, '…'));
  (async () => {
    const { data, error } = await sb.rpc('admin_clear_counts');
    if (error) { mount(box, h('div', { class: 'empty' }, errText(error))); return; }
    const gs = data as CGroup[];
    const boxes = new Map<string, HTMLInputElement>();
    const picked = new Set<string>();
    const word = h('input', { autocomplete: 'off', placeholder: 'DELETE' });
    const warn = h('div'), sumEl = h('div', { class: 'sm' });
    const go = h('button', { type: 'button', class: 'btn d', disabled: true }, t('clearBtn'));
    const bak = h('button', { type: 'button', class: 'btn', disabled: true }, t('backupSel'));
    // a group someone ticked, plus the groups it needs (ticked for them and locked)
    const need = () => { const all = new Set(picked); let grew = true;
      while (grew) { grew = false; for (const g of gs) if (all.has(g.key)) for (const n of g.needs) if (!all.has(n)) { all.add(n); grew = true; } }
      return all; };
    const upd = () => {
      const all = need();
      for (const g of gs) { const b = boxes.get(g.key)!; const forced = all.has(g.key) && !picked.has(g.key);
        b.checked = all.has(g.key); b.disabled = forced || (!g.rows && !all.has(g.key)); b.title = forced ? t('clearNeeded') : ''; }
      const n = gs.filter((g) => all.has(g.key)).reduce((a, g) => a + Number(g.rows), 0);
      sumEl.textContent = all.size ? `${t('clearWill')}: ${n}` : '';
      warn.replaceChildren(...(gs.some((g) => g.master && all.has(g.key)) ? [h('div', { class: 'banner warn' }, t('clearMaster'))] : []));
      bak.disabled = !all.size; go.disabled = !all.size || word.value !== 'DELETE';
    };
    word.addEventListener('input', upd);
    const areas = [...new Set(gs.map((g) => g.area))];
    bak.onclick = async () => {
      const r = await sb.rpc('admin_clear_backup', { p_groups: [...need()] });
      if (r.error) { toast(errText(r.error), 'err'); return; }
      const url = URL.createObjectURL(new Blob([JSON.stringify(r.data, null, 1)], { type: 'application/json' }));
      const a = h('a', { href: url, download: `uinmgm-core-backup-${new Date().toISOString().slice(0, 10)}.json` }); document.body.appendChild(a); a.click(); a.remove();
      setTimeout(() => URL.revokeObjectURL(url), 5000); toast(t('backupDone'));
    };
    go.onclick = async () => {
      go.disabled = true;
      try { const r = await rpc('admin_clear_data', { p_groups: [...picked], p_confirm: word.value }) as { total: number };
        toast(`${t('clearDone')}: ${r.total}`); await load(); render(); } catch { go.disabled = false; }
    };
    mount(box,
      card(t('clearData'), [
        h('div', { class: 'mut sm' }, t('clearHelp')),
        ...areas.map((ar) => [h('div', { class: 'dsec' }, ar), ...gs.filter((g) => g.area === ar).map((g) => {
          const b = h('input', { type: 'checkbox' }) as HTMLInputElement; boxes.set(g.key, b);
          b.addEventListener('change', () => { if (b.checked) picked.add(g.key); else picked.delete(g.key); upd(); });
          return h('label', { class: 'chkline row' }, b, h('span', { class: 'grow' }, lang === 'th' ? g.label_th : g.label), h('span', { class: 'mono sm' }, String(g.rows)));
        })]).flat(),
        warn, sumEl,
        h('div', { class: 'fg' }, field(t('typeDelete'), word)),
        h('div', { class: 'mut sm' }, t('clearKept')),
        h('div', { class: 'row' }, bak, go),
      ]));
    upd();
  })();
  return box;
}

start().catch((e) => mount(root, h('div', { class: 'auth' }, h('div', { class: 'box' }, errText(e), h('button', { class: 'go', onclick: () => location.reload() }, t('retry'))))));
