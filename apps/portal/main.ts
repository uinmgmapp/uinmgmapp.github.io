import { phoneCodeSheet, phoneLogSheet } from '../../packages/shared/phonecode';
import { loadPoints, coinBadge } from '../../packages/shared/points';
import '../../packages/shared/fonts';
import '../../packages/shared/styles.css';
import { sb, whoami, errText, type Whoami } from '../../packages/shared/supabase';
import { requireSession, aal, ensureMfa, signOut, notice, passkeysAvailable, savePasskey, stepOk } from '../../packages/shared/auth';
import { h, mount, fmtDate, fmtDateTime, toast } from '../../packages/shared/ui';
import { t, lang, toggleLang } from '../../packages/shared/i18n';
import { shell, card, sheet, type NavGroup } from '../../packages/shared/shell';
import { selfApps, funcApps, bizApps, adminApps, licensed, type AppTile } from '../../packages/shared/nav';
import { CONFIG } from '../../packages/shared/config';
import { loadBcp, alertBanners, teamList, boardView, type Hooks } from '../../packages/shared/bcp';
import { loadMine, reqView, teamPcCard, type Mine, type Req } from '../field/pr';
import { supportCard } from './support';
import { CX } from './text';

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

// Workplace menu, the same as the field app's bottom bar: Home (today), Self, Work, Team (supervisors), More.
type Page = 'home' | 'self' | 'work' | 'team' | 'more';
const isSup = (me: Whoami) => Boolean(me.access.field === 'supervisor' || me.access.admin || me.reports > 0) && licensed(me, 'hr');
/** Team shows for supervisors, and for anyone named to approve a purchase request that waits for them. */
const teamOn = (me: Whoami, w: Work) => isSup(me) || Boolean(w.pc?.toApprove.length);
/** a purchase request opened from Team to approve */
let teamPr: Req | null = null;
function pageOf(me: Whoami, team: boolean): Page {
  const r = location.hash.slice(1);
  if (r === 'self') return 'self';
  if (r === 'work' || r === 'mywork') return 'work';
  if (r === 'team' || r === 'dashboard') return team ? 'team' : 'home';
  if (r === 'more' || r === 'profile' || r.startsWith('more/')) return 'more';
  return 'home';
}
function portalNav(me: Whoami, workCount = 0, teamCount = 0, team = isSup(me)): NavGroup[] {
  return [{ items: [
    { key: 'home', label: t('home2'), href: './', icon: 'home' },
    { key: 'self', label: t('fSelf'), href: './#self', icon: 'user' },
    { key: 'work', label: t('work'), href: './#work', icon: 'briefcase', count: workCount || undefined },
    ...(team ? [{ key: 'team', label: t('team'), href: './#team', icon: 'users', count: teamCount || undefined }] : []),
    { key: 'more', label: t('more'), href: './#more', icon: 'gear' },
  ] },
  // not shown in the menu; Search finds them
  { title: t('selfApps'), hidden: true, items: selfApps(me, './').filter((a) => !a.expired).map(({ key, label, href, icon }) => ({ key, label, href, icon })) },
  { title: t('funcApps'), hidden: true, items: [...funcApps(me, './'), ...adminApps(me, './')].filter((a) => !a.expired).map(({ key, label, href, icon }) => ({ key, label, href, icon })) }];
}

async function render(me: Whoami) {
  lastMe = me;
  if (!me.employee) { notice(root, t('appName'), t('notLinked'), h('button', { class: 'go', onclick: signOut }, t('signOut'))); return; }
  if (me.employee.status === 'left') { notice(root, t('appName'), t('left'), h('button', { class: 'go', onclick: signOut }, t('signOut'))); return; }
  const w = await loadWork(me);
  const team = teamOn(me, w);
  const page = pageOf(me, team);
  if (page !== 'team') teamPr = null;
  const teamCount = team ? w.approvals.length + (w.pc?.toApprove.length ?? 0) : 0;
  const titles: Record<Page, string> = { home: `${t('hello')}, ${me.employee.full_name}`, self: t('fSelf'), work: t('work'), team: t('team'), more: t('more') };
  const view = shell({ root, active: page, groups: portalNav(me, w.count - w.approvals.length, teamCount, team), title: teamPr && page === 'team' ? teamPr.ref : titles[page], crumb: t('platform'),
    user: me.employee.email, onLang: () => render(me) });
  const banners = alertBanners(await loadBcp(), bcpHooks(me));
  mount(view, ...banners, page === 'more' ? await profileView(me) : page === 'self' ? selfPage(me) : page === 'work' ? workPage(me, w)
    : page === 'team' ? await teamPage(me, w) : await homePage(me, w));
}

/** BCP alerts in Workplace: answer, confirm, the board in a dialog, the team list. */
function bcpHooks(me: Whoami): Hooks {
  const hooks: Hooks = {
    mfa: () => ensureMfa(root, () => render(me)),
    redraw: () => render(me),
    answer: async (ev, answer, note) => {
      const { error } = await sb.rpc('bcp_ack', { p_event: ev.id, p_answer: answer, p_note: note, p_device_time: new Date().toISOString(), p_lat: null, p_lng: null });
      if (error) toast(errText(error), 'err'); else { toast(t('saved')); render(me); }
    },
    openTeam: () => { location.hash = '#team'; render(me); },
    openBoard: async (ev) => {
      const box = h('div', null, await boardView(ev.id, { ...hooks, redraw: async () => { box.replaceChildren(await boardView(ev.id, hooks)); render(me); } }));
      sheet(ev.ref, [box], []);
    },
  };
  return hooks;
}

const tileOf = (x: AppTile) => h('a', { class: x.expired ? 'mod off' : 'mod', href: x.expired ? undefined : x.href },
  h('div', { class: 't' }, h('span', { class: 'ic' }, x.abbr), x.label), h('div', { class: 'st' }, x.sub));

/** Self: every Self App (they open in the Employee portal). */
function selfPage(me: Whoami): Node[] {
  const apps = selfApps(me, './');
  // No app turned on yet: say why the page is empty and point back to the setup steps on Home
  if (!apps.length) return [h('div', { class: 'secttl' }, t('selfApps'), h('span', { class: 'secsub' }, t('selfAppsSub'))),
    card(null, [h('p', null, me.access.admin ? CX('selfEmptyAdmin') : CX('selfEmpty')), h('div', { class: 'row' }, h('a', { class: 'btn p', href: '#home' }, CX('selfGoHome')))])];
  return [h('div', { class: 'secttl' }, t('selfApps'), h('span', { class: 'secsub' }, t('selfAppsSub'))), h('div', { class: 'mods' }, apps.map(tileOf))];
}

/** Work: the team apps I can open, the services for customers, then what waits for me across them. */
function workPage(me: Whoami, w: Work): Node[] {
  const fa = funcApps(me, './'), ba = bizApps(me), aa = adminApps(me, './');
  return [
    aa.length ? h('div', { class: 'secttl' }, CX('adminApps'), h('span', { class: 'secsub' }, CX('adminAppsSub'))) : null,
    aa.length ? h('div', { class: 'mods' }, aa.map(tileOf)) : null,
    fa.length ? h('div', { class: 'secttl' }, t('funcApps'), h('span', { class: 'secsub' }, t('funcAppsSub'))) : null,
    fa.length ? h('div', { class: 'mods' }, fa.map(tileOf)) : null,
    ba.length ? h('div', { class: 'secttl' }, t('bizApps'), h('span', { class: 'secsub' }, t('bizAppsSub'))) : null,
    ba.length ? h('div', { class: 'mods' }, ba.map((x) => h('a', { class: x.expired ? 'mod off' : 'mod', href: '#work',
      onclick: (e: Event) => { e.preventDefault(); if (!x.expired) sheet(x.label, [h('div', { class: 'banner info' }, t('comingSoonText'))], []); } },
      h('div', { class: 't' }, h('span', { class: 'ic' }, x.abbr), x.label), h('div', { class: 'st' }, x.expired ? x.sub : `${x.sub} · ${t('comingSoon')}`)))) : null,
    // My work only once an app that feeds it is on (#cm-20261230-03)
    ...(me.apps && me.apps.length ? [h('div', { class: 'secttl' }, t('myWork')), ...workView(w, me)] : []),
  ].filter(Boolean) as Node[];
}

type MyShift = { code: string; name: string; name_th: string | null; start_time: string; end_time: string; days: number[]; day_times?: Record<string, { start: string; end: string }> } | null;
const bkkToday = () => new Date(Date.now() + 7 * 3600e3).toISOString().slice(0, 10);
const isoDow = (ymd: string) => { const g = new Date(ymd + 'T00:00:00Z').getUTCDay(); return g === 0 ? 7 : g; };
const shiftOn = (s: MyShift, ymd: string) => !s ? null : s.day_times && Object.keys(s.day_times).length ? s.day_times[String(isoDow(ymd))] ?? null
  : s.days.includes(isoDow(ymd)) ? { start: s.start_time.slice(0, 5), end: s.end_time.slice(0, 5) } : null;
const hm = (iso: string) => new Date(iso).toLocaleTimeString(lang === 'th' ? 'th-TH' : 'en-GB', { hour: '2-digit', minute: '2-digit' });

/** Home: today, as on the field app: date and time, my shift and clock-ins, and what needs me. */
async function homePage(me: Whoami, w: Work): Promise<Node[]> {
  const a = me.access;
  const today = bkkToday();
  const since = new Date(Date.now() - 14 * 864e5).toISOString();
  const midnight = new Date(today + 'T00:00:00+07:00').toISOString();
  const [stepDone, sh, pu, dec, pts] = await Promise.all([
    stepOk(),
    licensed(me, 'hr') ? sb.rpc('my_shift') : Promise.resolve({ data: null }),
    licensed(me, 'hr') ? sb.from('punches').select('id, kind, device_time, site_name, voided').eq('employee_id', me.employee!.id).gte('device_time', midnight).order('device_time') : Promise.resolve({ data: [] }),
    licensed(me, 'hr') ? sb.from('leave_requests').select('id, leave_type, start_date, end_date, status, decision_note, decided_at').eq('employee_id', me.employee!.id).in('status', ['approved', 'rejected']).gte('decided_at', since).order('decided_at', { ascending: false }).limit(5) : Promise.resolve({ data: [] }),
    licensed(me, 'hr') ? loadPoints() : Promise.resolve(null),
  ]);
  const shift = (sh.data ?? null) as MyShift;
  const on = shiftOn(shift, today);
  const punches = ((pu.data ?? []) as Row[]).filter((p) => !p.voided);
  const jobsDue = w.jobs.filter((j) => j.due_on && j.due_on <= today);
  const docsToRead = w.docs ? Number(w.docs.to_ack) : 0;
  const rows: Node[] = [];
  const li = (label: string, n: number, href: string, btn: string, tone = 'amb') => h('li', null, h('div', { class: 'grow' }, `${label} (${n})`),
    h('span', { class: `pill ${tone}` }, t('fForYou')), h('a', { class: 'btn sm', href }, btn));
  if (jobsDue.length) rows.push(li(t('jobsDue'), jobsDue.length, './#work', t('pOpenWork')));
  const teamN = w.approvals.length + (w.pc?.toApprove.length ?? 0);
  if (teamOn(me, w) && teamN) rows.push(li(t('fTeamLeave'), teamN, './#team', t('pOpenTeam')));
  if (w.toMe.length) rows.push(li(t('kToAccept'), w.toMe.length, './selfservice/#myassets', t('wOpenAssets')));
  const docsToDecide = w.docs ? Number(w.docs.to_check) + Number(w.docs.to_approve) : 0;
  if (docsToDecide) rows.push(li(t('pDocsToApprove'), docsToDecide, './documents/#approvals', t('wOpenDocs')));
  if (docsToRead) rows.push(li(t('pDocsToRead'), docsToRead, './selfservice/#docs', t('saDocs')));
  if (w.pcGoods.length) rows.push(li(t('wPcGoods'), w.pcGoods.length, './selfservice/#purchase', t('saPurchase')));
  ((dec.data ?? []) as Row[]).forEach((r) => rows.push(h('li', null, h('div', { class: 'grow' },
    h('div', { class: 'sm' }, `${t('leave')} ${dt(r.start_date)}${r.end_date !== r.start_date ? ' → ' + dt(r.end_date) : ''}`), r.decision_note ? h('div', { class: 'xs mut' }, r.decision_note) : null),
    h('span', { class: `pill ${r.status === 'approved' ? 'grn' : 'red'}` }, t(r.status === 'approved' ? 'approved' as never : 'rejected' as never)))));
  void rows;
  const setup = await setupCard(me);
  const out = [
    setup,
    !stepDone && (a.admin || a.field === 'supervisor')
      ? h('div', { class: 'banner warn row' }, h('span', { class: 'grow' }, t('mfaNeeded')),
          h('button', { class: 'btn sm', onclick: async () => { if (await ensureMfa(root, () => render(me))) render(await whoami()); } }, t('mfaSetup')))
      : null,
    licensed(me, 'hr') ? card(t('pToday'), [
      h('div', { class: 'mut sm' }, fmtDate(today, lang)),
      h('div', { class: 'clock' }, hm(new Date().toISOString())),
      shift ? h('div', { class: 'shiftline' }, h('span', { class: 'pill acc' }, shift.code), ' ', `${lang === 'th' && shift.name_th ? shift.name_th : shift.name}${on ? ` · ${on.start}–${on.end}` : ''}`,
        on ? null : [' ', h('span', { class: 'pill' }, t('fDayOff'))]) : h('div', { class: 'shiftline mut' }, t('fNoShift')),
      punches.length ? h('ul', { class: 'list' }, punches.map((p) => h('li', null, h('div', { class: 'grow' }, t(p.kind === 'in' ? 'checkIn' : 'checkOut'), ' ',
        h('span', { class: 'mono' }, hm(p.device_time))), p.site_name ? h('span', { class: 'xs mut' }, p.site_name) : null))) : h('div', { class: 'mut sm' }, t('pNoEntries')),
      h('div', { class: 'xs mut' }, t('pClockOnPhone')),
    ], { acts: [coinBadge(pts, './selfservice/#points')].filter(Boolean) as Node[] }) : null,
  ].filter(Boolean) as Node[];
  return out.length ? out : [h('div', { class: 'empty' }, CX('homeEmpty'))];
}

/** A fresh system: tell the Admin what's left to set up (organization details, apps from Marketplace). */
async function setupCard(me: Whoami): Promise<Node | null> {
  if (!me.access.admin) return null;
  const { data } = await sb.rpc('org_profile');
  const o = (data ?? {}) as Record<string, string | null>;
  const orgDone = Boolean(o.name && o.legal_name && o.address);
  const appsDone = Boolean(me.apps && me.apps.length);
  // Team step is done once anyone besides you has a login or an invite
  const { data: us } = await sb.rpc('admin_users');
  const teamDone = ((us ?? []) as { id: string; account: boolean; invited_at: string | null }[]).some((u) => u.id !== me.employee?.id && (u.account || u.invited_at));
  if (orgDone && appsDone && teamDone) return null;
  const step = (n: number, label: string, sub: string, done: boolean, href: string) => h('li', null,
    h('span', { class: 'pill ' + (done ? 'grn' : 'amb') }, done ? '✓' : String(n)),
    h('div', { class: 'grow' }, h('div', { class: 'b' }, label), h('div', { class: 'xs mut' }, sub)),
    done ? h('span', { class: 'pill grn' }, CX('setupDone')) : h('a', { class: 'btn p sm', href }, CX('setupGo')));
  return card(CX('setupTitle'), [h('p', { class: 'sm mut' }, CX('setupSub')), h('ul', { class: 'list' },
    step(1, CX('setupOrg'), CX('setupOrgSub'), orgDone, './admin/#org'),
    step(2, CX('setupApps'), CX('setupAppsSub'), appsDone, './admin/#marketplace'),
    step(3, CX('setupTeam'), CX('setupTeamSub'), teamDone, './admin/#users/invite'))]);
}

/** Team, as on the field app: leave to decide, the team's clock-ins today, jobs to check and open incidents. */
async function teamPage(me: Whoami, w: Work): Promise<Node[]> {
  const myId = me.employee!.id;
  if (teamPr && w.pc) {
    const r = w.pc.toApprove.find((x) => x.id === teamPr!.id) ?? w.pc.reqs.find((x) => x.id === teamPr!.id);
    if (r) return reqView(r, w.pc, { back: () => { teamPr = null; render(me); }, again: () => render(me), myId, ensureMfa: () => ensureMfa(root, () => render(me)) });
    teamPr = null;
  }
  if (!isSup(me)) return [teamPcCard(w.pc, (r) => { teamPr = r; window.scrollTo(0, 0); render(me); }) ?? h('div', { class: 'empty' }, t('nothing'))];
  const midnight = new Date(bkkToday() + 'T00:00:00+07:00').toISOString();
  const [pu, wo, inc] = await Promise.all([
    sb.from('punches').select('*').neq('employee_id', myId).gte('device_time', midnight).order('device_time', { ascending: false }),
    licensed(me, 'facility') ? sb.from('work_orders').select('id, ref, title, status, assignee_id, completed_by, site_name, completed_at').in('status', ['done', 'open']).limit(200) : Promise.resolve({ data: [] }),
    sb.from('incidents').select('id, ref, title, severity, status, occurred_at, site_name').neq('status', 'closed').neq('reported_by', myId).order('occurred_at', { ascending: false }).limit(50),
  ]);
  const punches = (pu.data ?? []) as Row[];
  const jobs = (wo.data ?? []) as Row[];
  const toCheck = jobs.filter((j) => j.status === 'done' && j.completed_by !== myId), unassigned = jobs.filter((j) => j.status === 'open' && !j.assignee_id);
  const incidents = (inc.data ?? []) as Row[];
  const decide = async (r: Row, d: 'approved' | 'rejected') => {
    if (!(await ensureMfa(root, () => render(me)))) return;
    const note = d === 'rejected' ? (prompt(t('note')) ?? '') : '';
    const { error } = await sb.rpc('decide_leave', { p_id: r.id, p_decision: d, p_note: note || null });
    if (error) toast(errText(error), 'err'); else toast(t('saved'));
    render(me);
  };
  const voidIt = async (p: Row) => {
    const why = prompt(t('voidReason')); if (!why) return;
    if (!(await ensureMfa(root, () => render(me)))) return;
    const { error } = await sb.rpc('void_punch', { p_id: p.id, p_reason: why });
    if (error) toast(errText(error), 'err'); else toast(t('saved'));
    render(me);
  };
  const facLink = licensed(me, 'facility') && (me.access.admin || me.access.facility) ? [h('a', { class: 'btn sm', href: './facility/' }, t('pOpenFacility'))] : undefined;
  return [
    h('div', { class: 'kpis' }, kpi(w.approvals.length, t('pendingLeave'), w.approvals.length ? 'amb' : ''), kpi(punches.length, t('teamToday')),
      licensed(me, 'facility') ? kpi(toCheck.length, t('pJobsToCheck'), toCheck.length ? 'amb' : '') : null, kpi(incidents.length, t('pOpenIncidents'), incidents.length ? 'amb' : '')),
    await teamList(bcpHooks(me)),
    await teamPhonesCard(me),
    teamPcCard(w.pc, (r) => { teamPr = r; window.scrollTo(0, 0); render(me); }),
    card(t('toDecide'), !w.approvals.length ? h('div', { class: 'empty' }, t('nothing')) : h('ul', { class: 'list' }, w.approvals.map((r) => h('li', null,
      h('div', { class: 'grow' }, h('div', { class: 'b' }, r.employee_name ?? ''),
        h('div', { class: 'sm' }, `${r.leave_type} · ${dt(r.start_date)}${r.end_date !== r.start_date ? ' → ' + dt(r.end_date) : ''} · ${r.days} ${t('days')}`)),
      h('div', { class: 'row' }, h('button', { class: 'btn p sm', onclick: () => decide(r, 'approved') }, t('approve')),
        h('button', { class: 'btn sm d', onclick: () => decide(r, 'rejected') }, t('reject')))))), { flush: !!w.approvals.length }),
    card(t('teamToday'), !punches.length ? h('div', { class: 'empty' }, t('nothing')) : h('ul', { class: 'list' }, punches.map((p) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, h('span', { class: 'b' }, p.employee_name ?? ''), ' · ', t(p.kind === 'in' ? 'checkIn' : 'checkOut'), ' ', h('span', { class: 'mono' }, hm(p.device_time))),
        h('div', { class: 'xs mut' }, [p.site_name, p.method === 'code' ? t('byCode') : p.inside_fence ? t('inside') : t('outside'), p.offline ? t('offline') : ''].filter(Boolean).join(' · '))),
      p.voided ? h('span', { class: 'pill red' }, t('voided')) : h('button', { class: 'btn sm', onclick: () => voidIt(p) }, t('voidEntry'))))), { flush: !!punches.length }),
    licensed(me, 'facility') ? card(`${t('pJobsToCheck')} (${toCheck.length}) · ${t('pUnassigned')} (${unassigned.length})`,
      toCheck.length + unassigned.length ? h('ul', { class: 'list' }, [...toCheck, ...unassigned].slice(0, 20).map((j) => h('li', null,
        h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, j.ref), ' ', j.title), h('div', { class: 'xs mut' }, j.site_name ?? '')),
        h('span', { class: `pill ${j.status === 'done' ? 'amb' : ''}` }, j.status === 'done' ? t('toCheck') : t('pUnassigned'))))) : h('div', { class: 'empty' }, t('nothing')),
      { flush: toCheck.length + unassigned.length > 0, acts: facLink }) : null,
    card(`${t('pOpenIncidents')} (${incidents.length})`, incidents.length ? h('ul', { class: 'list' }, incidents.map((i) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, i.ref), ' ', i.title), h('div', { class: 'xs mut' }, [i.site_name, fmtDateTime(i.occurred_at, lang)].filter(Boolean).join(' · '))),
      h('span', { class: `pill ${['high', 'critical'].includes(i.severity) ? 'red' : 'amb'}` }, i.severity)))) : h('div', { class: 'empty' }, t('nothing')),
      { flush: incidents.length > 0, acts: facLink }),
    w.admin ? h('div', { class: 'secttl' }, t('dashOrg')) : null,
    w.admin ? h('div', { class: 'kpis' },
      kpi(w.admin.active, t('active'), 'grn'), kpi(w.admin.invited, t('invited'), w.admin.invited ? 'amb' : ''),
      kpi(w.admin.openJobs, t('kOpenJobs')), kpi(w.verify.length, t('kToVerify'), w.verify.length ? 'amb' : ''),
      kpi(w.admin.overduePlans, t('kOverduePlans'), w.admin.overduePlans ? 'amb' : '')) : null,
  ].filter(Boolean) as Node[];
}

/** Team: phone codes for direct reports. HR sets up the first phone; from then on the supervisor can give a code. Every code is logged. */
async function teamPhonesCard(me: Whoami): Promise<Node | null> {
  if (me.field_on === false) return null;
  const { data } = await sb.rpc('team_phones');
  const list = ((data ?? []) as { id: string; full_name: string; employee_no: string | null; had_phone: boolean; phone: string | null; field: boolean }[]).filter((x) => x.field || x.had_phone);
  if (!list.length) return null;
  const th = lang === 'th';
  return card(th ? 'รหัสโทรศัพท์ของทีม' : 'Phone codes for your team', [
    h('p', { class: 'xs mut' }, th ? 'ฝ่ายบุคคลตั้งค่าโทรศัพท์เครื่องแรก หลังจากนั้นคุณออกรหัสสำหรับโทรศัพท์เครื่องใหม่ได้ ทุกรหัสถูกบันทึก'
      : 'HR sets up each person’s first phone. After that you can give a code for a new phone. Every code is logged.'),
    h('ul', { class: 'list' }, list.map((x) => h('li', null,
      h('div', { class: 'grow' }, h('div', { class: 'b' }, x.full_name),
        h('div', { class: 'xs mut' }, x.phone ?? (x.had_phone ? (th ? 'ไม่มีโทรศัพท์ที่เปิดใช้' : 'No phone activated') : (th ? 'รอฝ่ายบุคคลตั้งค่าเครื่องแรก' : 'Waiting for HR to set up the first phone')))),
      h('div', { class: 'row' },
        x.had_phone ? h('button', { class: 'btn sm p', onclick: () => void phoneCodeSheet(root, x.full_name, x.id, () => render(me)) }, th ? 'ออกรหัส' : 'Give code') : null,
        h('button', { class: 'btn sm', onclick: () => void phoneLogSheet(x.full_name, x.id) }, th ? 'ประวัติ' : 'History'))))),
  ], { flush: false });
}

// ---------- profile ----------
async function needsStepUp() { const l = await aal(); return l.next === 'aal2' && l.current !== 'aal2'; }

async function profileView(me: Whoami) {
  // More: three tabs of tappable rows. Account (sign-in, passkeys, devices, sign out), Display, App info.
  const sub = (location.hash.split('/')[1] ?? 'account') as 'account' | 'display' | 'info';
  const tab = ['account', 'display', 'info'].includes(sub) ? sub : 'account';
  const tabs = h('div', { class: 'ptabs' }, ([['account', CX('tAccount')], ['display', CX('tDisplay')], ['info', CX('tInfo')]] as const).map(([k, l]) =>
    h('button', { type: 'button', class: tab === k ? 'on' : '', onclick: () => { location.hash = '#more/' + k; } }, l)));
  const row = (label: string, sub2: string | null, right: Node | string | null, open?: () => void) => h('li', { class: open ? 'clk' : '', onclick: open },
    h('div', { class: 'grow' }, h('div', null, label), sub2 ? h('div', { class: 'xs mut' }, sub2) : null), right ?? '', open ? h('span', { class: 'chev' }, '›') : '');
  const box = (...items: Node[]) => card(null, h('ul', { class: 'list' }, items), { flush: true });
  if (tab === 'display') {
    const theme = localStorage.getItem('egrc-theme') ?? '';
    const setTheme = (v: string) => {
      if (v) { localStorage.setItem('egrc-theme', v); document.documentElement.dataset.theme = v; }
      else { localStorage.removeItem('egrc-theme'); delete document.documentElement.dataset.theme; }
      render(me);
    };
    return [tabs, box(
      row(CX('language'), lang === 'th' ? 'ไทย' : 'English', h('button', { class: 'btn sm', onclick: () => { toggleLang(); render(me); } }, t('language'))),
      row(CX('theme'), null, h('div', { class: 'row' }, ...[['', t('themeDevice')], ['light', t('themeLight')], ['dark', t('themeDark')]].map(([v, l]) =>
        h('button', { class: `btn sm ${theme === v ? 'p' : ''}`, onclick: () => setTheme(v) }, l)))))];
  }
  if (tab === 'info') {
    const [{ data: info }, { data: tk }] = await Promise.all([sb.rpc('app_info'), sb.rpc('my_tickets')]);
    // Thai readers get the Thai text where it was released; otherwise the English one
    const pages = ((info ?? []) as { key: string; title: string; body: string | null; title_th?: string | null; body_th?: string | null; version: string | null; published_at: string | null }[])
      .map((p) => (lang === 'th' && p.body_th ? { ...p, title: p.title_th || p.title, body: p.body_th } : p));
    const unread = ((tk ?? []) as { unread: boolean; mine: boolean }[]).filter((x) => x.unread && x.mine).length;
    const about = pages.find((p) => p.key === 'about');
    const show = (p: { title: string; body: string | null; version: string | null; published_at: string | null }) => sheet(p.title, [
      h('div', { class: 'xs mut' }, [p.version ? `${CX('version')} ${p.version}` : '', p.published_at ? fmtDate(p.published_at.slice(0, 10), lang) : ''].filter(Boolean).join(' · ')),
      h('div', { class: 'infobody' }, p.body ?? '')], []);
    // Order (user, 12-30): Terms, Privacy, Help and support, About
    return [tabs, box(
      ...['terms', 'privacy'].map((k) => {
        const p = pages.find((x) => x.key === k);
        return row(p?.title ?? (k === 'terms' ? (lang === 'th' ? 'ข้อกำหนดการใช้บริการ' : 'Terms of service') : (lang === 'th' ? 'นโยบายความเป็นส่วนตัว' : 'Privacy policy')), p ? null : CX('notReleased'), null, p ? () => show(p) : undefined);
      }),
      row(CX('help'), CX('helpSub'), unread ? h('span', { class: 'pill grn' }, CX('newReply')) : null, async () => {
        const holder = h('div');
        const d = sheet(CX('help'), [holder], []);
        const fill = async () => { holder.replaceChildren(await supportCard(() => { void fill(); })); };
        await fill();
        void d;
      }),
      row(about?.title ?? (lang === 'th' ? 'เกี่ยวกับแอป' : 'About the app'), about?.version ? `${CX('version')} ${about.version}` : CX('notReleased'), null, about ? () => show(about) : undefined))];
  }
  const stepDone = await stepOk();
  return [tabs, box(
    row(CX('twoStep'), null, h('span', { class: 'pill ' + (stepDone ? 'grn' : 'amb') }, stepDone ? CX('twoStepOn') : CX('twoStepOff')),
      stepDone ? undefined : async () => { if (await ensureMfa(root, () => render(me))) render(await whoami()); }),
    row(CX('passkeys'), CX('passkeysSub'), null, async () => { sheet(CX('passkeys'), [await passkeyBlock(me)], []); }),
    row(CX('devices'), CX('devicesSub'), null, async () => { sheet(CX('devices'), [await devicesCard(me)], []); }),
  ), card(null, h('div', { class: 'row' }, h('button', { class: 'btn d', onclick: signOut }, t('signOut'))))];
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
type Work = { held: Row[]; toMe: Row[]; jobs: Row[]; approvals: Row[]; myLeave: Row[]; verify: Row[]; invited: Row[]; pmReviews: Row[]; pcApprovals: Row[]; pc: Mine | null; pcGoods: Row[]; pcReceive: Row[]; pcIntake: Row[]; docs: Row | null;
  admin: { active: number; invited: number; openJobs: number; overduePlans: number; openIncidents: number } | null; count: number };

async function loadWork(me: Whoami): Promise<Work> {
  const myId = me.employee!.id, isAdm = Boolean(me.access.admin);
  const today = new Date().toISOString().slice(0, 10);
  const pcP = loadMine(myId);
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
    null, // purchase requests to decide: loadMine below
    sb.from('pc_order_lines').select('id, order_id, description, qty, received_qty, unit').eq('mine', true),
    me.access.admin || me.access.it || me.access.facility ? sb.from('pc_asset_intake').select('id, description, qty, team, order_ref').eq('status', 'waiting') : null,
    !me.apps || me.apps.includes('documents') ? sb.rpc('dc_me') : null,
  ]);
  const d = (i: number) => ((q[i] as { data?: Row[] } | null)?.data ?? []) as Row[];
  const n = (i: number) => (q[i] as { count?: number } | null)?.count ?? 0;
  const emps = d(6);
  const w: Work = { held: d(0), toMe: d(1), jobs: d(2), approvals: d(3), myLeave: d(4), verify: d(5), invited: emps.filter((e) => e.status === 'invited'), pmReviews: d(10), pcApprovals: [], pc: null, pcGoods: [], pcReceive: [], pcIntake: d(13), docs: ((q[14] as { data?: Row } | null)?.data ?? null) as Row | null,
    admin: isAdm ? { active: emps.filter((e) => e.status === 'active').length, invited: emps.filter((e) => e.status === 'invited').length,
      openJobs: n(7), overduePlans: n(8), openIncidents: n(9) } : null, count: 0 };
  // purchase requests: named approver steps go to Team, role steps (IT/GA check, no approver set) stay in Work -> Procurement
  w.pc = await pcP;
  w.pcApprovals = (w.pc?.checks ?? []) as unknown as Row[];
  // my requests with items the team has received and registered, waiting for me to confirm on the request
  w.pcGoods = (w.pc?.ready ?? []) as unknown as Row[];
  // orders with goods I can record as received (Accounting, IT for IT items, GA for building items and supplies)
  w.pcReceive = (((await sb.rpc('pc_to_receive')).data ?? []) as Row[]);
  w.count = w.toMe.length + w.jobs.length + w.approvals.length + w.verify.length + w.pmReviews.length + w.pcApprovals.length + w.pcGoods.length + w.pcReceive.length + w.pcIntake.length + docCount(w);
  return w;
}

/** "1 document to approve", "3 documents to read" */
const docLine = (n: number, k: 'wDocsDecide' | 'wDocsReview' | 'wDocsRead') => `${n} ${t(n === 1 ? 'wDoc1' : 'wDocN')} ${t(k)}`;
const docCount = (w: Work) => (w.docs ? Number(w.docs.to_check) + Number(w.docs.to_approve) + Number(w.docs.reviews_due) + Number(w.docs.to_ack) : 0);
const kpi = (v: number, l: string, tone = '') => h('div', { class: `kpi ${tone}` }, h('div', { class: 'v' }, v), h('div', { class: 'l' }, l));
const dt = (v?: string | null) => (v ? fmtDate(v, lang) : '');

function workView(w: Work, me: Whoami) {
  const list = (title: string, rows: Row[], line: (r: Row) => Node, link?: [string, string]) => card(`${title} (${rows.length})`,
    rows.length ? h('ul', { class: 'list' }, rows.map((r) => h('li', null, h('div', { class: 'grow' }, line(r))))) : h('div', { class: 'empty' }, t('wNothing')),
    { flush: true, acts: link ? [h('a', { class: 'btn sm', href: link[0] }, link[1])] : undefined });
  return [
    w.count - w.approvals.length ? null : h('div', { class: 'banner info' }, t('wAllClear')),
    !licensed(me, 'assets') ? null : list(t('kToAccept'), w.toMe, (r) => h('div', null, h('span', { class: 'ref' }, r.asset_code), ' ', r.asset_name,
      h('div', { class: 'xs mut' }, [r.from_name, r.due_on ? `${t('wBy')} ${dt(r.due_on)}` : ''].filter(Boolean).join(' · '))), ['./selfservice/#myassets', t('wOpenAssets')]),
    !(licensed(me, 'facility') || licensed(me, 'it')) ? null : list(t('kMyJobs'), w.jobs, (r) => h('div', null, h('span', { class: 'ref' }, r.ref), ' ', r.title,
      h('div', { class: 'xs mut' }, [r.site_name, r.due_on ? `${t('wDue')} ${dt(r.due_on)}` : ''].filter(Boolean).join(' · ')))),
    w.jobs.length ? h('div', { class: 'mut sm' }, t('wJobsOnPhone')) : null,
    w.verify.length ? list(t('kToVerify'), w.verify, (r) => h('div', null, h('span', { class: 'ref' }, r.ref), ' ', r.title,
      h('div', { class: 'xs mut' }, r.site_name ?? '')), ['./facility/#jobs', t('tileFac')]) : null,
    w.invited.length ? list(t('wInvited'), w.invited, (r) => h('div', null, r.full_name, h('div', { class: 'xs mut' }, r.email)), ['./admin/#users', t('wOpenAdmin')]) : null,
    w.pcApprovals.length ? list(t('wPcApprovals'), w.pcApprovals, (r) => h('div', null, h('span', { class: 'ref' }, r.ref), ' ', r.employee_name,
      h('div', { class: 'xs mut' }, [Number(r.total).toLocaleString(), r.waiting_on].filter(Boolean).join(' · '))), ['./procurement/#approvals', t('wOpenPc')]) : null,
    w.pcGoods.length ? list(t('wPcGoods'), w.pcGoods, (r) => h('div', null, h('span', { class: 'ref' }, r.ref), ' ', String(r.reason ?? '').slice(0, 60),
      h('div', { class: 'xs mut' }, `${r.handover_n} ${t('wPcReadyItems')}`)), ['./selfservice/#purchase', t('saPurchase')]) : null,
    w.pcReceive.length ? list(t('wPcReceive'), w.pcReceive, (r) => h('div', null, h('span', { class: 'ref' }, r.ref), ' ', r.supplier_name ?? '',
      h('div', { class: 'xs mut' }, (r.lines as Row[]).map((l) => l.description).join(' · '))), ['./procurement/#receive', t('wOpenPc')]) : null,
    w.pcIntake.length ? list(t('wPcIntake'), w.pcIntake, (r) => h('div', null, `${r.description} × ${r.qty}`, h('div', { class: 'xs mut' }, [String(r.team).toUpperCase(), r.order_ref].filter(Boolean).join(' · '))),
      ['./procurement/#intake', t('wOpenPc')]) : null,
    docCount(w) ? list(t('wDocs'), [w.docs!], (r) => h('div', null, [Number(r.to_check) + Number(r.to_approve) ? docLine(Number(r.to_check) + Number(r.to_approve), 'wDocsDecide') : '',
      Number(r.reviews_due) ? docLine(Number(r.reviews_due), 'wDocsReview') : '', Number(r.to_ack) ? docLine(Number(r.to_ack), 'wDocsRead') : ''].filter(Boolean).join(' · ')), [Number(w.docs!.to_check) + Number(w.docs!.to_approve) ? './documents/#approvals' : Number(w.docs!.reviews_due) ? './documents/#work' : './selfservice/#docs', Number(w.docs!.to_check) + Number(w.docs!.to_approve) + Number(w.docs!.reviews_due) ? t('wOpenDocs') : t('saDocs')]) : null,
    w.pmReviews.length ? list(t('wPmReviews'), w.pmReviews, (r) => h('div', null, r.dept_name), ['./projects/#work', t('wOpenPm')]) : null,
    w.myLeave.length ? list(t('kMyLeave'), w.myLeave, (r) => h('div', null, r.leave_type, h('div', { class: 'xs mut' }, `${dt(r.start_date)} – ${dt(r.end_date)} · ${r.days}`))) : null,
  ];
}

let lastMe: Whoami | null = null;
addEventListener('hashchange', () => { if (lastMe) render(lastMe); });

sb.auth.onAuthStateChange((ev) => { if (ev === 'SIGNED_OUT') location.reload(); });
start().catch((e) => mount(root, h('div', { class: 'auth' }, h('div', { class: 'box' }, errText(e)))));
