import '../../packages/shared/fonts';
import '../../packages/shared/styles.css';
import { sb, whoami, errText, type Whoami } from '../../packages/shared/supabase';
import { requireSession, aal, ensureMfa, signOut, notice } from '../../packages/shared/auth';
import { h, mount, fmtDate } from '../../packages/shared/ui';
import { t, lang } from '../../packages/shared/i18n';
import { shell, card } from '../../packages/shared/shell';
import { navGroups } from '../../packages/shared/nav';
import { CONFIG } from '../../packages/shared/config';

const root = document.getElementById('app')!;

async function start() {
  await requireSession(root);
  let me: Whoami;
  try { me = await whoami(); } catch (e) { notice(root, t('appName'), errText(e)); return; }
  // The first ever sign-in must pass MFA so that it can become the owner.
  if (!me.employee && !me.owner_claimed) {
    if (await ensureMfa(root)) me = await whoami();
  }
  render(me);
}

async function render(me: Whoami) {
  lastMe = me;
  if (!me.employee) { notice(root, t('appName'), t('notLinked'), h('button', { class: 'go', onclick: signOut }, t('signOut'))); return; }
  if (me.employee.status === 'left') { notice(root, t('appName'), t('left'), h('button', { class: 'go', onclick: signOut }, t('signOut'))); return; }
  const a = me.access;
  const route = location.hash.slice(1);
  if (route === 'dashboard' || route === 'mywork') {
    const w = await loadWork(me);
    const view = shell({ root, active: route === 'dashboard' ? 'dash' : 'work', groups: navGroups(me, './', { dash: {}, work: { count: w.count } }),
      title: route === 'dashboard' ? t('dashboard') : t('myWork'), crumb: t('platform'), user: me.employee.email, onLang: () => render(me) });
    mount(view, route === 'dashboard' ? dashView(me, w) : workView(w));
    return;
  }
  const lvl = await aal();
  const view = shell({ root, active: 'home', groups: navGroups(me, './'), title: `${t('hello')}, ${me.employee.full_name}`,
    crumb: t('platform'), user: me.employee.email, onLang: () => render(me) });

  const mod = (href: string, ic: string, title: string, sub: string, off = false) =>
    h('a', { class: off ? 'mod off' : 'mod', href }, h('div', { class: 't' }, h('span', { class: 'ic' }, ic), title), h('div', { class: 'st' }, sub));

  mount(view,
    lvl.current !== 'aal2' && (a.admin || a.field === 'supervisor')
      ? h('div', { class: 'banner warn row' }, h('span', { class: 'grow' }, t('mfaNeeded')),
          h('button', { class: 'btn sm', onclick: async () => { if (await ensureMfa(root, () => render(me))) render(await whoami()); } }, t('mfaSetup')))
      : null,
    h('div', { class: 'secttl' }, t('yourApps')),
    h('div', { class: 'mods' },
      a.admin || a.portal === 'grc' ? mod(CONFIG.egrcUrl, 'GRC', t('tileEgrc'), t('tileEgrcSub')) : null,
      mod('./assets/', 'AS', t('tileAssets'), t('tileAssetsSub')),
      a.admin ? mod('./admin/', 'AD', t('tileAdmin'), t('tileAdminSub')) : null,
      mod('#', 'EP', t('tileEmp'), `${t('tileEmpSub')} · ${t('tileSoon')}`, true),
      mod('#', 'IT', t('tileIt'), t('tileSoon'), true),
      mod('#', 'PR', t('tileProc'), t('tileSoon'), true),
      mod('#', 'BD', t('tileBizdev'), t('tileSoon'), true)),
    h('div', { class: 'secttl' }, t('profile')),
    card(null, h('div', null,
      h('div', { class: 'b' }, me.employee.full_name, me.employee.full_name_th ? ` (${me.employee.full_name_th})` : ''),
      h('div', { class: 'mut sm' }, [me.employee.email, me.employee.position, me.employee.employee_no].filter(Boolean).join(' · ')),
      h('div', { class: 'row', }, h('span', { class: 'mut sm' }, t('access') + ':'),
        Object.entries(a).map(([p, r]) => h('span', { class: 'pill acc' }, `${p} · ${r}`))),
      h('div', { class: 'row' }, lvl.current === 'aal2'
        ? h('span', { class: 'pill grn' }, t('mfaOn'))
        : h('button', { class: 'btn sm', onclick: async () => { if (await ensureMfa(root, () => render(me))) render(await whoami()); } }, t('mfaSetup'))))));
}

// ---------- dashboard and my work, across the platforms ----------
type Row = Record<string, any>;
type Work = { held: Row[]; toMe: Row[]; jobs: Row[]; approvals: Row[]; myLeave: Row[]; verify: Row[]; invited: Row[];
  admin: { active: number; invited: number; openJobs: number; overduePlans: number; openIncidents: number } | null; count: number };

async function loadWork(me: Whoami): Promise<Work> {
  const myId = me.employee!.id, isAdm = Boolean(me.access.admin);
  const today = new Date().toISOString().slice(0, 10);
  const q = await Promise.all([
    sb.from('assets').select('id, code, name, group_name').eq('assigned_to', myId).order('code'),
    sb.from('asset_handovers').select('id, asset_code, asset_name, from_name, created_at, due_on').eq('to_id', myId).eq('status', 'pending'),
    sb.from('work_orders').select('id, ref, title, status, due_on, site_name').eq('assignee_id', myId).in('status', ['open', 'in_progress', 'on_hold']).order('due_on'),
    sb.from('leave_requests').select('id, employee_name, leave_type, start_date, end_date, days').eq('status', 'pending').neq('employee_id', myId).order('start_date'),
    sb.from('leave_requests').select('id, leave_type, start_date, end_date, days, status').eq('employee_id', myId).eq('status', 'pending').order('start_date'),
    isAdm ? sb.from('work_orders').select('id, ref, title, site_name, completed_at').eq('status', 'done').is('verified_at', null).order('completed_at') : null,
    isAdm ? sb.from('employees').select('id, full_name, email, status, has_account') : null,
    isAdm ? sb.from('work_orders').select('id', { count: 'exact', head: true }).in('status', ['open', 'in_progress', 'on_hold']) : null,
    isAdm ? sb.from('pm_plans').select('id', { count: 'exact', head: true }).eq('active', true).lt('next_due', today) : null,
    isAdm ? sb.from('incidents').select('id', { count: 'exact', head: true }).neq('status', 'closed') : null,
  ]);
  const d = (i: number) => ((q[i] as { data?: Row[] } | null)?.data ?? []) as Row[];
  const n = (i: number) => (q[i] as { count?: number } | null)?.count ?? 0;
  const emps = d(6);
  const w: Work = { held: d(0), toMe: d(1), jobs: d(2), approvals: d(3), myLeave: d(4), verify: d(5), invited: emps.filter((e) => e.status === 'invited'),
    admin: isAdm ? { active: emps.filter((e) => e.status === 'active').length, invited: emps.filter((e) => e.status === 'invited').length,
      openJobs: n(7), overduePlans: n(8), openIncidents: n(9) } : null, count: 0 };
  w.count = w.toMe.length + w.jobs.length + w.approvals.length + w.verify.length;
  return w;
}

const kpi = (v: number, l: string, tone = '') => h('div', { class: `kpi ${tone}` }, h('div', { class: 'v' }, v), h('div', { class: 'l' }, l));
const dt = (v?: string | null) => (v ? fmtDate(v, lang) : '');

function dashView(me: Whoami, w: Work) {
  return [
    h('div', { class: 'secttl' }, t('dashMine')),
    h('div', { class: 'kpis' },
      kpi(w.held.length, t('kHeld')), kpi(w.toMe.length, t('kToAccept'), w.toMe.length ? 'amb' : ''),
      kpi(w.jobs.length, t('kMyJobs'), w.jobs.length ? 'amb' : ''), kpi(w.approvals.length, t('kApprovals'), w.approvals.length ? 'amb' : ''),
      kpi(w.myLeave.length, t('kMyLeave'))),
    w.admin ? h('div', { class: 'secttl' }, t('dashOrg')) : null,
    w.admin ? h('div', { class: 'kpis' },
      kpi(w.admin.active, t('active'), 'grn'), kpi(w.admin.invited, t('invited'), w.admin.invited ? 'amb' : ''),
      kpi(w.admin.openJobs, t('kOpenJobs')), kpi(w.verify.length, t('kToVerify'), w.verify.length ? 'amb' : ''),
      kpi(w.admin.overduePlans, t('kOverduePlans'), w.admin.overduePlans ? 'amb' : ''), kpi(w.admin.openIncidents, t('kOpenIncidents'), w.admin.openIncidents ? 'amb' : '')) : null,
    me.access.admin || me.access.portal === 'grc' ? h('div', { class: 'mut sm' }, t('dashEgrc')) : null,
  ];
}

function workView(w: Work) {
  const list = (title: string, rows: Row[], line: (r: Row) => Node, link?: [string, string]) => card(`${title} (${rows.length})`,
    rows.length ? h('ul', { class: 'list' }, rows.map((r) => h('li', null, h('div', { class: 'grow' }, line(r))))) : h('div', { class: 'empty' }, t('wNothing')),
    { flush: true, acts: link ? [h('a', { class: 'btn sm', href: link[0] }, link[1])] : undefined });
  return [
    w.count ? null : h('div', { class: 'banner info' }, t('wAllClear')),
    list(t('kToAccept'), w.toMe, (r) => h('div', null, h('span', { class: 'ref' }, r.asset_code), ' ', r.asset_name,
      h('div', { class: 'xs mut' }, [r.from_name, r.due_on ? `${t('wBy')} ${dt(r.due_on)}` : ''].filter(Boolean).join(' · '))), ['./assets/#mine', t('wOpenAssets')]),
    list(t('kMyJobs'), w.jobs, (r) => h('div', null, h('span', { class: 'ref' }, r.ref), ' ', r.title,
      h('div', { class: 'xs mut' }, [r.site_name, r.due_on ? `${t('wDue')} ${dt(r.due_on)}` : ''].filter(Boolean).join(' · ')))),
    w.jobs.length ? h('div', { class: 'mut sm' }, t('wJobsOnPhone')) : null,
    w.approvals.length ? list(t('kApprovals'), w.approvals, (r) => h('div', null, r.employee_name, ' · ', r.leave_type,
      h('div', { class: 'xs mut' }, `${dt(r.start_date)} – ${dt(r.end_date)} · ${r.days}`))) : null,
    w.approvals.length ? h('div', { class: 'mut sm' }, t('wApproveOnPhone')) : null,
    w.verify.length ? list(t('kToVerify'), w.verify, (r) => h('div', null, h('span', { class: 'ref' }, r.ref), ' ', r.title,
      h('div', { class: 'xs mut' }, r.site_name ?? '')), ['./admin/#jobs', t('wOpenAdmin')]) : null,
    w.invited.length ? list(t('wInvited'), w.invited, (r) => h('div', null, r.full_name, h('div', { class: 'xs mut' }, r.email)), ['./admin/#employees', t('wOpenAdmin')]) : null,
    w.myLeave.length ? list(t('kMyLeave'), w.myLeave, (r) => h('div', null, r.leave_type, h('div', { class: 'xs mut' }, `${dt(r.start_date)} – ${dt(r.end_date)} · ${r.days}`))) : null,
  ];
}

let lastMe: Whoami | null = null;
addEventListener('hashchange', () => { if (lastMe) render(lastMe); });

sb.auth.onAuthStateChange((ev) => { if (ev === 'SIGNED_OUT') location.reload(); });
start().catch((e) => mount(root, h('div', { class: 'auth' }, h('div', { class: 'box' }, errText(e)))));
