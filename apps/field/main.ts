import '../../packages/shared/fonts';
import '../../packages/shared/styles.css';
import { sb, whoami, errText, isNetworkError, type Whoami } from '../../packages/shared/supabase';
import { requireSession, ensureMfa, signOut, notice, passkeysAvailable, savePasskey, aal } from '../../packages/shared/auth';
import { card } from '../../packages/shared/shell';
import { isPhone } from '../../packages/shared/device';
import { h, mount, toast, fmtDateTime, fmtDate, todayIso } from '../../packages/shared/ui';
import { t, toggleLang, lang, type Key } from '../../packages/shared/i18n';
import { CONFIG } from '../../packages/shared/config';
import { outbox, cache, type OutboxItem } from './store';
import { relock, canLock } from './lock';
import { type Sub, type Ctx, downloadOps, todayExtras, workView, jobView, assetView, faultForm, incidentForm, logForm, teamExtras, assetCodeFrom } from './ops';

type Punch = { id: string; employee_id: string; employee_name?: string; kind: 'in' | 'out'; site_name?: string | null; method: string;
  distance_m: number | null; inside_fence: boolean; device_time: string; offline: boolean; voided: boolean; void_reason?: string | null };
type Leave = { id: string; employee_id: string; employee_name?: string; leave_type: string; start_date: string; end_date: string;
  part: string; days: number; reason: string | null; status: string; decision_note?: string | null };
type LeaveType = { code: string; name: string; name_th: string | null; sensitive: boolean };

const root = document.getElementById('app')!;
const TOKEN_KEY = `sb-${new URL(CONFIG.supabaseUrl).hostname.split('.')[0]}-auth-token`;
let view: 'home' | 'work' | 'leave' | 'team' | 'more' = 'home';
// a screen opened on top of a tab: a job, an asset, or a report form
let sub: Sub | null = location.hash.includes('asset=') ? { kind: 'asset', code: assetCodeFrom(location.hash) } : null;
if (sub) { view = 'work'; history.replaceState(null, '', location.pathname); }
let me: Whoami | undefined;
let pending: OutboxItem[] = [];
let syncing = false;
// ask again after the app was away this long (Admin > Field app); 0 = never
let relockMin = 5;
let locked = false;
const AWAY_KEY = 'uinmgm-field-away';
const markAway = () => { if (!locked) localStorage.setItem(AWAY_KEY, String(Date.now())); };

/** When coming back after the set time away, ask for Face ID, a fingerprint or the password first. */
async function checkLock() {
  const away = Number(localStorage.getItem(AWAY_KEY) || 0);
  localStorage.removeItem(AWAY_KEY);
  if (!me?.employee || locked || relockMin <= 0 || !away || Date.now() - away < relockMin * 60_000 || !canLock()) return;
  locked = true;
  await relock(root, { userId: me.user_id, email: me.employee.email, name: me.employee.full_name });
  locked = false;
  await render();
}
// null = not checked (offline or passkeys unavailable); -1 = this session must pass the authenticator code first
let passkeyCount: number | null = null;

/** People who use an authenticator must pass it (aal2) before Supabase lets them see or save passkeys. */
async function needsStepUp() {
  const lvl = await aal();
  return lvl.next === 'aal2' && lvl.current !== 'aal2';
}

async function loadPasskeys() {
  if (!passkeysAvailable() || !navigator.onLine) return;
  if (await needsStepUp()) { passkeyCount = -1; return; }
  const { data, error } = await sb.auth.passkey.list();
  passkeyCount = error ? null : (data ?? []).length;
}

const offerKey = () => `uinmgm-passkey-offer-${me!.user_id}`;


// ---------- start ----------
async function start() {
  if (!isPhone()) {
    const url = location.origin + location.pathname;
    notice(root, t('phoneOnly'), t('phoneOnlySub'), h('div', { class: 'key' }, url), h('div', { class: 'links' }, h('a', { href: '../' }, '← ' + t('appName'))));
    return;
  }
  if ('serviceWorker' in navigator && import.meta.env.PROD) {
    navigator.serviceWorker.register('./sw.js', { scope: './' }).catch(() => {});
  }
  navigator.storage?.persist?.().catch(() => {});
  if (!navigator.onLine && localStorage.getItem(TOKEN_KEY)) {
    me = await cache.get<Whoami>('whoami');       // work offline with what was downloaded last time
  }
  if (!me) {
    if (!navigator.onLine) { notice(root, t('offline'), t('signIn')); return; }
    await requireSession(root);
    try { me = await whoami(); await cache.set('whoami', me); }
    catch (e) { me = await cache.get<Whoami>('whoami'); if (!me) throw e; }
  }
  if (!me.employee || !me.access.field) { notice(root, t('tileField'), t('notLinked'), h('button', { class: 'go', onclick: signOut }, t('signOut'))); return; }
  relockMin = Number(((await cache.get<Record<string, unknown>>('settings')) ?? {})['field.relock_minutes'] ?? 5);
  await checkLock();
  window.addEventListener('pagehide', markAway);
  window.addEventListener('online', () => { render(); sync(); });
  window.addEventListener('offline', () => render());
  document.addEventListener('visibilitychange', async () => {
    if (document.visibilityState === 'hidden') { markAway(); return; }
    await checkLock();
    sync();
  });
  setInterval(sync, 60_000);
  await loadPasskeys();
  await render();
  sync();
}

// ---------- sync ----------
const RPC: Record<string, string> = { punch: 'punch', leave: 'request_leave', fault: 'report_fault', start: 'start_work',
  work: 'save_work', log: 'add_log', incident: 'report_incident' };

/** Sends one waiting action. Photos upload the file first, then record it. */
async function send(item: OutboxItem): Promise<unknown> {
  if (item.kind === 'photo') {
    if (!item.blob) return new Error('The photo is missing on this phone.');
    const path = `${me!.employee!.id}/${item.id}.jpg`;
    const up = await sb.storage.from('field-photos').upload(path, item.blob, { contentType: 'image/jpeg', upsert: false });
    if (up.error && !/exists|duplicate/i.test(up.error.message)) return up.error;
    return (await sb.rpc('add_photo', item.args)).error;
  }
  return (await sb.rpc(RPC[item.kind], item.args)).error;
}

async function queue(x: Omit<OutboxItem, 'user_id' | 'tries' | 'created_at'>) {
  await outbox.put({ ...x, user_id: me!.user_id, tries: 0, created_at: new Date().toISOString() });
  if (x.kind !== 'photo') toast(navigator.onLine ? t('sent') : t('savedOffline'));
  if (navigator.onLine) void sync();
}

function ctx(): Ctx {
  return { me: me!, root, pending, queue, go: (s) => { sub = s; window.scrollTo(0, 0); render(); }, render: () => { render(); } };
}

async function sync() {
  if (syncing || locked || !navigator.onLine) return;
  syncing = true;
  try {
    for (const item of await outbox.all()) {
      if (item.error || item.user_id !== me?.user_id) continue;
      const error = await send(item);
      if (!error) { await outbox.remove(item.id); continue; }
      if (isNetworkError(error)) break;
      await outbox.put({ ...item, tries: item.tries + 1, error: errText(error) });
    }
    await refresh();
  } catch (e) {
    if (!isNetworkError(e)) console.warn(e);
  } finally {
    syncing = false;
    // don't redraw a form someone is filling in
    if (!sub || sub.kind === 'job' || sub.kind === 'asset') { if (!document.querySelector('dialog[open]')) render(); }
  }
}

/** Download what the app needs to work offline. */
async function refresh() {
  const since = new Date(Date.now() - 14 * 864e5).toISOString();
  const [w, types, leave, punches, sites] = await Promise.all([
    whoami(),
    sb.from('leave_types').select('*'),
    sb.from('leave_requests').select('*').eq('employee_id', me!.employee!.id).order('start_date', { ascending: false }).limit(50),
    sb.from('punches').select('*').eq('employee_id', me!.employee!.id).gte('device_time', since).order('device_time', { ascending: false }),
    sb.from('my_sites').select('*'),
  ]);
  me = w;
  await cache.set('whoami', w);
  if (!types.error) await cache.set('leave_types', types.data);
  if (!leave.error) await cache.set('leave', leave.data);
  if (!punches.error) await cache.set('punches', punches.data);
  if (!sites.error) await cache.set('sites', sites.data);
  await downloadOps(w).catch((e) => console.warn(e));
  const st = await sb.rpc('field_settings');
  if (!st.error && st.data) { await cache.set('settings', st.data); relockMin = Number((st.data as Record<string, unknown>)['field.relock_minutes'] ?? 5); }
}

// ---------- location ----------
function locate(): Promise<GeolocationPosition | null> {
  return new Promise((resolve) => {
    if (!('geolocation' in navigator)) return resolve(null);
    navigator.geolocation.getCurrentPosition(resolve, () => resolve(null), { enableHighAccuracy: true, timeout: 15000, maximumAge: 30000 });
  });
}

// ---------- views ----------
async function render() {
  if (locked) return;
  pending = (await outbox.all()).filter((p) => p.user_id === me!.user_id);
  const isSup = me!.access.field === 'supervisor' || me!.access.admin || me!.reports > 0;
  const tabBtn = (k: typeof view, label: string) => h('button', { class: view === k && !sub ? 'on' : '', onclick: () => { view = k; sub = null; render(); } }, label);
  const c = ctx();
  const body = sub ? (sub.kind === 'job' ? await jobView(c, sub.id) : sub.kind === 'asset' ? await assetView(c, sub.code)
      : sub.kind === 'fault' ? await faultForm(c, sub.asset) : sub.kind === 'incident' ? await incidentForm(c, sub.asset) : await logForm(c))
    : view === 'home' ? await homeView() : view === 'work' ? await workView(c) : view === 'leave' ? await leaveView() : view === 'team' ? await teamView() : await moreView();
  root.className = 'field';
  mount(root, topBar(), h('div', { class: 'fview' }, syncBar(), body),
    h('nav', { class: 'tabs' }, tabBtn('home', t('home')), tabBtn('work', t('work')), tabBtn('leave', t('leave')), isSup ? tabBtn('team', t('team')) : null, tabBtn('more', t('more'))));
}

function topBar() {
  return h('header', { class: 'ftop' },
    h('div', { class: 'seal' }, 'UIN'),
    h('div', { class: 'tt' }, h('b', null, me!.employee!.full_name), h('small', null, t('tileField'))),
    h('span', { class: navigator.onLine ? 'net on' : 'net offl' }, navigator.onLine ? t('online') : t('offline')));
}

function syncBar() {
  const waiting = pending.filter((p) => !p.error).length;
  if (!waiting) return null;
  return h('div', { class: 'syncbar' }, h('span', { class: 'grow' }, `${waiting} ${t('waiting')}`),
    h('button', { class: 'btn sm', onclick: sync, disabled: !navigator.onLine || undefined }, t('sendNow')));
}

async function homeView() {
  const sent = ((await cache.get<Punch[]>('punches')) ?? []);
  const today = todayIso();
  const local = pending.filter((p) => p.kind === 'punch');
  const sentIds = new Set(sent.map((p) => p.id));
  const rows = [
    ...local.filter((p) => !sentIds.has(p.id)).map((p) => ({ id: p.id, kind: p.args.p_kind as 'in' | 'out', time: p.args.p_device_time as string, item: p })),
    ...sent.map((p) => ({ id: p.id, kind: p.kind, time: p.device_time, punch: p })),
  ].sort((a, b) => b.time.localeCompare(a.time));
  const todays = rows.filter((r) => new Date(r.time).toLocaleDateString('en-CA') === today);
  const last = rows.find((r) => !('punch' in r && r.punch?.voided));
  const nextKind: 'in' | 'out' = last && last.kind === 'in' && new Date(last.time).toLocaleDateString('en-CA') === today ? 'out' : 'in';
  const code = h('input', { autocapitalize: 'characters', autocomplete: 'off', maxlength: 8, placeholder: 'A1B2C3D4' });
  const msg = h('p', { class: 'muted small' });

  const doPunch = async (kind: 'in' | 'out', btn: HTMLButtonElement) => {
    btn.disabled = true;
    msg.textContent = t('locating');
    const pos = code.value.trim() ? null : await locate();
    if (!pos && !code.value.trim()) msg.textContent = t('noLocation');
    const item: OutboxItem = {
      id: crypto.randomUUID(), kind: 'punch', user_id: me!.user_id, tries: 0, created_at: new Date().toISOString(),
      args: {
        p_id: undefined, p_kind: kind, p_device_time: new Date().toISOString(),
        p_lat: pos?.coords.latitude ?? null, p_lng: pos?.coords.longitude ?? null, p_accuracy: pos?.coords.accuracy ?? null,
        p_gate_code: code.value.trim() || null, p_offline: !navigator.onLine,
      },
    };
    item.args.p_id = item.id;
    await outbox.put(item);
    toast(navigator.onLine ? t('sent') : t('savedOffline'));
    await sync();
    if (!navigator.onLine) render();
  };

  const b = (kind: 'in' | 'out') => {
    const btn: HTMLButtonElement = h('button', { class: kind === nextKind ? 'btn p lg' : 'btn lg', onclick: () => doPunch(kind, btn) }, t(kind === 'in' ? 'checkIn' : 'checkOut'));
    return btn;
  };
  const clock = h('div', { class: 'clock' }, new Date().toLocaleTimeString(lang === 'th' ? 'th-TH' : 'en-GB', { hour: '2-digit', minute: '2-digit' }));

  const offer = (passkeyCount === 0 || passkeyCount === -1) && !localStorage.getItem(offerKey()) ? h('div', { class: 'banner info' },
    h('div', null, t('passkeyOffer')),
    h('div', { class: 'row' },
      h('button', { class: 'btn p sm', onclick: addPasskey }, t('passkeySave')),
      h('button', { class: 'btn sm ghost', onclick: () => { localStorage.setItem(offerKey(), '1'); render(); } }, t('notNow')))) : null;

  return h('div', null,
    offer,
    card(null, [
      h('div', { class: 'mut sm' }, fmtDate(today, lang)), clock,
      h('div', { class: 'punch' }, b('in'), b('out')),
      h('div', { class: 'fl' }, h('label', null, t('siteCode')), code), msg,
    ]),
    ...(await todayExtras(ctx())),
    card(t('home'), todays.length ? h('ul', { class: 'list' }, todays.map((r) => punchLine(r))) : h('div', { class: 'empty' }, t('noPunch')), { flush: true }),
    failedList());
}

function punchLine(r: { kind: 'in' | 'out'; time: string; item?: OutboxItem; punch?: Punch }) {
  const p = r.punch;
  const where = p ? (p.method === 'code' ? t('byCode') : p.inside_fence ? t('inside') : t('outside')) : '';
  return h('li', null,
    h('div', { class: 'grow' }, h('div', { class: 'b' }, t(r.kind === 'in' ? 'checkIn' : 'checkOut'), ' ',
      h('span', { class: 'mono' }, new Date(r.time).toLocaleTimeString(lang === 'th' ? 'th-TH' : 'en-GB', { hour: '2-digit', minute: '2-digit' }))),
      h('div', { class: 'xs mut' }, [p?.site_name, where, p?.distance_m != null && p.method === 'gps' ? `${Math.round(p.distance_m)} m` : ''].filter(Boolean).join(' · '))),
    p?.voided ? h('span', { class: 'pill red' }, t('voided'))
      : r.item ? h('span', { class: r.item.error ? 'pill red' : 'pill amb' }, r.item.error ? t('failed') : t('waiting'))
      : h('span', { class: p?.inside_fence ? 'pill grn' : 'pill amb' }, p?.inside_fence ? t('sent') : where));
}

function failedList() {
  const bad = pending.filter((p) => p.error);
  if (!bad.length) return null;
  return card(t('failed'), h('ul', { class: 'list' }, bad.map((p) => h('li', null,
    h('div', { class: 'grow' },
      h('div', null, p.label ?? (p.kind === 'punch' ? t(p.args.p_kind === 'in' ? 'checkIn' : 'checkOut') : t('leave')), ' · ', fmtDateTime(p.created_at, lang)),
      h('div', { class: 'xs bad' }, p.error ?? '')),
    h('button', { class: 'btn sm d', onclick: async () => { await outbox.remove(p.id); render(); } }, t('discard'))))), { flush: true });
}

async function leaveView() {
  const types = (await cache.get<LeaveType[]>('leave_types')) ?? [];
  const mine = (await cache.get<Leave[]>('leave')) ?? [];
  const typeName = (c: string) => { const x = types.find((y) => y.code === c); return x ? (lang === 'th' && x.name_th ? x.name_th : x.name) : c; };
  const type = h('select', null, types.map((x) => h('option', { value: x.code }, typeName(x.code))));
  const from = h('input', { type: 'date', value: todayIso(), required: true });
  const to = h('input', { type: 'date', value: todayIso(), required: true });
  const part = h('select', null, (['full', 'am', 'pm'] as Key[]).map((p) => h('option', { value: p }, t(p))));
  const reason = h('textarea', { rows: 2, maxlength: 1000 });
  const note = h('p', { class: 'muted small' });
  const syncNote = () => { note.textContent = types.find((x) => x.code === type.value)?.sensitive ? t('sensitiveNote') : ''; };
  type.addEventListener('change', syncNote); syncNote();
  part.addEventListener('change', () => { if (part.value !== 'full') to.value = from.value; });
  const waiting = pending.filter((p) => p.kind === 'leave');
  const statusPill = (s: string) => h('span', { class: `pill ${s === 'approved' ? 'grn' : s === 'rejected' ? 'red' : s === 'pending' ? 'amb' : ''}` }, t(s as Key));

  const form = h('form', {
    onsubmit: async (e: Event) => {
      e.preventDefault();
      if (part.value !== 'full') to.value = from.value;
      const id = crypto.randomUUID();
      await outbox.put({ id, kind: 'leave', user_id: me!.user_id, tries: 0, created_at: new Date().toISOString(), args: {
        p_id: id, p_type: type.value, p_start: from.value, p_end: to.value, p_part: part.value,
        p_reason: reason.value.trim() || null, p_client_created_at: new Date().toISOString() } });
      reason.value = '';
      toast(navigator.onLine ? t('sent') : t('savedOffline'));
      await sync();
      if (!navigator.onLine) render();
    },
  },
    h('div', { class: 'fg' },
      h('div', { class: 'fl full' }, h('label', null, t('leaveType')), type),
      h('div', { class: 'fl' }, h('label', null, t('from')), from),
      h('div', { class: 'fl' }, h('label', null, t('to')), to),
      h('div', { class: 'fl full' }, h('label', null, t('part')), part),
      h('div', { class: 'fl full' }, h('label', null, t('reason')), reason, note)),
    h('div', { class: 'row' }, h('button', { class: 'btn p lg', type: 'submit' }, t('request'))));

  return h('div', null,
    card(t('leave'), form),
    card(t('myRequests'), !mine.length && !waiting.length ? h('div', { class: 'empty' }, t('nothing')) :
      h('ul', { class: 'list' },
        waiting.map((w) => h('li', null,
          h('div', { class: 'grow' }, h('div', null, typeName(String(w.args.p_type))),
            h('div', { class: 'xs mut' }, fmtDate(String(w.args.p_start), lang), ' → ', fmtDate(String(w.args.p_end), lang)),
            w.error ? h('div', { class: 'xs bad' }, w.error) : null),
          h('span', { class: w.error ? 'pill red' : 'pill amb' }, w.error ? t('failed') : t('waiting')))),
        mine.map((r) => h('li', null,
          h('div', { class: 'grow' },
            h('div', null, typeName(r.leave_type), h('span', { class: 'mut sm' }, ` · ${r.days} ${t('days')}`)),
            h('div', { class: 'xs mut' }, fmtDate(r.start_date, lang), r.end_date !== r.start_date ? ' → ' + fmtDate(r.end_date, lang) : '',
              r.part !== 'full' ? ` (${t(r.part as Key)})` : ''),
            r.decision_note ? h('div', { class: 'xs mut' }, r.decision_note) : null,
            r.status === 'pending' && navigator.onLine ? h('button', { class: 'lnk', onclick: async () => {
              const { error } = await sb.rpc('cancel_leave', { p_id: r.id });
              if (error) toast(errText(error), 'err'); else { await sync(); }
            } }, t('cancel')) : null),
          statusPill(r.status)))), { flush: true }),
    failedList());
}

async function teamView() {
  if (!navigator.onLine) return h('div', { class: 'banner warn' }, t('offline'));
  const today = new Date(); today.setHours(0, 0, 0, 0);
  const [lv, pu] = await Promise.all([
    sb.from('leave_requests').select('*').eq('status', 'pending').neq('employee_id', me!.employee!.id).order('start_date'),
    sb.from('punches').select('*').neq('employee_id', me!.employee!.id).gte('device_time', today.toISOString()).order('device_time', { ascending: false }),
  ]);
  if (lv.error || pu.error) return h('div', { class: 'banner bad' }, errText(lv.error || pu.error));
  const needMfa = async () => ensureMfa(root, () => render());
  const decide = async (r: Leave, d: 'approved' | 'rejected') => {
    if (!(await needMfa())) return;
    const noteText = d === 'rejected' ? (prompt(t('note')) ?? '') : '';
    const { error } = await sb.rpc('decide_leave', { p_id: r.id, p_decision: d, p_note: noteText || null });
    if (error) toast(errText(error), 'err'); else toast(t('saved'));
    render();
  };
  const voidIt = async (p: Punch) => {
    const why = prompt(t('voidReason'));
    if (!why) return;
    if (!(await needMfa())) return;
    const { error } = await sb.rpc('void_punch', { p_id: p.id, p_reason: why });
    if (error) toast(errText(error), 'err'); else toast(t('saved'));
    render();
  };
  const leaves = lv.data as Leave[];
  const punches = pu.data as Punch[];
  return h('div', null,
    h('div', { class: 'kpis' },
      h('div', { class: leaves.length ? 'kpi amb' : 'kpi' }, h('div', { class: 'v' }, leaves.length), h('div', { class: 'l' }, t('pendingLeave'))),
      h('div', { class: 'kpi' }, h('div', { class: 'v' }, punches.length), h('div', { class: 'l' }, t('teamToday')))),
    card(t('toDecide'), !leaves.length ? h('div', { class: 'empty' }, t('nothing')) : h('ul', { class: 'list' }, leaves.map((r) => h('li', null,
      h('div', { class: 'grow' },
        h('div', { class: 'b' }, r.employee_name ?? ''),
        h('div', { class: 'sm' }, r.leave_type, ' · ', fmtDate(r.start_date, lang), r.end_date !== r.start_date ? ' → ' + fmtDate(r.end_date, lang) : '', ` · ${r.days} ${t('days')}`),
        r.reason ? h('div', { class: 'xs mut' }, r.reason) : null),
      h('div', { class: 'row' }, h('button', { class: 'btn p sm', onclick: () => decide(r, 'approved') }, t('approve')),
        h('button', { class: 'btn sm d', onclick: () => decide(r, 'rejected') }, t('reject')))))), { flush: true }),
    card(t('teamToday'), !punches.length ? h('div', { class: 'empty' }, t('nothing')) : h('ul', { class: 'list' }, punches.map((p) => h('li', null,
      h('div', { class: 'grow' },
        h('div', null, h('span', { class: 'b' }, p.employee_name ?? ''), ' · ', t(p.kind === 'in' ? 'checkIn' : 'checkOut'), ' ',
          h('span', { class: 'mono' }, new Date(p.device_time).toLocaleTimeString(lang === 'th' ? 'th-TH' : 'en-GB', { hour: '2-digit', minute: '2-digit' }))),
        h('div', { class: 'xs mut' }, [p.site_name, p.method === 'code' ? t('byCode') : p.inside_fence ? t('inside') : t('outside'), p.offline ? t('offline') : ''].filter(Boolean).join(' · '))),
      p.voided ? h('span', { class: 'pill red' }, t('voided')) : h('button', { class: 'btn sm', onclick: () => voidIt(p) }, t('voidEntry'))))), { flush: true }),
    ...(await teamExtras(ctx())));
}

async function addPasskey() {
  if (await needsStepUp() && !(await ensureMfa(root, () => render()))) return;
  const err = await savePasskey();
  if (err) { toast(err, 'err'); return; }
  toast(t('passkeySaved'));
  localStorage.setItem(offerKey(), '1');
  await loadPasskeys();
  render();
}

async function passkeysCard() {
  if (!passkeysAvailable() || !navigator.onLine) return null;
  if (await needsStepUp()) {
    return card(t('passkeys'), [h('div', { class: 'mut sm' }, t('passkeyStepUp')),
      h('div', { class: 'row' }, h('button', { class: 'btn', onclick: addPasskey }, t('passkeySave')))]);
  }
  const { data, error } = await sb.auth.passkey.list();
  if (error) return card(t('passkeys'), h('div', { class: 'xs mut' }, errText(error)));
  const keys = data ?? [];
  return card(t('passkeys'), [
    keys.length ? h('ul', { class: 'list' }, keys.map((k) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, k.friendly_name || t('passkeys')),
        h('div', { class: 'xs mut' }, fmtDate(k.created_at.slice(0, 10), lang), k.last_used_at ? ` · ${t('lastUsed')} ${fmtDateTime(k.last_used_at, lang)}` : '')),
      h('button', { class: 'btn sm d', onclick: async () => {
        const { error: e } = await sb.auth.passkey.delete({ passkeyId: k.id });
        if (e) toast(errText(e), 'err');
        await loadPasskeys(); render();
      } }, t('remove'))))) : h('div', { class: 'mut sm' }, t('passkeyNone')),
    h('div', { class: 'row' }, h('button', { class: 'btn', onclick: addPasskey }, t('passkeySave'))),
  ], { flush: false });
}

async function moreView() {
  return h('div', null,
    card(t('profile'), [
      h('div', { class: 'b' }, me!.employee!.full_name),
      h('div', { class: 'mut sm' }, me!.employee!.email),
    ]),
    await passkeysCard(),
    card(null, h('div', { class: 'row' },
      h('button', { class: 'btn', onclick: () => { toggleLang(); render(); } }, t('language')),
      h('a', { class: 'btn', href: '../' }, '← ' + t('appName')),
      h('button', {
        class: 'btn d',
        onclick: async () => {
          const mine = (await outbox.all()).filter((p) => p.user_id === me!.user_id);
          const waiting = mine.filter((p) => !p.error).length;
          if (waiting && !confirm(`${waiting} ${t('waiting')}. ${t('signOut')}?`)) return;
          for (const p of mine) await outbox.remove(p.id);
          await cache.clear();
          await signOut();
        },
      }, t('signOut')))),
    h('div', { class: 'banner info sm' }, t('install')));
}

start().catch((e) => mount(root, h('div', { class: 'auth' }, h('div', { class: 'box' }, errText(e), h('button', { class: 'go', onclick: () => location.reload() }, t('retry'))))));
