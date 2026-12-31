import '../../packages/shared/fonts';
import '../../packages/shared/styles.css';
import { sb, whoami, errText, type Whoami } from '../../packages/shared/supabase';
import { requireSession, ensureMfa, notice } from '../../packages/shared/auth';
import { h, mount, toast, fmtDateTime } from '../../packages/shared/ui';
import { t, lang } from '../../packages/shared/i18n';
import { shell, card, field } from '../../packages/shared/shell';
import { navGroups } from '../../packages/shared/nav';
import { licencesView, licencesTitle } from './licences';
import { marketView, marketTitle, buyApp } from './marketplace';
import { billingView, billingTitle } from './billing';
import { usersView, orgView, ux, noteChange, type Acc } from './users';

const root = document.getElementById('app')!;
let me: Whoami;
// 2026-12-27 user: Admin manages platform users, not employees (HR keeps those); PM plans and Jobs live in Facility.
const TABS = ['users', 'org', 'fieldapp', 'devices', 'marketplace', 'licences', 'billing', 'data'] as const;
type Tab = typeof TABS[number];
const OLD: Record<string, string> = { employees: 'users' };
const MOVED: Record<string, string> = { plans: '../facility/#plans', jobs: '../facility/#jobs' };
const hash = location.hash.slice(1).split('/')[0];
if (MOVED[hash]) location.replace(MOVED[hash]);
let tab: Tab = (TABS as readonly string[]).includes(OLD[hash] ?? hash) ? (OLD[hash] ?? hash) as Tab : 'users';
let sub = location.hash.split('/')[1] ?? 'users';
let access: Acc[] = [];
let settings: Record<string, unknown> = {};

async function start() {
  await requireSession(root);
  me = await whoami();
  if (!me.access.admin) { notice(root, t('admin'), t('notLinked'), h('a', { class: 'go', href: '../' }, '← ' + t('appName'))); return; }
  if (!(await ensureMfa(root, () => (location.href = '../')))) return;
  await load();
  render();
}

async function load() {
  const [a, st] = await Promise.all([sb.from('access').select('employee_id, platform, role'), sb.rpc('field_settings')]);
  if (a.error) throw a.error;
  access = a.data as Acc[];
  settings = (st.data ?? {}) as Record<string, unknown>;
}

async function rpc(fn: string, args: Record<string, unknown>) {
  const { data, error } = await sb.rpc(fn, args);
  if (error) { toast(errText(error), 'err'); throw error; }
  return data;
}

const tabLabel = (k: Tab) => k === 'users' ? ux('users') : k === 'org' ? ux('org') : k === 'billing' ? billingTitle() : k === 'licences' ? licencesTitle() : k === 'marketplace' ? marketTitle()
  : k === 'fieldapp' ? t('tileField') : k === 'devices' ? t('devices') : t('clearData');
const go = (k: Tab, s?: string) => { tab = k; if (s) sub = s; history.replaceState(null, '', '#' + k + ((k === 'users' && sub !== 'users') || (k === 'org' && ['billing', 'units', 'sites'].includes(sub)) ? '/' + sub : '')); render(); };

function render() {
  const view = shell({
    root, active: 'admin', groups: navGroups(me, '../'), brand: t('tileAdmin'), title: tabLabel(tab), crumb: t('admin'), user: me.employee?.email ?? '',
    acts: [], onLang: render, tab,
    tabs: TABS.map((k) => ({ key: k, label: tabLabel(k), onclick: () => go(k), icon: k === 'marketplace' ? 'cart' : undefined })),
  });
  mount(view, tab === 'users' ? usersView({ root, acc: access, active: [...(me.apps ?? []), ...(settings['field.enabled'] === true ? ['field'] : [])], reload: load, render, onChange: noteChange }, sub, (s) => go('users', s))
    : tab === 'org' ? orgView((['billing', 'units', 'sites'].includes(sub) ? sub : 'profile') as 'profile', (s) => go('org', s), root) : tab === 'devices' ? devicesView() : tab === 'billing' ? billingView(root, () => render())
    : tab === 'licences' ? licencesView(() => go('marketplace'), root, () => render(), (a) => void buyApp(root, a, () => render())) : tab === 'marketplace' ? marketView(root, async () => { me = await whoami(); render(); }) : tab === 'data' ? clearView() : fieldAppView());
}

function fieldAppView() {
  // Enable Field App comes first; the other settings show once it is on.
  const enabled = settings['field.enabled'] === true;
  const th = lang === 'th';
  const sw = h('input', { type: 'checkbox', role: 'switch', class: 'switch', checked: enabled || undefined, onchange: async (e: Event) => {
    const el = e.currentTarget as HTMLInputElement;
    try { settings = await rpc('admin_save_setting', { p_key: 'field.enabled', p_value: el.checked }) as Record<string, unknown>; toast(t('saved')); }
    catch (er) { el.checked = !el.checked; toast(errText(er), 'err'); }
    render();
  } }) as HTMLInputElement;
  const onCard = card(th ? 'แอปภาคสนาม' : 'Field app', h('label', { class: 'swrow' },
    h('span', { class: 'grow' }, h('span', { class: 'b sm' }, th ? 'เปิดใช้แอปภาคสนาม' : 'Enable Field App'),
      h('span', { class: 'xs mut' }, th ? 'เมื่อปิด พนักงานจะใช้แอปภาคสนามบนโทรศัพท์ไม่ได้ และ "โทรศัพท์ของฉัน" จะไม่แสดง'
        : 'While it is off, nobody can use the field app on a phone, and My phone is hidden in Self.')), sw));
  if (!enabled) return onCard;
  return [onCard, fieldSettingsCard()];
}

function fieldSettingsCard() {
  const mins = h('input', { type: 'number', min: 0, max: 1440, step: 1, value: String(settings['field.relock_minutes'] ?? 5), required: true });
  const shows = h('select', null,
    h('option', { value: 'employee_no', selected: settings['field.lock_shows'] !== 'name' || undefined }, t('lockShowsNo')),
    h('option', { value: 'name', selected: settings['field.lock_shows'] === 'name' || undefined }, t('lockShowsName')));
  return card(t('fieldSettings'), h('form', { onsubmit: async (e: Event) => {
    e.preventDefault();
    settings = await rpc('admin_save_setting', { p_key: 'field.relock_minutes', p_value: Number(mins.value) }) as Record<string, unknown>;
    settings = await rpc('admin_save_setting', { p_key: 'field.lock_shows', p_value: shows.value }) as Record<string, unknown>;
    toast(t('saved')); render();
  } },
    h('div', { class: 'fg' }, field(t('relockMinutes'), mins, { help: t('relockHelp') }), field(t('lockShows'), shows, { help: t('lockShowsHelp') })),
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
  const box = h('div', null, h('div', { class: 'empty' }, h('span', { class: 'spin sm', role: 'status', 'aria-label': '…' })));
  (async () => {
    const [{ data: pol }, devs] = await Promise.all([sb.rpc('device_policy'), sb.rpc('admin_devices')]);
    const p = (pol ?? {}) as { one_web?: boolean; one_field?: boolean; one_total?: boolean; field_activation?: boolean; phone_approval?: boolean };
    // each rule is an on/off switch (a real checkbox underneath, so keyboards and screen readers work)
    const yn = (v: boolean) => h('input', { type: 'checkbox', role: 'switch', class: 'switch', checked: v || undefined });
    const row = (label: string, el: HTMLInputElement, help?: string) => h('label', { class: 'swrow' },
      h('span', { class: 'grow' }, h('span', { class: 'b sm' }, label), help ? h('span', { class: 'xs mut' }, help) : null), el);
    const web = yn(p.one_web !== false), fld = yn(p.one_field !== false), tot = yn(Boolean(p.one_total)), act = yn(p.field_activation !== false), pha = yn(p.phone_approval !== false);
    const list = (devs.data ?? []) as ADev[];
    mount(box,
      card(t('devPolicy'), h('form', { onsubmit: async (e: Event) => {
        e.preventDefault();
        await rpc('device_policy_save', { p: { one_web: web.checked, one_field: fld.checked, one_total: tot.checked, field_activation: act.checked, phone_approval: pha.checked } });
        toast(t('saved')); render();
      } },
        h('div', { class: 'swlist' }, row(t('oneWeb'), web), row(t('oneField'), fld), row(t('oneTotal'), tot), row(t('fieldActivation'), act), row(t('phoneApproval'), pha, t('phoneApprovalHelp'))),
        h('div', { class: 'mut sm' }, t('devPolicyHelp')),
        h('div', { class: 'row' }, h('button', { type: 'submit', class: 'btn p' }, t('save'))))),
      card(`${t('allDevices')} (${list.length})`, devTable(list, devs.error), { flush: true }));
  })();
  return box;
}

// ---------- clear data (like eGRC's Clear data) ----------
type CGroup = { key: string; area: string; label: string; label_th: string; needs: string[]; master: boolean; rows: number };
function clearView() {
  const box = h('div', null, h('div', { class: 'empty' }, h('span', { class: 'spin sm', role: 'status', 'aria-label': '…' })));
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
