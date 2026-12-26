import '../../packages/shared/fonts';
import '../../packages/shared/styles.css';
import { sb, whoami, errText, type Whoami } from '../../packages/shared/supabase';
import { requireSession, aal, ensureMfa, signOut, notice, passkeysAvailable, savePasskey } from '../../packages/shared/auth';
import { h, mount, fmtDate, fmtDateTime, toast } from '../../packages/shared/ui';
import { t, lang, toggleLang } from '../../packages/shared/i18n';
import { shell, card, sheet } from '../../packages/shared/shell';
import { navGroups, selfApps, funcApps, bizApps } from '../../packages/shared/nav';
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
  if (route === 'profile') {
    const view = shell({ root, active: 'profile', groups: navGroups(me, './'), title: t('profileNav'), crumb: t('platform'), user: me.employee.email, onLang: () => render(me) });
    mount(view, await profileView(me));
    return;
  }
  if (route === 'dashboard' || route === 'mywork') {
    const w = await loadWork(me);
    const view = shell({ root, active: route === 'dashboard' ? 'dash' : 'work', groups: navGroups(me, './', { dash: {}, work: { count: w.count } }),
      title: route === 'dashboard' ? t('dashboard') : t('myWork'), crumb: t('platform'), user: me.employee.email, onLang: () => render(me) });
    mount(view, route === 'dashboard' ? dashView(me, w) : workView(w));
    return;
  }
  const lvl = await aal();
  const view = shell({ root, active: 'home', groups: navGroups(me, './', undefined, true), title: `${t('hello')}, ${me.employee.full_name}`,
    crumb: t('platform'), user: me.employee.email, onLang: () => render(me) });

  const mod = (href: string, ic: string, title: string, sub: string, off = false) =>
    h('a', { class: off ? 'mod off' : 'mod', href }, h('div', { class: 't' }, h('span', { class: 'ic' }, ic), title), h('div', { class: 'st' }, sub));

  mount(view,
    lvl.current !== 'aal2' && (a.admin || a.field === 'supervisor')
      ? h('div', { class: 'banner warn row' }, h('span', { class: 'grow' }, t('mfaNeeded')),
          h('button', { class: 'btn sm', onclick: async () => { if (await ensureMfa(root, () => render(me))) render(await whoami()); } }, t('mfaSetup')))
      : null,
    h('div', { class: 'secttl' }, t('selfApps'), h('span', { class: 'secsub' }, t('selfAppsSub'))),
    h('div', { class: 'mods' }, selfApps(me, './').map((x) => mod(x.href, x.abbr, x.label, x.sub, x.expired))),
    funcApps(me, './').length ? h('div', { class: 'secttl' }, t('funcApps'), h('span', { class: 'secsub' }, t('funcAppsSub'))) : null,
    funcApps(me, './').length ? h('div', { class: 'mods' }, funcApps(me, './').map((x) => mod(x.href, x.abbr, x.label, x.sub, x.expired))) : null,
    bizApps(me).length ? h('div', { class: 'secttl' }, t('bizApps'), h('span', { class: 'secsub' }, t('bizAppsSub'))) : null,
    bizApps(me).length ? h('div', { class: 'mods' }, bizApps(me).map((x) => h('a', { class: x.expired ? 'mod off' : 'mod', href: '#',
      onclick: (e: Event) => { e.preventDefault(); sheet(x.label, [h('div', { class: 'banner info' }, t('comingSoonText'))], []); } },
      h('div', { class: 't' }, h('span', { class: 'ic' }, x.abbr), x.label), h('div', { class: 'st' }, x.expired ? x.sub : `${x.sub} · ${t('comingSoon')}`)))) : null);
}

// ---------- profile ----------
async function needsStepUp() { const l = await aal(); return l.next === 'aal2' && l.current !== 'aal2'; }

async function profileView(me: Whoami) {
  const e = me.employee!;
  const lvl = await aal();
  const row = (l: string, v: unknown) => (v ? h('div', { class: 'fl' }, h('label', null, l), h('div', null, String(v))) : null);
  let unit = '';
  if ((e as { unit_id?: string | null }).unit_id) {
    const { data } = await sb.from('units').select('name').eq('id', (e as { unit_id?: string }).unit_id!).maybeSingle();
    unit = (data as { name?: string } | null)?.name ?? '';
  }
  const theme = localStorage.getItem('egrc-theme') ?? '';
  const setTheme = (v: string) => {
    if (v) { localStorage.setItem('egrc-theme', v); document.documentElement.dataset.theme = v; }
    else { localStorage.removeItem('egrc-theme'); delete document.documentElement.dataset.theme; }
    render(me);
  };
  return [
    card(t('yourDetails'), h('div', { class: 'fg' },
      row(t('name'), e.full_name + (e.full_name_th ? ` (${e.full_name_th})` : '')), row(t('email'), e.email),
      row(t('positionL'), e.position), row(t('unitL'), unit), row(t('empNo'), e.employee_no),
      h('div', { class: 'fl full' }, h('label', null, t('access')),
        h('div', { class: 'row' }, Object.entries(me.access).map(([p, r]) => h('span', { class: 'pill acc' }, `${p} · ${r}`)))))),
    card(t('signInSec'), [
      h('div', { class: 'row' }, lvl.current === 'aal2' ? h('span', { class: 'pill grn' }, t('mfaOn'))
        : h('button', { class: 'btn sm', onclick: async () => { if (await ensureMfa(root, () => render(me))) render(await whoami()); } }, t('mfaSetup'))),
      await passkeyBlock(me),
    ]),
    await devicesCard(me),
    card(t('display'), h('div', { class: 'row' },
      h('button', { class: 'btn sm', onclick: () => { toggleLang(); render(me); } }, t('language')),
      h('span', { class: 'mut sm' }, t('theme') + ':'),
      ...[['', t('themeDevice')], ['light', t('themeLight')], ['dark', t('themeDark')]].map(([v, l]) =>
        h('button', { class: `btn sm ${theme === v ? 'p' : ''}`, onclick: () => setTheme(v) }, l)))),
    card(null, h('div', { class: 'row' }, h('button', { class: 'btn d', onclick: signOut }, t('signOut')))),
  ];
}

type Dev = { session_id: string; kind: string; label: string | null; signed_in: string; last_seen: string; this_device: boolean };
async function devicesCard(me: Whoami) {
  const [{ data }, { data: pol }] = await Promise.all([sb.rpc('device_list'), sb.rpc('device_policy')]);
  const list = (data ?? []) as Dev[];
  const p = (pol ?? {}) as { one_web?: boolean; one_field?: boolean; one_total?: boolean };
  const rules = p.one_total ? [t('oneTotal')] : [p.one_web !== false ? t('oneWeb') : null, p.one_field !== false ? t('oneField') : null].filter(Boolean) as string[];
  return card(t('devices'), [
    list.length ? h('ul', { class: 'list' }, list.map((d) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, d.label || '—', ' ', d.this_device ? h('span', { class: 'pill grn' }, t('thisDevice')) : null),
        h('div', { class: 'xs mut' }, `${d.kind === 'field' ? t('fieldApp') : t('webApp')} · ${t('signedInAt')} ${fmtDateTime(d.signed_in, lang)} · ${t('lastSeen')} ${fmtDateTime(d.last_seen, lang)}`)),
      h('button', { class: 'btn sm d', onclick: async () => {
        if (d.this_device) { await signOut(); return; }
        const { error } = await sb.rpc('device_signout', { p_session: d.session_id });
        if (error) toast(errText(error), 'err'); else toast(t('saved'));
        render(me);
      } }, t('signOutDevice'))))) : h('div', { class: 'mut sm' }, t('noDevices')),
    rules.length ? h('div', { class: 'xs mut' }, rules.join(' · ') + '. ' + t('devPolicyHelp')) : null,
  ].filter(Boolean) as Node[], { flush: false });
}

async function passkeyBlock(me: Whoami) {
  const add = passkeysAvailable() ? h('button', { class: 'btn sm', onclick: async () => {
    if (await needsStepUp() && !(await ensureMfa(root, () => render(me)))) return;
    const err = await savePasskey();
    if (err) { toast(err, 'err'); return; }
    toast(t('passkeySaved')); render(me);
  } }, t('passkeySave')) : h('div', { class: 'xs mut' }, t('passkeyAddOnPhone'));
  if (typeof window.PublicKeyCredential !== 'function') return h('div', null, h('div', { class: 'b sm' }, t('passkeys')), add);
  if (await needsStepUp()) return h('div', null, h('div', { class: 'b sm' }, t('passkeys')), h('div', { class: 'mut sm' }, t('passkeyStepUp')), add);
  const { data, error } = await sb.auth.passkey.list();
  const keys = error ? [] : data ?? [];
  return h('div', null, h('div', { class: 'b sm' }, t('passkeys')),
    keys.length ? h('ul', { class: 'list' }, keys.map((k) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, k.friendly_name || t('passkeys')),
        h('div', { class: 'xs mut' }, fmtDate(k.created_at.slice(0, 10), lang), k.last_used_at ? ` · ${t('lastUsed')} ${fmtDateTime(k.last_used_at, lang)}` : '')),
      h('button', { class: 'btn sm d', onclick: async () => {
        const { error: er } = await sb.auth.passkey.delete({ passkeyId: k.id });
        if (er) toast(errText(er), 'err');
        render(me);
      } }, t('remove'))))) : h('div', { class: 'mut sm' }, t('passkeyNone')),
    add);
}

// ---------- dashboard and my work, across the platforms ----------
type Row = Record<string, any>;
type Work = { held: Row[]; toMe: Row[]; jobs: Row[]; approvals: Row[]; myLeave: Row[]; verify: Row[]; invited: Row[]; pmReviews: Row[]; pcApprovals: Row[]; pcGoods: Row[]; pcIntake: Row[]; docs: Row | null;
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
    sb.from('pm_reviews').select('id, request_id, dept_name').eq('mine', true).eq('open_now', true),
    sb.from('pc_requisitions').select('id, ref, employee_name, total, waiting_on').eq('can_decide', true),
    sb.from('pc_order_lines').select('id, order_id, description, qty, received_qty, unit').eq('mine', true),
    me.access.admin || me.access.it || me.access.facility ? sb.from('pc_asset_intake').select('id, description, qty, team, order_ref').eq('status', 'waiting') : null,
    !me.apps || me.apps.includes('documents') ? sb.rpc('dc_me') : null,
  ]);
  const d = (i: number) => ((q[i] as { data?: Row[] } | null)?.data ?? []) as Row[];
  const n = (i: number) => (q[i] as { count?: number } | null)?.count ?? 0;
  const emps = d(6);
  const w: Work = { held: d(0), toMe: d(1), jobs: d(2), approvals: d(3), myLeave: d(4), verify: d(5), invited: emps.filter((e) => e.status === 'invited'), pmReviews: d(10), pcApprovals: d(11), pcGoods: [], pcIntake: d(13), docs: ((q[14] as { data?: Row } | null)?.data ?? null) as Row | null,
    admin: isAdm ? { active: emps.filter((e) => e.status === 'active').length, invited: emps.filter((e) => e.status === 'invited').length,
      openJobs: n(7), overduePlans: n(8), openIncidents: n(9) } : null, count: 0 };
  // goods on issued orders that I asked for and have not all arrived (the order view shows only issued orders to requesters)
  const lines = d(12).filter((l) => Number(l.received_qty) < Number(l.qty));
  if (lines.length) {
    const os = await sb.from('pc_orders').select('id, ref, supplier_name, status').in('id', [...new Set(lines.map((l) => l.order_id))]).in('status', ['issued', 'partly_received']);
    const ok = new Map(((os.data ?? []) as Row[]).map((o) => [o.id, o]));
    w.pcGoods = lines.filter((l) => ok.has(l.order_id)).map((l) => ({ ...l, ref: ok.get(l.order_id)!.ref, supplier_name: ok.get(l.order_id)!.supplier_name }));
  }
  w.count = w.toMe.length + w.jobs.length + w.approvals.length + w.verify.length + w.pmReviews.length + w.pcApprovals.length + w.pcGoods.length + w.pcIntake.length + docCount(w);
  return w;
}

const docCount = (w: Work) => (w.docs ? Number(w.docs.to_check) + Number(w.docs.to_approve) + Number(w.docs.reviews_due) + Number(w.docs.to_ack) : 0);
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
      h('div', { class: 'xs mut' }, [r.from_name, r.due_on ? `${t('wBy')} ${dt(r.due_on)}` : ''].filter(Boolean).join(' · '))), ['./employee/#myassets', t('wOpenAssets')]),
    list(t('kMyJobs'), w.jobs, (r) => h('div', null, h('span', { class: 'ref' }, r.ref), ' ', r.title,
      h('div', { class: 'xs mut' }, [r.site_name, r.due_on ? `${t('wDue')} ${dt(r.due_on)}` : ''].filter(Boolean).join(' · ')))),
    w.jobs.length ? h('div', { class: 'mut sm' }, t('wJobsOnPhone')) : null,
    w.approvals.length ? list(t('kApprovals'), w.approvals, (r) => h('div', null, r.employee_name, ' · ', r.leave_type,
      h('div', { class: 'xs mut' }, `${dt(r.start_date)} – ${dt(r.end_date)} · ${r.days}`))) : null,
    w.approvals.length ? h('div', { class: 'mut sm' }, t('wApproveOnPhone')) : null,
    w.verify.length ? list(t('kToVerify'), w.verify, (r) => h('div', null, h('span', { class: 'ref' }, r.ref), ' ', r.title,
      h('div', { class: 'xs mut' }, r.site_name ?? '')), ['./admin/#jobs', t('wOpenAdmin')]) : null,
    w.invited.length ? list(t('wInvited'), w.invited, (r) => h('div', null, r.full_name, h('div', { class: 'xs mut' }, r.email)), ['./admin/#employees', t('wOpenAdmin')]) : null,
    w.pcApprovals.length ? list(t('wPcApprovals'), w.pcApprovals, (r) => h('div', null, h('span', { class: 'ref' }, r.ref), ' ', r.employee_name,
      h('div', { class: 'xs mut' }, [Number(r.total).toLocaleString(), r.waiting_on].filter(Boolean).join(' · '))), ['./procurement/#approvals', t('wOpenPc')]) : null,
    w.pcGoods.length ? list(t('wPcGoods'), w.pcGoods, (r) => h('div', null, h('span', { class: 'ref' }, r.ref), ' ', r.description,
      h('div', { class: 'xs mut' }, `${r.received_qty}/${r.qty} ${r.unit} · ${r.supplier_name}`)), ['./employee/#purchase', t('saPurchase')]) : null,
    w.pcIntake.length ? list(t('wPcIntake'), w.pcIntake, (r) => h('div', null, `${r.description} × ${r.qty}`, h('div', { class: 'xs mut' }, [String(r.team).toUpperCase(), r.order_ref].filter(Boolean).join(' · '))),
      ['./procurement/#intake', t('wOpenPc')]) : null,
    docCount(w) ? list(t('wDocs'), [w.docs!], (r) => h('div', null, [r.to_check + r.to_approve ? `${Number(r.to_check) + Number(r.to_approve)} ${t('kApprovals').toLowerCase()}` : '', r.reviews_due ? `${r.reviews_due} review` : '', r.to_ack ? `${r.to_ack} ${t('fDocsToRead')}` : ''].filter(Boolean).join(' · ')), [Number(w.docs!.to_check) + Number(w.docs!.to_approve) + Number(w.docs!.reviews_due) ? './documents/#work' : './employee/#docs', Number(w.docs!.to_check) + Number(w.docs!.to_approve) + Number(w.docs!.reviews_due) ? t('wOpenDocs') : t('saDocs')]) : null,
    w.pmReviews.length ? list(t('wPmReviews'), w.pmReviews, (r) => h('div', null, r.dept_name), ['./projects/#work', t('wOpenPm')]) : null,
    w.myLeave.length ? list(t('kMyLeave'), w.myLeave, (r) => h('div', null, r.leave_type, h('div', { class: 'xs mut' }, `${dt(r.start_date)} – ${dt(r.end_date)} · ${r.days}`))) : null,
  ];
}

let lastMe: Whoami | null = null;
addEventListener('hashchange', () => { if (lastMe) render(lastMe); });

sb.auth.onAuthStateChange((ev) => { if (ev === 'SIGNED_OUT') location.reload(); });
start().catch((e) => mount(root, h('div', { class: 'auth' }, h('div', { class: 'box' }, errText(e)))));
