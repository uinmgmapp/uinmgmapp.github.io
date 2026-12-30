import '../../packages/shared/fonts';
import '../../packages/shared/styles.css';
import { textSize, setTextSize, type TextSize } from './textsize';
import { sb, whoami, errText, isNetworkError, type Whoami, can } from '../../packages/shared/supabase';
import { requireSession, ensureMfa, signOut, notice, passkeysAvailable, savePasskey, aal, confirmItsYou, stepOk } from '../../packages/shared/auth';
import { card, sheet } from '../../packages/shared/shell';
import { icon } from '../../packages/shared/icons';
import { code128 } from '../../packages/shared/barcode';
import { scanQr } from '../../packages/shared/qrscan';
import { isPhone } from '../../packages/shared/device';
import { h, mount, toast, fmtDateTime, fmtDate, todayIso } from '../../packages/shared/ui';
import { t, toggleLang, lang, type Key } from '../../packages/shared/i18n';
import { CONFIG } from '../../packages/shared/config';
import { outbox, cache, type OutboxItem } from './store';
import { profileApp, itApp, visitorsApp, handoversCard, learnApp, openCourse, leaveLearning } from './self';
import { loadMine, mineView, reqView, newReqSheet, teamPcCard, type Req } from './pr';
import { licensed, expired } from '../../packages/shared/nav';
import { supportCard } from '../portal/support';
import { pointsView, loadPoints, coinBadge } from '../../packages/shared/points';
import { alertBanners, teamList, boardView, startSheet, alertsCard, bt, type BcpMe, type BcpEvent, type Hooks } from '../../packages/shared/bcp';
/** Licence each Self tile needs (Admin > App licences). */
const TILE_LICENCE: Record<string, string> = { leave: 'hr', time: 'hr', profile: 'hr', supplies: 'facility', visitors: 'facility', assets: 'assets', training: 'training', itaccess: 'it', purchase: 'procurement', docs: 'documents', points: 'hr' };
const lic = (k: string) => licensed(me!, TILE_LICENCE[k] ?? k);
import { relock, canLock } from './lock';
import { type Sub, type Ctx, type Asset, downloadOps, todayExtras, jobView, assetView, faultForm, incidentForm, logForm, teamExtras, assetCodeFrom } from './ops';
import { type TileKey, myTasks, myTiles, workHome, taskView, countView, zoomPhoto } from './tasks';
import { newerPublished, updateReady, reloadInto, resumeView } from './update';
/** Rights that make someone a supervisor in the field app (shows Team). */
const SUP_RIGHTS = ['inspect.assign', 'itpm.assign', 'patrol.assign', 'count.assign', 'lead.incidents'];

type Punch = { id: string; employee_id: string; employee_name?: string; kind: 'in' | 'out'; site_name?: string | null; method: string;
  distance_m: number | null; inside_fence: boolean; device_time: string; offline: boolean; voided: boolean; void_reason?: string | null;
  work_date?: string | null; late_min?: number | null; early_min?: number | null };
type Shift = { id: string; code: string; name: string; name_th: string | null; start_time: string; end_time: string; grace_min: number; early_min: number; days: number[]; day_times?: Record<string, { start: string; end: string }> };
type Leave = { id: string; employee_id: string; employee_name?: string; leave_type: string; start_date: string; end_date: string;
  part: string; days: number; reason: string | null; status: string; decision_note?: string | null; decided_at?: string | null };
type LeaveType = { code: string; name: string; name_th: string | null; sensitive: boolean };
type Bal = { leave_type: string; name: string; name_th: string | null; allowance: number; used: number; pending: number; remaining: number };
type MyAsset = { id: string; code: string; name: string; name_th: string | null; asset_type: string | null; group_name: string; serial_no: string | null;
  category?: string | null; site_id?: string | null; site_name?: string | null; location?: string | null; make?: string | null; model?: string | null;
  photo_path?: string | null; status?: string | null; received_at?: string | null };
type Profile = { employee_no: string | null; full_name: string; full_name_th: string | null; nickname: string | null; email: string; phone: string | null;
  position: string | null; joined_on: string | null; employment_type: string | null; unit: string; site: string; supervisor: string };
type Dev = { session_id: string; kind: string; label: string | null; signed_in: string; last_seen: string; this_device: boolean };

const root = document.getElementById('app')!;
// If the app is still on its loading screen after 12 seconds, offer a way out: try again, or drop this
// phone's saved copy of the app (not the waiting outbox or the sign-in) and load a fresh one.
setTimeout(() => {
  if (!root.querySelector('.boot')) return;
  const fresh = async () => {
    try {
      const regs = (await navigator.serviceWorker?.getRegistrations?.()) ?? [];
      await Promise.all(regs.map((r) => r.unregister()));
      const keys = 'caches' in window ? await caches.keys() : [];
      await Promise.all(keys.filter((k) => k.startsWith('field-')).map((k) => caches.delete(k)));
    } catch { /* reload anyway */ }
    location.reload();
  };
  root.querySelector('.boot')!.append(h('p', { class: 'sm' }, t('slowStart')),
    h('div', { class: 'row' }, h('button', { class: 'btn p', onclick: () => location.reload() }, t('retry')), h('button', { class: 'btn', onclick: fresh }, t('freshStart'))));
}, 12_000);
const TOKEN_KEY = `sb-${new URL(CONFIG.supabaseUrl).hostname.split('.')[0]}-auth-token`;
type View = 'home' | 'self' | 'work' | 'team' | 'more';
let view: View = 'home';
// Work shows the field tasks the person has rights to; with two or more, workApp is the one opened from its tile
let workApp: TileKey | null = null;
// a screen opened on top of a tab: a job, an asset, or a report form
let sub: Sub | null = location.hash.includes('asset=') ? { kind: 'asset', code: assetCodeFrom(location.hash) } : null;
if (sub) { view = 'work'; history.replaceState(null, '', location.pathname); }
{ const rv = resumeView(); if (!sub && rv && ['home', 'self', 'work', 'team', 'more'].includes(rv)) view = rv as View; }
let me: Whoami | undefined;
// BCP: the alert running now (kept on the phone) and the coordinator's board when open
let bcpBoardId: string | null = null;
const openFromHash = (hash: string) => {
  if (hash.startsWith('#team')) { view = 'team'; sub = null; bcpBoardId = null; }
  else if (hash.startsWith('#bcp') || hash.startsWith('#approve')) { view = 'home'; sub = null; bcpBoardId = null; }
  else if (hash.startsWith('#more')) { view = 'more'; sub = null; bcpBoardId = null; }
};
if (!sub) openFromHash(location.hash);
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
  const st = (await cache.get<Record<string, unknown>>('settings')) ?? {};
  const p = await cache.get<Profile>('profile');
  const empNo = p?.employee_no ?? me.employee.employee_no ?? '';
  const label = st['field.lock_shows'] === 'name' || !empNo ? me.employee.full_name : `${t('empNo')} ${empNo}`;
  await relock(root, { userId: me.user_id, email: me.employee.email, label });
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
    // a tapped emergency notification while the app is open
    navigator.serviceWorker.addEventListener('message', (e: MessageEvent) => {
      const url = (e.data as { bcp?: string } | null)?.bcp;
      if (typeof url === 'string' && url.startsWith('/field/')) { openFromHash(url.slice(url.indexOf('#'))); void sync(); }
    });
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
  if (me.field_on === false) {
    notice(root, t('tileField'), lang === 'th' ? 'บริษัทของคุณยังไม่ได้เปิดใช้แอปภาคสนาม ผู้ดูแลระบบเปิดได้ที่ Admin > แอปภาคสนาม'
      : 'The field app isn\'t turned on for your company yet. Your admin can turn it on in Admin > Field app.', h('button', { class: 'go', onclick: signOut }, t('signOut')));
    return;
  }
  relockMin = Number(((await cache.get<Record<string, unknown>>('settings')) ?? {})['field.relock_minutes'] ?? 5);
  await checkLock();
  window.addEventListener('pagehide', markAway);
  window.addEventListener('online', () => { render(); sync(); });
  window.addEventListener('offline', () => render());
  document.addEventListener('visibilitychange', async () => {
    if (document.visibilityState === 'hidden') { markAway(); return; }
    await checkLock();
    sync();
    void checkForUpdate(true);
  });
  setInterval(sync, 60_000);
  setInterval(() => { if (document.visibilityState === 'visible') void checkForUpdate(); }, 15 * 60_000);
  await loadPasskeys();
  await render();
  sync();
}

// ---------- sync ----------
const RPC: Record<string, string> = { punch: 'punch', leave: 'request_leave', fault: 'report_fault', start: 'start_work',
  work: 'save_work', log: 'add_log', incident: 'report_incident', patrol: 'patrol_scan', stock: 'stock_request', checkin: 'trn_check_in', bcp: 'bcp_ack', count: 'count_mark' };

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
  return { me: me!, root, pending, queue, checkIn: (raw: string) => trainingCheckIn(raw), go: (s) => { sub = s; bcpBoardId = null; window.scrollTo(0, 0); render(); }, render: () => { render(); } };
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
    if (!sub || sub.kind === 'job' || sub.kind === 'asset' || sub.kind === 'count') { if (!document.querySelector('dialog[open]')) render(); }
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
  await refreshSelf(w).catch((e) => console.warn(e));
  const ap = await sb.rpc('approval_pending');
  if (!ap.error) await cache.set('approvals', ap.data);
  const bc = await sb.rpc('bcp_me');
  if (!bc.error) await cache.set('bcp', bc.data);
  const st = await sb.rpc('field_settings');
  if (!st.error && st.data) { await cache.set('settings', st.data); relockMin = Number((st.data as Record<string, unknown>)['field.relock_minutes'] ?? 5); }
}

/** What Self, Home's notices and More show: balance, assets held, handovers, team requests, profile. */
async function refreshSelf(w: Whoami) {
  const id = w.employee!.id;
  const isSup = SUP_RIGHTS.some((r) => can(w, 'field', r)) || w.reports > 0;
  const [bal, as, ho, tl, emp, sup, shift, pa] = await Promise.all([
    sb.rpc('leave_balance', { p_employee: null, p_year: null }),
    sb.from('assets').select('id, code, name, name_th, asset_type, group_name, serial_no, category, site_id, site_name, location, make, model, photo_path, status').eq('assigned_to', id).neq('status', 'retired').order('code'),
    sb.from('asset_handovers').select('id', { count: 'exact', head: true }).eq('to_id', id).eq('status', 'pending'),
    isSup ? sb.from('leave_requests').select('id', { count: 'exact', head: true }).eq('status', 'pending').neq('employee_id', id) : Promise.resolve({ count: 0, error: null }),
    sb.from('employees').select('*').eq('id', id).maybeSingle(),
    sb.rpc('my_supervisor'),
    sb.rpc('my_shift'),
    // purchase requests where I am the named approver (decided in Team)
    sb.from('pc_approvals').select('id', { count: 'exact', head: true }).eq('can_decide', true).in('kind', ['supervisor', 'ladder', 'it_mgr', 'accounting', 'md']).or(`approver_id.eq.${id},backup_id.eq.${id}`),
  ]);
  const [si, sr, tr, lc, se, ak, hd] = await Promise.all([
    sb.from('stock_items').select('id, code, name, name_th, variant, unit, category').eq('active', true).eq('can_request', true).order('category').order('name').order('variant'),
    sb.from('stock_requests').select('id, ref, status, site_code, created_at, reason, lines').eq('employee_id', id).order('created_at', { ascending: false }).limit(30),
    sb.from('trn_assignments').select('id, course_id, course_code, course_title, course_title_th, course_kind, course_link, hours, due_on, status, completed_on, result, score').eq('employee_id', id).in('status', ['assigned', 'done']).order('due_on').limit(100),
    sb.from('trn_licences').select('id, name, name_th, issuer, expires_on, live_status').eq('employee_id', id).in('status', ['to_check', 'verified', 'rejected']).order('expires_on'),
    sb.from('trn_session_people').select('session_id, checked_in_at, result').eq('employee_id', id).order('added_at', { ascending: false }).limit(30),
    sb.from('trn_resources').select('id, title, title_th, ack_due_on').eq('needs_my_ack', true).order('ack_due_on'),
    // when each asset I hold was handed to me (newest accepted handover)
    sb.from('asset_handovers').select('asset_id, responded_at').eq('to_id', id).eq('status', 'accepted').order('responded_at', { ascending: false }),
  ]);
  if (!se.error) {
    const ids = (se.data as { session_id: string }[]).map((x) => x.session_id);
    const ss = ids.length ? await sb.from('trn_sessions').select('id, ref, course_title, course_title_th, starts_at, ends_at, place, site_name, trainer, status, mode, meeting_link').in('id', ids).neq('status', 'cancelled') : { data: [], error: null };
    if (!ss.error) await cache.set('sessions', (ss.data as MySes[]).map((x) => ({ ...x, checked_in_at: (se.data as { session_id: string; checked_in_at: string | null }[]).find((y) => y.session_id === x.id)?.checked_in_at ?? null })));
  }
  if (!tr.error) await cache.set('training', tr.data);
  if (!ak.error) await cache.set('acks', ak.data);
  if (!lc.error) await cache.set('licences', lc.data);
  if (!si.error) await cache.set('stock_items', si.data);
  if (!sr.error) await cache.set('myreqs', sr.data);
  if (!shift.error) await cache.set('shift', shift.data ?? null);
  if (!bal.error) await cache.set('balance', bal.data);
  if (!as.error) {
    const since = new Map<string, string>();
    if (!hd.error) for (const x of (hd.data ?? []) as { asset_id: string; responded_at: string | null }[]) if (x.responded_at && !since.has(x.asset_id)) since.set(x.asset_id, x.responded_at);
    await cache.set('myassets', (as.data as MyAsset[]).map((a) => ({ ...a, received_at: since.get(a.id) ?? null })));
  }
  await cache.set('counts', { handovers: ho.count ?? 0, team: (tl.count ?? 0) + (pa.count ?? 0), pc: pa.count ?? 0 });
  const e = emp.data as Record<string, string | null> | null;
  if (e) {
    const [u, st] = await Promise.all([
      e.unit_id ? sb.from('units').select('name').eq('id', e.unit_id).maybeSingle() : Promise.resolve({ data: null }),
      e.site_id ? sb.from('sites').select('name').eq('id', e.site_id).maybeSingle() : Promise.resolve({ data: null }),
    ]);
    const prof: Profile = { employee_no: e.employee_no, full_name: e.full_name ?? '', full_name_th: e.full_name_th, nickname: e.nickname, email: e.email ?? '',
      phone: e.phone, position: e.position, joined_on: e.joined_on, employment_type: e.employment_type,
      unit: (u.data as { name?: string } | null)?.name ?? '', site: (st.data as { name?: string } | null)?.name ?? '', supervisor: (sup.data as string | null) ?? '' };
    await cache.set('profile', prof);
    // keep the ID card photo on the phone, so the card works offline
    if (e.photo_path) {
      const { data: blob } = await sb.storage.from('staff-photos').download(e.photo_path);
      if (blob) await cache.set('photo', await new Promise<string>((ok) => { const r = new FileReader(); r.onload = () => ok(String(r.result)); r.readAsDataURL(blob); }));
    } else await cache.set('photo', null);
  }
}

// ---------- location ----------
function locate(): Promise<GeolocationPosition | null> {
  return new Promise((resolve) => {
    if (!('geolocation' in navigator)) return resolve(null);
    navigator.geolocation.getCurrentPosition(resolve, () => resolve(null), { enableHighAccuracy: true, timeout: 15000, maximumAge: 30000 });
  });
}

// ---------- views ----------
// supervising rights (Admin > Users Management > Roles & rights), or people reporting to them
const isSup = () => SUP_RIGHTS.some((r) => can(me!, 'field', r)) || me!.reports > 0;
const tasks = () => myTasks(me!, (k) => licensed(me!, k));
const tiles = () => myTiles(me!, (k) => licensed(me!, k));
const workOn = () => tasks().length > 0;

/** My answer to an alert: queued, so it is kept with the phone's time even without signal. */
async function bcpAnswer(ev: BcpEvent, answer: string, note: string | null) {
  const pos = answer === 'help' ? await locate() : null;
  const id = crypto.randomUUID();
  await queue({ id, kind: 'bcp', label: `${ev.ref} · ${answer === 'safe' ? bt('safe') : answer === 'help' ? bt('help') : bt('na')}`,
    args: { p_event: ev.id, p_answer: answer, p_note: note, p_device_time: new Date().toISOString(), p_lat: pos?.coords.latitude ?? null, p_lng: pos?.coords.longitude ?? null } });
  // show the answer straight away, also offline
  const m = await cache.get<BcpMe>('bcp');
  if (m) { for (const e of m.events) if (e.id === ev.id && e.me) { e.me.answer = answer; e.me.answered_at = new Date().toISOString(); } await cache.set('bcp', m); }
  render();
}
const bcpHooks = (): Hooks => ({
  mfa: () => ensureMfa(root, () => render()),
  redraw: () => { void sync(); render(); },
  answer: bcpAnswer,
  openTeam: () => { view = 'team'; sub = null; bcpBoardId = null; window.scrollTo(0, 0); render(); },
  openBoard: (ev) => { bcpBoardId = ev.id; sub = null; window.scrollTo(0, 0); render(); },
});
type ApReq = { id: string; label: string | null; choices: number[]; created_at: string; expires_at: string };
/** A computer is asking to confirm it's me: pick the number it shows, then Face ID or fingerprint. */
function approvalBanners(list: ApReq[]): HTMLElement[] {
  const live = list.filter((a) => new Date(a.expires_at).getTime() > Date.now());
  const drop = async (id: string) => { await cache.set('approvals', ((await cache.get<ApReq[]>('approvals')) ?? []).filter((x) => x.id !== id)); };
  return live.map((a) => {
    const pick = async (n: number) => {
      if (!navigator.onLine) { toast(t('offline'), 'err'); return; }
      if (!(await confirmItsYou())) return;
      const { data, error } = await sb.rpc('approval_decide', { p_id: a.id, p_pick: n, p_ok: true });
      if (error) toast(errText(error), 'err');
      else toast(data === 'approved' ? t('apApproved') : t('approveWrong'), data === 'approved' ? undefined : 'err');
      await drop(a.id); render();
    };
    const notMe = async () => {
      if (!confirm(t('apNotMeSure'))) return;
      const { error } = await sb.rpc('approval_decide', { p_id: a.id, p_pick: null, p_ok: false });
      if (error) toast(errText(error), 'err'); else toast(t('apDenied'));
      await drop(a.id); render();
    };
    return h('section', { class: 'apban', role: 'alert' },
      h('b', null, t('apTitle')),
      h('div', { class: 'sm' }, `${a.label ?? 'Workplace'} ${t('apAsk')}`),
      h('div', { class: 'apnums' }, ...a.choices.map((n) => h('button', { class: 'btn', type: 'button', onclick: () => pick(n) }, String(n)))),
      h('button', { class: 'btn ghost sm d', type: 'button', onclick: notMe }, t('apNotMe')));
  });
}

async function bcpBoardPage() {
  const back = h('button', { class: 'btn sm', onclick: () => { bcpBoardId = null; render(); } }, '← ', t('back'));
  if (!navigator.onLine) return h('div', null, back, h('div', { class: 'banner warn' }, t('offline')));
  return h('div', null, h('div', { class: 'row' }, back), await boardView(bcpBoardId!, bcpHooks()));
}

// ---------- auto-update ----------
/** Nothing is open that an update would interrupt: no job, form, lesson, board or sheet, nothing being typed, nothing sending. */
function idleForUpdate() {
  const a = document.activeElement;
  return !locked && !sub && !workApp && !selfApp && !prOpen && !teamPr && !bcpBoardId && !syncing
    && !document.querySelector('dialog[open]') && !(a && /^(INPUT|TEXTAREA|SELECT)$/.test(a.tagName));
}
// Ask, never update by surprise: once per return to the app, and only while nothing is open.
let updAsked = false;
function askUpdate() {
  if (updAsked || !idleForUpdate()) return;
  updAsked = true;
  const { close } = sheet(t('updReady'), [h('p', { class: 'sm' }, t('updText'))],
    [h('button', { type: 'button', class: 'btn p', onclick: () => { close(); reloadInto(view); } }, t('updNow'))]);
}
async function checkForUpdate(force = false) {
  if (force) updAsked = false;
  if (await newerPublished(force)) askUpdate();
}

async function render() {
  if (locked) return;
  // a newer version was found while something was open: ask once the person is back on a tab
  if (updateReady()) setTimeout(askUpdate, 0);
  pending = (await outbox.all()).filter((p) => p.user_id === me!.user_id);
  const counts = (await cache.get<{ handovers: number; team: number; pc?: number }>('counts')) ?? { handovers: 0, team: 0, pc: 0 };
  const failed = pending.filter((p) => p.error).length;
  const tabBtn = (k: View, ic: string, label: string, badge = 0) => h('button', { class: view === k && !sub ? 'on' : '', 'aria-label': label,
    onclick: () => { if (k === 'self') { selfApp = null; myAssetOpen = null; } teamPr = null; view = k; sub = null; bcpBoardId = null; window.scrollTo(0, 0); render(); } },
    h('span', { class: 'ti' }, icon(ic), badge ? h('span', { class: 'badge' }, badge > 9 ? '9+' : badge) : null), h('span', { class: 'tl' }, label));
  const c = ctx();
  const bcp = await cache.get<BcpMe>('bcp');
  const leadsNow = (bcp?.events ?? []).some((e) => e.team_open > 0);
  const banners = sub || bcpBoardId ? [] : [...approvalBanners((await cache.get<ApReq[]>('approvals')) ?? []), ...alertBanners(bcp ?? null, bcpHooks())];
  const body = bcpBoardId ? await bcpBoardPage() : sub ? (sub.kind === 'job' ? await jobView(c, sub.id) : sub.kind === 'asset' ? await assetView(c, sub.code)
      : (sub.kind === 'fault' || sub.kind === 'incident') ? await reportPage(c, sub.kind, sub.asset) : sub.kind === 'count' ? await countView(c, sub.id) : await logForm(c))
    : view === 'home' ? await homeView() : view === 'self' ? await selfView() : view === 'work' ? await workTab(c) : view === 'team' ? await teamView() : await moreView();
  root.className = 'field';
  mount(root, topBar(), h('div', { class: 'fview' }, syncBar(), ...banners, body),
    h('nav', { class: 'tabs ios' },
      tabBtn('home', 'home', t('home'), failed),
      tabBtn('self', 'user', t('fSelf'), counts.handovers),
      workOn() ? tabBtn('work', 'briefcase', t('work')) : null,
      (isSup() && licensed(me!, 'hr')) || leadsNow || counts.pc ? tabBtn('team', 'users', t('team'), counts.team) : null,
      tabBtn('more', 'gear', t('more'))));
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
  const shift = await cache.get<Shift>('shift');
  const wd = currentWorkDate(shift);
  // this shift day's entries: the server's shift day where known, else worked out on the phone
  const todays = rows.filter((r) => !('punch' in r && r.punch?.voided) && (('punch' in r && r.punch?.work_date) ? r.punch.work_date === wd : workDateOf(r.time, r.kind, shift) === wd));
  const hasIn = todays.some((r) => r.kind === 'in'), hasOut = todays.some((r) => r.kind === 'out');
  const nextKind: 'in' | 'out' = hasIn ? 'out' : 'in';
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
    const done = kind === 'in' ? hasIn : hasOut || !hasIn;
    const btn: HTMLButtonElement = h('button', { class: kind === nextKind && !done ? 'btn p lg' : 'btn lg', disabled: done || undefined,
      onclick: () => doPunch(kind, btn) }, t(kind === 'in' ? 'checkIn' : 'checkOut'));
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
    await homeBar(),
    !licensed(me!, 'hr') ? welcomeCard() : card(null, [
      h('div', { class: 'mut sm' }, fmtDate(today, lang)), clock,
      shift ? h('div', { class: 'shiftline' }, h('span', { class: 'pill acc' }, shift.code), ' ',
        `${lang === 'th' && shift.name_th ? shift.name_th : shift.name}${shiftOn(shift, wd) ? ` · ${shiftOn(shift, wd)!.start}–${shiftOn(shift, wd)!.end}` : ''}`,
        shiftOn(shift, wd) ? null : h('span', { class: 'pill' }, t('fDayOff'))) : h('div', { class: 'shiftline mut' }, t('fNoShift')),
      todayTimes(todays),
      h('div', { class: 'punch' }, b('in'), b('out')),
      msg,
    ]),
    failedList());
}

/** Today while the HR app is off: a welcome with today's date and the time, and no clock in or out (that comes with HR). */
function welcomeCard() {
  const e = me!.employee!;
  const name = lang === 'th' && e.full_name_th ? e.full_name_th : e.full_name;
  const fmt = () => new Date().toLocaleTimeString(lang === 'th' ? 'th-TH' : 'en-GB', { hour: '2-digit', minute: '2-digit' });
  const clock = h('div', { class: 'clock' }, fmt());
  const tick = setInterval(() => { if (!clock.isConnected) { clearInterval(tick); return; } clock.textContent = fmt(); }, 15000);
  return card(null, [
    h('div', { class: 'welcome' }, lang === 'th' ? `ยินดีต้อนรับ ${name}` : `Welcome, ${name}`),
    h('div', { class: 'mut sm' }, new Date().toLocaleDateString(lang === 'th' ? 'th-TH' : 'en-GB', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' })),
    clock,
  ]);
}

function punchLine(r: { kind: 'in' | 'out'; time: string; item?: OutboxItem; punch?: Punch }) {
  const p = r.punch;
  const where = p ? (p.method === 'code' ? t('byCode') : p.inside_fence ? t('inside') : t('outside')) : '';
  return h('li', null,
    h('div', { class: 'grow' }, h('div', { class: 'b' }, t(r.kind === 'in' ? 'checkIn' : 'checkOut'), ' ',
      h('span', { class: 'mono' }, new Date(r.time).toLocaleTimeString(lang === 'th' ? 'th-TH' : 'en-GB', { hour: '2-digit', minute: '2-digit' }))),
      h('div', { class: 'xs mut' }, [p?.site_name, where, p?.distance_m != null && p.method === 'gps' ? `${Math.round(p.distance_m)} m` : '',
        p?.late_min ? `${t('fLate')} ${p.late_min} ${t('fMin')}` : '', p?.early_min ? `${t('fEarly')} ${p.early_min} ${t('fMin')}` : ''].filter(Boolean).join(' · '))),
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

const statusPill = (s: string) => h('span', { class: `pill ${s === 'approved' ? 'grn' : s === 'rejected' ? 'red' : s === 'pending' ? 'amb' : ''}` }, t(s as Key));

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
  const pcMine = await loadMine(me!.employee!.id);
  if (teamPr && pcMine) {
    const r = pcMine.toApprove.find((x) => x.id === teamPr!.id) ?? pcMine.reqs.find((x) => x.id === teamPr!.id);
    if (r) return h('div', null, ...reqView(r, pcMine, { back: () => { teamPr = null; render(); }, again: () => render(), myId: me!.employee!.id, ensureMfa: () => ensureMfa(root, () => render()) }));
    teamPr = null;
  }
  const today = new Date(); today.setHours(0, 0, 0, 0);
  // everything on this tab loads at the same time, not one after another
  const [lv, pu, members, extras] = await Promise.all([
    sb.from('leave_requests').select('*').eq('status', 'pending').neq('employee_id', me!.employee!.id).order('start_date'),
    sb.from('punches').select('*').neq('employee_id', me!.employee!.id).gte('device_time', today.toISOString()).order('device_time', { ascending: false }),
    teamList(bcpHooks()),
    teamExtras(ctx()),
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
    members,
    teamPcCard(pcMine, (r) => { teamPr = r; window.scrollTo(0, 0); render(); }),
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
    ...extras);
}

/** A mock-up of the employee ID card: photo (initials until photos are added), number, name and unit. */
/** The company logo (the same mark as on the asset stickers), drawn in white for the card's top band. */
function companyLogo() {
  const NS = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(NS, 'svg');
  for (const [k, v] of Object.entries({ viewBox: '0 0 244 200', class: 'idlogo', role: 'img', 'aria-label': 'UINFO.WORK' })) svg.setAttribute(k, v);
  const g = document.createElementNS(NS, 'g'); g.setAttribute('transform', 'translate(7.3 6.5) scale(.1315)');
  const path = document.createElementNS(NS, 'path');
  for (const [k, v] of Object.entries({ fill: 'none', stroke: 'currentColor', 'stroke-width': '92', 'stroke-linecap': 'round',
    d: 'M120 286V510A145 145 0 0 0 410 510V235A147.5 147.5 0 0 1 705 235V708A147.5 147.5 0 0 0 1000 708V430A145 145 0 0 1 1290 430V669' })) path.setAttribute(k, v);
  g.appendChild(path); svg.appendChild(g);
  const text = document.createElementNS(NS, 'text');
  for (const [k, v] of Object.entries({ x: '100', y: '161', 'text-anchor': 'middle', fill: 'currentColor', 'font-family': 'Arial,Helvetica,sans-serif',
    'font-size': '30', textLength: '189', lengthAdjust: 'spacingAndGlyphs' })) text.setAttribute(k, v);
  text.textContent = 'UINFO.WORK'; svg.appendChild(text);
  return svg;
}

async function showIdCard() {
  // Face ID or fingerprint each time the card opens (works without signal too, with the passkey saved on this phone)
  if (!(await confirmItsYou({ local: true }))) return;
  const p = await cache.get<Profile>('profile');
  const e = me!.employee!;
  const name = p?.full_name ?? e.full_name;
  const initials = name.split(/\s+/).map((x) => x[0]).slice(0, 2).join('').toUpperCase();
  const photo = await cache.get<string>('photo');
  const empNo = p?.employee_no ?? e.employee_no ?? '';
  const bar = empNo ? code128(empNo) : null;
  const dlg = h('dialog', { class: 'idcard-dlg' });
  // a live date and clock, to the second, so the card cannot be passed off as a screenshot
  const dateEl = h('small'), timeEl = h('b', { class: 'mono' });
  const tick = () => {
    const now = new Date();
    dateEl.textContent = now.toLocaleDateString(lang === 'th' ? 'th-TH' : 'en-GB', { day: 'numeric', month: 'short', year: 'numeric' });
    timeEl.textContent = now.toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false });
  };
  tick();
  const timer = window.setInterval(tick, 1000);
  const close = () => { window.clearInterval(timer); dlg.close(); dlg.remove(); };
  dlg.addEventListener('close', () => window.clearInterval(timer));
  dlg.append(h('div', { class: 'idcard' },
    h('div', { class: 'idtop' }, companyLogo(), h('div', { class: 'idclock', 'aria-live': 'off' }, dateEl, timeEl)),
    photo ? h('img', { class: 'idphoto', src: photo, alt: name }) : h('div', { class: 'idphoto' }, initials),
    bar ? h('div', { class: 'idbar' }, bar, h('div', { class: 'mono xs' }, empNo)) : null,
    h('div', { class: 'idname' }, name),
    p?.full_name_th ? h('div', { class: 'idname-th' }, p.full_name_th) : null,
    h('div', { class: 'idpos' }, p?.position ?? e.position ?? ''),
    photo ? null : h('div', { class: 'idfoot' }, t('fIdMock')),
    h('div', { class: 'idunit' }, p?.unit || '—')),
    h('button', { class: 'btn', onclick: close }, t('close')));
  dlg.addEventListener('click', (ev) => { if (ev.target === dlg) close(); });
  document.body.appendChild(dlg);
  dlg.showModal();
}

const bkk = (d: Date) => new Date(d.getTime() + 7 * 3600e3); // Bangkok wall clock, as the server counts shift days
const isoDow = (ymd: string) => { const d = new Date(ymd + 'T00:00:00Z').getUTCDay(); return d === 0 ? 7 : d; };
/** The shift day an entry belongs to: an overnight shift's early-morning entries count for the day before. */
/** A shift's start and end on one date (each day can differ, e.g. a half day on Saturday); null on a day off. */
function shiftOn(shift: Shift | null | undefined, ymd: string): { start: string; end: string } | null {
  if (!shift) return null;
  const dow = isoDow(ymd);
  if (shift.day_times && Object.keys(shift.day_times).length) return shift.day_times[String(dow)] ?? null;
  return shift.days.includes(dow) ? { start: shift.start_time.slice(0, 5), end: shift.end_time.slice(0, 5) } : null;
}
function workDateOf(iso: string, _kind: 'in' | 'out', shift: Shift | null | undefined) {
  const b = bkk(new Date(iso));
  const hhmm = b.toISOString().slice(11, 16);
  const y = new Date(b); y.setUTCDate(y.getUTCDate() - 1);
  const prev = shiftOn(shift, y.toISOString().slice(0, 10));
  if (prev && prev.end < prev.start && hhmm < prev.end) b.setUTCDate(b.getUTCDate() - 1);
  return b.toISOString().slice(0, 10);
}
const currentWorkDate = (shift: Shift | null | undefined) => workDateOf(new Date().toISOString(), 'in', shift);

/** Today's first clock-in and last clock-out, shown under the clock. */
function todayTimes(todays: { kind: 'in' | 'out'; time: string; punch?: Punch }[]) {
  const ok = todays.filter((r) => !r.punch?.voided);
  const ins = ok.filter((r) => r.kind === 'in').map((r) => r.time).sort();
  const outs = ok.filter((r) => r.kind === 'out').map((r) => r.time).sort();
  const late = ok.find((r) => r.kind === 'in')?.punch?.late_min ?? 0, early = ok.find((r) => r.kind === 'out')?.punch?.early_min ?? 0;
  const hm = (iso?: string) => (iso ? new Date(iso).toLocaleTimeString(lang === 'th' ? 'th-TH' : 'en-GB', { hour: '2-digit', minute: '2-digit' }) : '—');
  return h('div', { class: 'todaytimes' },
    h('div', null, h('label', null, t('checkIn')), h('b', { class: 'mono' }, hm(ins[0])), late ? h('div', { class: 'pill amb' }, `${t('fLate')} ${late} ${t('fMin')}`) : null),
    h('div', null, h('label', null, t('checkOut')), h('b', { class: 'mono' }, hm(outs[outs.length - 1])), early ? h('div', { class: 'pill amb' }, `${t('fEarly')} ${early} ${t('fMin')}`) : null));
}

/** Things that wait on you or changed for you. Returns the rows and how many need action. */
async function alertItems(close: () => void) {
  const counts = (await cache.get<{ handovers: number; team: number; pc?: number }>('counts')) ?? { handovers: 0, team: 0, pc: 0 };
  const since = new Date(Date.now() - 14 * 864e5).toISOString();
  const decided = ((await cache.get<Leave[]>('leave')) ?? []).filter((r) => (r.status === 'approved' || r.status === 'rejected') && r.decided_at && r.decided_at >= since);
  const due = (await todayExtras(ctx())).length ? ((await cache.get<{ assignee_id: string | null; status: string; due_on: string | null }[]>('work')) ?? [])
    .filter((j) => j.assignee_id === me!.employee!.id && ['open', 'in_progress', 'on_hold'].includes(j.status) && j.due_on && j.due_on <= todayIso()).length : 0;
  const failed = pending.filter((p) => p.error).length;
  const go = (fn: () => void) => () => { close(); fn(); render(); };
  const rows: Node[] = [];
  if (failed) rows.push(h('li', null, h('div', { class: 'grow' }, `${t('failed')} (${failed})`), h('span', { class: 'pill red' }, t('fForYou'))));
  if (due) rows.push(h('li', { class: 'r', onclick: go(() => { view = 'work'; workApp = null; sub = null; }) },
    h('div', { class: 'grow' }, `${t('jobsDue')} (${due})`), h('span', { class: 'pill amb' }, t('fForYou'))));
  if (counts.team) rows.push(h('li', { class: 'r', onclick: go(() => { view = 'team'; sub = null; }) },
    h('div', { class: 'grow' }, `${t('fTeamLeave')} (${counts.team})`), h('span', { class: 'pill amb' }, t('fForYou'))));
  if (counts.handovers) rows.push(h('li', null, h('div', { class: 'grow' }, `${t('kToAccept')} (${counts.handovers})`),
    h('button', { class: 'btn sm', onclick: go(() => { view = 'self'; goSelf('assets'); }) }, t('wOpenAssets'))));
  decided.slice(0, 5).forEach((r) => rows.push(h('li', null,
    h('div', { class: 'grow' }, h('div', { class: 'sm' }, `${t('leave')} ${fmtDate(r.start_date, lang)}${r.end_date !== r.start_date ? ' → ' + fmtDate(r.end_date, lang) : ''}`),
      r.decision_note ? h('div', { class: 'xs mut' }, r.decision_note) : null),
    statusPill(r.status))));
  return { rows, action: failed + due + counts.team + counts.handovers };
}

/** Home's top row: the alert bell (with a count) and the ID card button. */
async function homeBar() {
  const dlg = h('dialog', { class: 'sheet alerts-dlg' });
  const close = () => { dlg.close(); dlg.remove(); };
  const { rows, action } = await alertItems(close);
  const open = () => {
    mount(dlg, h('div', { class: 'hd' }, h('h2', null, t('fNotices')), h('button', { type: 'button', class: 'btn ghost sm', onclick: close, 'aria-label': t('close') }, '✕')),
      h('div', { class: 'bd flush' }, rows.length ? h('ul', { class: 'list' }, rows) : h('div', { class: 'empty' }, t('wNothing'))));
    document.body.appendChild(dlg);
    dlg.addEventListener('click', (ev) => { if (ev.target === dlg) close(); });
    dlg.showModal();
  };
  const pts = licensed(me!, 'hr') ? await loadPoints() : null;
  return h('div', { class: 'homebar' },
    // 2026-12-30 user: the employee ID card comes with the HR app
    licensed(me!, 'hr') ? h('button', { class: 'idbtn', onclick: () => showIdCard() }, icon('idcard'), h('span', null, t('fIdCard'))) : h('span'),
    coinBadge(pts, () => { view = 'self'; goSelf('points'); }),
    h('button', { class: 'bellbtn', 'aria-label': t('fNotices'), onclick: open }, icon('bell'),
      action ? h('span', { class: 'badge' }, action > 9 ? '9+' : action) : rows.length ? h('span', { class: 'dot' }) : null));
}

// ---------- self: my leave, assets, attendance, training ----------
type SelfApp = 'leave' | 'assets' | 'time' | 'supplies' | 'training' | 'profile' | 'itaccess' | 'visitors' | 'learn' | 'purchase' | 'docs' | 'points' | 'phone';
let prOpen: Req | null = null;
/** a purchase request opened from Team to approve */
let teamPr: Req | null = null;
type SItem = { id: string; code: string; name: string; name_th: string | null; variant: string | null; unit: string; category: string };
type SReq = { id: string; ref: string; status: string; site_code: string; created_at: string; reason: string | null;
  lines: { name: string; name_th: string | null; variant: string | null; qty: number; issued_qty: number }[] };
let selfApp: SelfApp | null = null;
/** Self > My assets: the asset whose details are open (its id), or null for the list. */
let myAssetOpen: string | null = null;
/** Open a Self page (used from training to reach the learning center, all inside this app). */
function goSelf(k: SelfApp | null, courseId: string | null = null) { myAssetOpen = null; selfApp = k; openCourse(courseId); window.scrollTo(0, 0); render(); }

/** Purchase requests inside the app: my requisitions and goods to confirm (approvals are in Team) (pr.ts, shared with Procurement). */
async function purchaseApp(again: () => void): Promise<Node[]> {
  const m = await loadMine(me!.employee!.id);
  if (prOpen && m) {
    const r = [...m.reqs, ...m.toApprove].find((x) => x.id === prOpen!.id);
    if (r) return reqView(r, m, { back: () => { prOpen = null; render(); }, again, myId: me!.employee!.id, ensureMfa: () => ensureMfa(root, () => render()) });
    prOpen = null;
  }
  return mineView(m, { open: (r) => { prOpen = r; window.scrollTo(0, 0); render(); }, again, newReq: () => void newReqSheet(m?.cats ?? [], null, again) });
}

/** Documents shared with me (Document Center library): open the current PDF, confirm reading where asked. */
async function docsApp(again: () => void): Promise<Node[]> {
  const { data, error } = await sb.rpc('dc_library');
  if (error) return [h('div', { class: 'banner bad' }, errText(error))];
  const rows = (data ?? []) as { id: string; no: string; title: string; title_th: string | null; type_name: string; version: string; read_ack: boolean; acked: boolean; pdf_path: string | null; from_design?: boolean; form_path?: string | null; form_name?: string | null }[];
  const openPdf = async (path: string | null) => {
    if (!path) return;
    const w = window.open('', '_blank');
    if (w) w.opener = null;
    const r = await sb.storage.from('dc-files').createSignedUrl(path, 300);
    if (r.error || !r.data) { w?.close(); toast(errText(r.error), 'err'); return; }
    if (w) w.location.href = r.data.signedUrl; else if (!window.open(r.data.signedUrl, '_blank')) location.href = r.data.signedUrl;
  };
  const todo = rows.filter((x) => x.read_ack && !x.acked);
  return [card(`${t('saDocs')} (${rows.length})${todo.length ? ` · ${todo.length} ${t('fDocsToRead')}` : ''}`, rows.length ? h('ul', { class: 'list' }, rows.map((x) => h('li', null,
    h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, x.no), ' ', lang === 'th' && x.title_th ? x.title_th : x.title), h('div', { class: 'xs mut' }, `${x.type_name} · v${x.version}`)),
    h('div', { class: 'row' },
      x.pdf_path ? h('button', { class: 'btn sm', onclick: () => openPdf(x.pdf_path) }, t('fDocsOpen')) : x.from_design ? h('span', { class: 'xs mut' }, t('fDocsOnPc')) : null,
      x.form_path ? h('button', { class: 'btn sm', title: x.form_name ?? '', onclick: () => openPdf(x.form_path!) }, t('fDocsForm')) : null,
      x.read_ack && !x.acked ? h('button', { class: 'btn sm p', onclick: async () => { const r = await sb.rpc('dc_ack', { p_doc: x.id }); if (r.error) { toast(errText(r.error), 'err'); return; } toast(t('saved')); again(); } }, t('fDocsRead')) : null,
      x.read_ack && x.acked ? h('span', { class: 'pill grn' }, '✓') : null)))) : h('div', { class: 'empty' }, t('fDocsNone')), { flush: true })];
}

/** Self > My phone: the activated phones, and a code for moving to a new phone. */
async function phoneApp(again: () => void): Promise<Node[]> {
  const th = lang === 'th';
  if (!navigator.onLine) return [h('div', { class: 'banner info' }, t('offline'))];
  const { data, error } = await sb.rpc('my_phones');
  if (error) return [h('div', { class: 'banner bad' }, errText(error))];
  const phones = (data ?? []) as { device_key: string; label: string | null; activated_at: string }[];
  const here = localStorage.getItem('uinmgm-device');
  const codeBox = h('div');
  const getCode = h('button', { class: 'btn p', onclick: async () => {
    const r = await sb.rpc('activation_code_new', { p_employee: null });
    if (r.error) { toast(errText(r.error), 'err'); return; }
    const c = r.data as { code: string };
    mount(codeBox, h('div', { class: 'code6' }, c.code), h('div', { class: 'mut sm' },
      th ? 'กรอกรหัสนี้ในแอปภาคสนามบนโทรศัพท์เครื่องใหม่ ใช้ได้ 15 นาทีและครั้งเดียว' : 'Type this in the field app on your new phone. It works for 15 minutes and only once.'));
  } }, th ? 'ขอรหัสเปิดใช้' : 'Get activation code');
  return [
    card(th ? 'โทรศัพท์ที่เปิดใช้' : 'Activated phones', phones.length ? h('ul', { class: 'list' }, phones.map((p) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, p.label ?? '—', ' ', here && p.device_key === here ? h('span', { class: 'pill grn' }, t('thisDevice')) : null),
        h('div', { class: 'xs mut' }, `${th ? 'เปิดใช้เมื่อ' : 'Activated'} ${fmtDateTime(p.activated_at, lang)}`)),
      here && p.device_key === here ? null : h('button', { class: 'btn sm ghost', onclick: async () => {
        if (!confirm(th ? 'โทรศัพท์เครื่องนั้นจะต้องใช้รหัสใหม่ก่อนใช้แอปภาคสนามอีกครั้ง ลบหรือไม่' : 'That phone will need a new code before the field app works on it again. Remove it?')) return;
        const r = await sb.rpc('phone_remove', { p_device: p.device_key, p_employee: null });
        if (r.error) { toast(errText(r.error), 'err'); return; }
        toast(t('saved')); again();
      } }, th ? 'ลบ' : 'Remove')))) : h('div', { class: 'empty' }, t('wNothing')), { flush: true }),
    card(th ? 'ย้ายไปใช้โทรศัพท์เครื่องใหม่?' : 'Moving to a new phone?', [
      h('div', { class: 'mut sm' }, th ? 'เปิดแอปภาคสนามบนโทรศัพท์เครื่องใหม่ แล้วขอรหัสที่นี่ เครื่องใหม่จะแทนที่เครื่องเดิม'
        : 'Open the field app on the new phone, then get a code here. The new phone replaces this one.'),
      h('div', { class: 'xs mut mono' }, location.origin + '/field/'),
      h('div', { class: 'row' }, getCode), codeBox]),
  ];
}

/** Self: one tile per function (icon over label, two per row); a tile opens that function, with a way back. */
async function selfView() {
  const bal = (await cache.get<Bal[]>('balance')) ?? [];
  const mine = (await cache.get<MyAsset[]>('myassets')) ?? [];
  const counts = (await cache.get<{ handovers: number; team: number; pc?: number }>('counts')) ?? { handovers: 0, team: 0, pc: 0 };
  const trn = (await cache.get<MyTrn[]>('training')) ?? [];
  const open = (k: SelfApp | null) => () => { if (k !== 'learn') leaveLearning(); prOpen = null; myAssetOpen = null; selfApp = k; window.scrollTo(0, 0); render(); };
  const shown = selfApp === 'assets' && myAssetOpen ? mine.find((a) => a.id === myAssetOpen) : undefined;
  if (shown) return myAssetView(shown);
  if (selfApp) {
    const back = h('button', { class: 'backbtn', onclick: open(selfApp === 'learn' ? 'training' : null) }, icon('back'), selfApp === 'learn' ? t('fTraining') : t('fBackSelf'));
    const again = () => render();
    const body = selfApp === 'leave' ? [
        bal.length ? card(t('fBalance'), h('div', { class: 'balgrid' }, bal.map((b) => h('div', { class: 'bal' },
          h('div', { class: 'v' }, b.remaining), h('div', { class: 'l' }, lang === 'th' && b.name_th ? b.name_th : b.name),
          h('div', { class: 's' }, `${b.used}/${b.allowance}${b.pending ? ` · ${b.pending} ${t('waiting')}` : ''}`))))) : null,
        await leaveView()]
      : selfApp === 'assets' ? [
        counts.handovers ? await handoversCard(me!, async () => { await refreshSelf(me!).catch(() => undefined); render(); }) : null,
        card(`${t('kHeld')} (${mine.length})`, mine.length ? h('ul', { class: 'list' }, mine.map((a) => h('li', { class: 'r', onclick: () => { myAssetOpen = a.id; window.scrollTo(0, 0); render(); } },
          h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, a.code), ' ', lang === 'th' && a.name_th ? a.name_th : a.name),
            h('div', { class: 'xs mut' }, [a.group_name, a.asset_type, a.serial_no].filter(Boolean).join(' · ')))))) : h('div', { class: 'empty' }, t('wNothing')), { flush: true })]
      : selfApp === 'time' ? [await attendanceCard()]
      : selfApp === 'supplies' ? await suppliesView()
      : selfApp === 'profile' ? await profileApp(me!, again)
      : selfApp === 'itaccess' ? await itApp(me!, again)
      : selfApp === 'visitors' ? await visitorsApp(me!, again)
      : selfApp === 'purchase' ? await purchaseApp(again)
      : selfApp === 'docs' ? await docsApp(again)
      : selfApp === 'points' ? await pointsView(again)
      : selfApp === 'phone' ? await phoneApp(again)
      : selfApp === 'learn' ? await learnApp(me!, async () => { await refreshSelf(me!).catch(() => undefined); render(); })
      : trainingView(trn, (await cache.get<MyLic[]>('licences')) ?? [], (await cache.get<MySes[]>('sessions')) ?? [], (await cache.get<MyAck[]>('acks')) ?? []);
    return h('div', null, back, ...body);
  }
  const main = bal[0];
  const licWarn = ((await cache.get<MyLic[]>('licences')) ?? []).filter((l) => ['expiring', 'expired', 'rejected'].includes(l.live_status)).length;
  const trnOpen = trn.filter((x) => x.status === 'assigned'), trnLate = trnOpen.filter((x) => x.due_on < todayStr()).length + licWarn + ((await cache.get<MyAck[]>('acks')) ?? []).length;
  const leaveWait = pending.filter((p) => p.kind === 'leave').length;
  const myReqWait = ((await cache.get<SReq[]>('myreqs')) ?? []).filter((r) => r.status === 'pending').length;
  const pts = lic('points') ? await loadPoints() : null;
  const tile = (k: SelfApp | null, ic: string, label: string, sub: string, badge = 0, href?: string) => k && k !== 'phone' && !lic(k)
    ? (expired(me!, TILE_LICENCE[k] ?? k) ? h('button', { class: 'stile off', disabled: true }, h('span', { class: 'sti' }, icon(ic)), h('span', { class: 'stl' }, label), h('span', { class: 'sts' }, t('licExpired'))) : null) :
    h(href ? 'a' : 'button', { class: 'stile', onclick: href ? undefined : open(k), href },
      h('span', { class: 'sti' }, icon(ic), badge ? h('span', { class: 'badge' }, badge > 9 ? '9+' : badge) : null),
      h('span', { class: 'stl' }, label), sub ? h('span', { class: 'sts' }, sub) : null);
  // icon size: a list of rows, or 2 or 4 tiles across, kept on this phone
  const saved = localStorage.getItem('field.self_cols');
  const cols = saved === '4' || saved === '1' ? saved : '2';
  const colTabs = h('div', { class: 'seg colpick' }, (['1', '2', '4'] as const).map((c) => h('button', { class: cols === c ? 'on' : '',
    onclick: () => { localStorage.setItem('field.self_cols', c); render(); } }, t(c === '1' ? 'cols1' : c === '2' ? 'cols2' : 'cols4'))));
  return h('div', null, colTabs, h('div', { class: `stiles${cols === '4' ? ' c4' : cols === '1' ? ' c1' : ''}` },
    // Same set and order as the portal's Self Apps (packages/shared/nav.ts selfApps); My phone stays on the portal.
    tile('profile', 'user', t('saProfile'), ''),
    tile('assets', 'box', t('fAssetsTile'), mine.length ? String(mine.length) : t('fNoneYet'), counts.handovers),
    tile('docs', 'file', t('saDocs'), ''),
    tile('points', 'coin', t('ptTitle'), pts?.on ? `${pts.balance} ${t('ptPts')}` : ''),
    tile('leave', 'calendar', t('fLeaveTile'), main ? `${main.remaining} ${t('fDaysLeft')}` : '', leaveWait),
    tile('time', 'clock', t('fTimeTile'), ''),
    tile('supplies', 'bag', t('fSupplies'), myReqWait ? `${myReqWait} ${t('waiting')}` : '', pending.filter((p) => p.kind === 'stock').length),
    tile('training', 'book', t('fTraining'), trnOpen.length ? `${trnOpen.length} ${t('fTrnToDo')}` : t('fTrnNone'), trnLate),
    tile('itaccess', 'key', t('saIt'), ''),
    tile('visitors', 'idcard', t('saVisitors'), ''),
    tile('purchase', 'cart', t('saPurchase'), ''),
    tile('phone', 'phone', t('saPhone'), ''),
    // 2026-12-30 user: Report an incident shows once an app is on, as in Workplace Self
    (me!.apps ?? []).length ? h('button', { class: 'stile', onclick: () => { sub = { kind: 'incident' }; window.scrollTo(0, 0); render(); } },
      h('span', { class: 'sti' }, icon('alert')), h('span', { class: 'stl' }, t('saIncident'))) : null));
}

/** Self > My assets > one asset: picture (tap to enlarge) and its details. Report a fault and Report an incident sit as icons at the top right. */
function myAssetView(a: MyAsset) {
  const name = lang === 'th' && a.name_th ? a.name_th : a.name;
  const asset: Asset = { id: a.id, code: a.code, name: a.name, name_th: a.name_th, category: a.category ?? '', site_id: a.site_id ?? null,
    site_name: a.site_name ?? null, location: a.location ?? null, status: a.status ?? 'active' };
  const canFault = licensed(me!, 'facility') && can(me!, 'field', 'report');
  const act = (ic: string, label: string, kind: 'fault' | 'incident') => h('button', { class: 'btn ibtn', type: 'button', title: label, 'aria-label': label,
    onclick: () => ctx().go({ kind, asset }) }, icon(ic));
  const bar = h('div', { class: 'mabar' },
    h('button', { class: 'backbtn', onclick: () => { myAssetOpen = null; window.scrollTo(0, 0); render(); } }, icon('back'), t('fAssetsTile')),
    h('div', { class: 'row' }, canFault ? act('wrench', t('reportFault'), 'fault') : null, act('alert', t('reportIncident'), 'incident')));
  const pic = h('div', { class: 'avpic' }, h('span', { class: 'xs mut' }, a.photo_path && !navigator.onLine ? t('offline') : t('cvNoPhoto')));
  if (a.photo_path && navigator.onLine) void sb.storage.from('asset-photos').createSignedUrl(a.photo_path, 600).then(({ data }) => {
    if (data?.signedUrl) pic.replaceChildren(h('img', { src: data.signedUrl, alt: name, role: 'button', title: t('cvZoom'), onclick: () => zoomPhoto(data.signedUrl, name) }));
  });
  const row = (k: Key, v: string | null | undefined) => (v ? h('div', { class: 'avrow' }, h('span', { class: 'mut' }, t(k)), h('span', null, v)) : null);
  return h('div', null, bar, card(null, [
    h('div', { class: 'avtop' }, pic, h('div', { class: 'grow' },
      h('div', null, h('span', { class: 'ref' }, a.code)),
      h('div', { class: 'b' }, name),
      a.photo_path && navigator.onLine ? h('div', { class: 'xs mut' }, t('cvZoom')) : null)),
    row('cGroup', a.group_name), row('maType', a.asset_type || a.category || null),
    row('cvBrand', [a.make, a.model].filter(Boolean).join(' · ')), row('cvSerial', a.serial_no),
    row('location', [a.site_name, a.location].filter(Boolean).join(' · ')),
    row('maReceived', a.received_at ? fmtDate(a.received_at, lang) : null),
  ].filter(Boolean) as Node[]));
}

type MyTrn = { id: string; course_id: string; course_code: string; course_title: string; course_title_th: string | null; course_kind: string; course_link: string | null; hours: number | null;
  due_on: string; status: 'assigned' | 'done'; completed_on: string | null; result: string | null; score: number | null };
const todayStr = () => new Date(Date.now() + 7 * 3600e3).toISOString().slice(0, 10);
/** My training: what is still to do (with due dates) and what I have finished. HR's Training Team records results. */
type MyLic = { id: string; name: string; name_th: string | null; issuer: string | null; expires_on: string | null; live_status: string };
type MySes = { id: string; ref: string; course_title: string; course_title_th: string | null; starts_at: string; ends_at: string; place: string | null; site_name: string | null;
  trainer: string | null; status: string; checked_in_at: string | null; mode?: string; meeting_link?: string | null };
/** Scan the trainer's QR to check in to a session. It waits on this phone if there is no signal. */
export async function trainingCheckIn(raw?: string) {
  let code = raw ?? null;
  if (!code) { try { code = await scanQr(t('close')); } catch (e) { toast(errText(e), 'err'); return; } }
  if (!code) return;
  if (!code.trim().startsWith('TRN:')) { toast(t('fTrnNotCode'), 'err'); return; }
  const id = crypto.randomUUID();
  await queue({ id, kind: 'checkin', label: t('fTrnCheckedLabel'), args: { p_id: id, p_code: code.trim(), p_device_time: new Date().toISOString() } });
}
type MyAck = { id: string; title: string; title_th: string | null; ack_due_on: string };
function trainingView(list: MyTrn[], lics: MyLic[], sess: MySes[] = [], acks: MyAck[] = []) {
  const up = sess.filter((s) => s.status === 'planned' && s.ends_at >= new Date().toISOString()).sort((a, b) => a.starts_at.localeCompare(b.starts_at));
  const name = (x: MyTrn) => (lang === 'th' && x.course_title_th ? x.course_title_th : x.course_title);
  const open = list.filter((x) => x.status === 'assigned'), done = list.filter((x) => x.status === 'done').sort((a, b) => (b.completed_on ?? '').localeCompare(a.completed_on ?? ''));
  return [
    h('div', { class: 'row' }, h('button', { class: 'btn p', onclick: () => trainingCheckIn() }, '▣ ' + t('fTrnCheckIn')), h('button', { class: 'btn', onclick: () => goSelf('learn') }, t('fTrnBrowse'))),
    acks.length ? card(`${t('fTrnToConfirm')} (${acks.length})`, h('ul', { class: 'list' }, acks.map((a) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, lang === 'th' && a.title_th ? a.title_th : a.title), h('div', { class: 'xs mut' }, `${t('fTrnConfirmBy')} ${fmtDate(a.ack_due_on, lang)}`)),
      h('button', { class: 'btn sm', onclick: () => goSelf('learn') }, t('fTrnRead'))))), { flush: true }) : null,
    up.length ? card(t('fTrnSessions'), h('ul', { class: 'list' }, up.map((s) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, lang === 'th' && s.course_title_th ? s.course_title_th : s.course_title),
        h('div', { class: 'xs mut' }, [fmtDateTime(s.starts_at, lang), s.place, s.site_name, s.trainer].filter(Boolean).join(' · '))),
      s.mode && s.mode !== 'onsite' && s.meeting_link && /^https:\/\//i.test(s.meeting_link) && Date.parse(s.starts_at) - 30 * 60e3 <= Date.now() ? h('a', { class: 'btn sm', href: s.meeting_link, target: '_blank', rel: 'noopener noreferrer' }, t('fTrnJoin')) : null,
      s.checked_in_at ? h('span', { class: 'pill grn' }, t('fTrnIn')) : null))), { flush: true }) : null,
    card(`${t('fTrnToDoTitle')} (${open.length})`, open.length ? h('ul', { class: 'list' }, open.map((x) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, name(x)), h('div', { class: 'xs mut' }, [x.course_code, x.hours ? `${x.hours} h` : null, `${t('fTrnDue')} ${fmtDate(x.due_on, lang)}`].filter(Boolean).join(' · '))),
      h('button', { class: 'btn sm', onclick: () => goSelf('learn', x.course_id) }, t('fTrnOpen')),
      x.due_on < todayStr() ? h('span', { class: 'pill red' }, t('fTrnLate')) : null))) : h('div', { class: 'empty' }, t('fTrnNothing')), { flush: true }),
    done.length ? card(t('fTrnDone'), h('ul', { class: 'list' }, done.map((x) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, name(x)), h('div', { class: 'xs mut' }, [x.course_code, x.completed_on ? fmtDate(x.completed_on, lang) : null, x.score != null ? `${x.score}%` : null].filter(Boolean).join(' · '))),
      h('span', { class: 'pill grn' }, x.result === 'attended' ? t('fTrnAttended') : t('fTrnPassed'))))), { flush: true }) : null,
    card(t('fLicTitle'), lics.length ? h('ul', { class: 'list' }, lics.map((l) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, lang === 'th' && l.name_th ? l.name_th : l.name),
        h('div', { class: 'xs mut' }, [l.issuer, l.expires_on ? `${t('fLicExp')} ${fmtDate(l.expires_on, lang)}` : t('fLicNoExp')].filter(Boolean).join(' · '))),
      h('span', { class: `pill ${l.live_status === 'valid' ? 'grn' : ['expired', 'rejected'].includes(l.live_status) ? 'red' : 'amb'}` }, t(('fLs_' + l.live_status) as Key))))) : h('div', { class: 'empty' }, t('fLicNone')), { flush: true }),
    h('div', { class: 'mut sm' }, t('fTrnHelp')),
  ];
}

// ---------- supplies: ask Facility for polo shirts, stationery and other items ----------
const itemName = (i: { name: string; name_th: string | null; variant: string | null }) => `${lang === 'th' && i.name_th ? i.name_th : i.name}${i.variant ? ' · ' + i.variant : ''}`;
async function suppliesView() {
  const items = (await cache.get<SItem[]>('stock_items')) ?? [];
  const reqs = (await cache.get<SReq[]>('myreqs')) ?? [];
  const sites = (await cache.get<{ id: string; code: string; name: string; name_th: string | null }[]>('sites')) ?? [];
  const waiting = pending.filter((p) => p.kind === 'stock');
  const pill = (s: string) => h('span', { class: `pill ${s === 'pending' ? 'amb' : s === 'issued' ? 'grn' : s === 'rejected' ? 'red' : ''}` },
    t(({ pending: 'waiting', issued: 'sIssued', rejected: 'sRejected', cancelled: 'sCancelled' } as Record<string, Key>)[s] ?? 'waiting'));
  return [
    h('div', { class: 'row' }, h('button', { class: 'btn p', disabled: !items.length || !sites.length, onclick: () => supplyForm(items, sites) }, '+ ' + t('sNew'))),
    !items.length ? h('div', { class: 'mut sm' }, t('sNoItems')) : !sites.length ? h('div', { class: 'mut sm' }, t('sNoSite')) : null,
    waiting.length ? card(t('savedOffline'), h('ul', { class: 'list' }, waiting.map((w) => h('li', null, h('div', { class: 'grow' }, w.label ?? ''),
      h('span', { class: 'pill amb' }, w.error ? t('failed') : t('waitingSend'))))), { flush: true }) : null,
    card(t('sMine'), reqs.length ? h('ul', { class: 'list' }, reqs.map((r) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, r.lines.map((l) => `${itemName(l)} × ${r.status === 'issued' ? l.issued_qty : l.qty}`).join(', ')),
        h('div', { class: 'xs mut' }, [r.ref, r.site_code, fmtDateTime(r.created_at, lang), r.reason].filter(Boolean).join(' · '))),
      pill(r.status),
      r.status === 'pending' ? h('button', { class: 'btn sm ghost', onclick: async () => {
        const { error } = await sb.rpc('stock_request_cancel', { p_id: r.id });
        if (error) { toast(errText(error), 'err'); return; }
        await cache.set('myreqs', reqs.map((x) => (x.id === r.id ? { ...x, status: 'cancelled' } : x))); render(); } }, t('cancel')) : null))) : h('div', { class: 'empty' }, t('sNone')), { flush: true }),
  ];
}

function supplyForm(items: SItem[], sites: { id: string; code: string; name: string; name_th: string | null }[]) {
  const site = h('select', null, sites.map((s) => h('option', { value: s.id }, `${s.code} · ${lang === 'th' && s.name_th ? s.name_th : s.name}`)));
  const note = h('input', { placeholder: t('sNoteHint') });
  const linesBox = h('div', { class: 'slines' });
  const addLine = () => linesBox.appendChild(h('div', { class: 'row sline' },
    h('select', { class: 'grow' }, items.map((i) => h('option', { value: i.id }, itemName(i)))),
    h('input', { type: 'number', min: 1, max: 500, value: 1, class: 'qtyin', inputmode: 'numeric' })));
  addLine();
  const { close } = sheet(t('sNew'), [
    h('label', { class: 'fl' }, t('sCollect'), site),
    h('div', { class: 'dsec' }, t('sItems')), linesBox,
    h('button', { type: 'button', class: 'btn sm', onclick: addLine }, '+ ' + t('sAddItem')),
    h('label', { class: 'fl' }, t('note'), note),
  ], [h('button', { type: 'submit', class: 'btn p' }, t('send'))], async () => {
    const lines = Array.from(linesBox.querySelectorAll('.sline')).map((row) => ({ item_id: (row.querySelector('select') as HTMLSelectElement).value,
      qty: Number((row.querySelector('input') as HTMLInputElement).value) })).filter((l) => l.qty > 0);
    if (!lines.length) return;
    const id = crypto.randomUUID();
    const label = lines.map((l) => { const i = items.find((x) => x.id === l.item_id); return `${i ? itemName(i) : ''} × ${l.qty}`; }).join(', ');
    close();
    await queue({ id, kind: 'stock', label: `${t('fSupplies')} · ${label}`, args: { p: { id, site_id: site.value, note: note.value.trim(), lines } } });
    render();
  });
  void close;
}

/** Time attendance: every clock-in and clock-out of the last 14 days, newest first, including ones still waiting to send. */
async function attendanceCard() {
  const sent = (await cache.get<Punch[]>('punches')) ?? [];
  const sentIds = new Set(sent.map((p) => p.id));
  const rows = [
    ...pending.filter((p) => p.kind === 'punch' && !sentIds.has(p.id)).map((p) => ({ kind: p.args.p_kind as 'in' | 'out', time: p.args.p_device_time as string, item: p })),
    ...sent.map((p) => ({ kind: p.kind, time: p.device_time, punch: p })),
  ].sort((a, b) => b.time.localeCompare(a.time));
  const days = new Map<string, typeof rows>();
  rows.forEach((r) => { const d = new Date(r.time).toLocaleDateString('en-CA'); days.set(d, [...(days.get(d) ?? []), r]); });
  return card(t('fAttendance'), days.size ? h('div', null, [...days.entries()].map(([d, list]) => [
    h('div', { class: 'dayhd' }, fmtDate(d, lang)),
    h('ul', { class: 'list' }, list.map((r) => punchLine(r))),
  ]).flat()) : h('div', { class: 'empty' }, t('noPunch')), { flush: true });
}

// ---------- work: the field tasks the person has rights to ----------
async function workTab(c: Ctx) {
  try { return await workPage(c); } catch (e) {
    console.error(e);
    return h('div', { class: 'banner bad' }, errText(e));
  }
}

/** Self > Report: tabs for Report a fault (people with the report right) and Report an incident (everyone). Opened from an asset, the form shows alone. */
async function reportPage(c: Ctx, kind: 'fault' | 'incident', asset?: Asset) {
  const canFault = licensed(me!, 'facility') && can(me!, 'field', 'report');
  if (kind === 'fault' && !canFault) kind = 'incident';
  const form = kind === 'fault' ? await faultForm(c, asset) : await incidentForm(c, asset);
  if (asset || !canFault) return form;
  const tabs = h('div', { class: 'seg rtabs' }, (['fault', 'incident'] as const).map((k) => h('button', { class: kind === k ? 'on' : '',
    onclick: () => { if (kind !== k) { sub = { kind: k }; render(); } } }, t(k === 'fault' ? 'reportFault' : 'reportIncident'))));
  return h('div', null, tabs, form);
}

async function workPage(c: Ctx) {
  const all = tasks();
  const list = tiles();
  if (!list.length) return h('div', { class: 'empty' }, t('noTasks'));
  if (list.length === 1) return h('div', null, await taskView(c, list[0], all, null));
  if (workApp && list.includes(workApp)) return taskView(c, workApp, all, () => { workApp = null; window.scrollTo(0, 0); render(); });
  workApp = null;
  return h('div', null, await workHome(c, list, all, (k) => { workApp = k; window.scrollTo(0, 0); render(); }));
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

// More, laid out like Workplace More (user 12-30): tabs Account, Display and App info, each a list of rows.
let moreTab: 'account' | 'display' | 'info' = 'account';
async function moreView() {
  const th = lang === 'th';
  const tabs = h('div', { class: 'ptabs ftabs' }, ([['account', th ? 'บัญชี' : 'Account'], ['display', th ? 'การแสดงผล' : 'Display'], ['info', th ? 'ข้อมูลแอป' : 'App info']] as const)
    .map(([k, l]) => h('button', { type: 'button', class: moreTab === k ? 'on' : '', onclick: () => { moreTab = k; render(); } }, l)));
  const row = (label: string, sub2: string | null, right: Node | string | null, open?: () => void) => h('li', { class: open ? 'clk' : '', onclick: open },
    h('div', { class: 'grow' }, h('div', null, label), sub2 ? h('div', { class: 'xs mut' }, sub2) : null), right ?? '', open ? h('span', { class: 'chev' }, '›') : '');
  const box = (...items: (Node | null)[]) => card(null, h('ul', { class: 'list' }, items.filter(Boolean) as Node[]), { flush: true });
  const inSheet = (title: string, node: Node | null) => { if (node) sheet(title, [node], []); };

  if (moreTab === 'display') {
    const theme = localStorage.getItem('egrc-theme') ?? '';
    const setTheme = (v: string) => {
      if (v) { localStorage.setItem('egrc-theme', v); document.documentElement.dataset.theme = v; }
      else { localStorage.removeItem('egrc-theme'); delete document.documentElement.dataset.theme; }
      render();
    };
    return h('div', null, tabs, box(
      row(th ? 'ภาษา' : 'Language', th ? 'ไทย' : 'English', h('button', { class: 'btn sm', onclick: () => { toggleLang(); render(); } }, t('language'))),
      row(t('theme'), null, h('div', { class: 'row' }, ...[['', t('themeDevice')], ['light', t('themeLight')], ['dark', t('themeDark')]].map(([v, l]) =>
        h('button', { class: `btn sm ${theme === v ? 'p' : ''}`, onclick: () => setTheme(v) }, l)))),
      row(th ? 'ขนาดตัวอักษร' : 'Text size', null, h('div', { class: 'row' },
        ...([['', th ? 'ปกติ' : 'Default'], ['l', th ? 'ใหญ่' : 'Large'], ['xl', th ? 'ใหญ่มาก' : 'Extra large']] as [TextSize, string][]).map(([v, l]) =>
          h('button', { class: `btn sm ${textSize() === v ? 'p' : ''}`, onclick: () => { setTextSize(v); render(); } }, l))))),
      h('div', { class: 'banner info sm' }, t('install')));
  }

  if (moreTab === 'info') {
    if (!navigator.onLine) return h('div', null, tabs, h('div', { class: 'banner info' }, t('offline')));
    const [{ data: info }, { data: tk }] = await Promise.all([sb.rpc('app_info'), sb.rpc('my_tickets')]);
    const pages = ((info ?? []) as { key: string; title: string; body: string | null; title_th?: string | null; body_th?: string | null; version: string | null; published_at: string | null }[])
      .map((p) => (th && p.body_th ? { ...p, title: p.title_th || p.title, body: p.body_th } : p));
    const unread = ((tk ?? []) as { unread: boolean; mine: boolean }[]).filter((x) => x.unread && x.mine).length;
    const show = (p: { title: string; body: string | null; version: string | null; published_at: string | null }) => sheet(p.title, [
      h('div', { class: 'xs mut' }, [p.version ? `${th ? 'ฉบับ' : 'Version'} ${p.version}` : '', p.published_at ? fmtDate(p.published_at.slice(0, 10), lang) : ''].filter(Boolean).join(' · ')),
      h('div', { class: 'infobody' }, p.body ?? '')], []);
    const notYet = th ? 'ยังไม่เผยแพร่' : 'Not released yet';
    const about = pages.find((p) => p.key === 'about');
    // same order as Workplace: Terms, Privacy, Help and support, About
    return h('div', null, tabs, box(
      ...(['terms', 'privacy'] as const).map((k) => {
        const p = pages.find((x) => x.key === k);
        return row(p?.title ?? (k === 'terms' ? (th ? 'ข้อกำหนดการใช้บริการ' : 'Terms of service') : (th ? 'นโยบายความเป็นส่วนตัว' : 'Privacy policy')),
          p?.version ? `${th ? 'ฉบับ' : 'Version'} ${p.version}` : notYet, null, p ? () => show(p) : undefined);
      }),
      row(th ? 'ความช่วยเหลือและการสนับสนุน' : 'Help and support', th ? 'แจ้งปัญหาหรือคำถามถึง uinmgm' : 'Send a problem or question to uinmgm',
        unread ? h('span', { class: 'pill grn' }, th ? 'มีคำตอบใหม่' : 'New reply') : null, async () => {
          const holder = h('div');
          sheet(th ? 'ความช่วยเหลือและการสนับสนุน' : 'Help and support', [holder], []);
          const fill = async () => { holder.replaceChildren(await supportCard(() => { void fill(); })); };
          await fill();
        }),
      row(about?.title ?? (th ? 'เกี่ยวกับแอป' : 'About the app'), about?.version ? `${th ? 'ฉบับ' : 'Version'} ${about.version}` : notYet, null, about ? () => show(about) : undefined)));
  }

  const stepDone = navigator.onLine ? await stepOk() : false;
  const bcp = await cache.get<BcpMe>('bcp');
  const passkeys = await passkeysCard();
  const devices = await devicesCard();
  return h('div', null, tabs,
    box(
      navigator.onLine ? row(t('signInSec'), null, h('span', { class: `pill ${stepDone ? 'grn' : ''}` }, stepDone ? t('mfaOn') : t('fMfaOff'))) : null,
      passkeys ? row(t('passkeys'), null, null, () => inSheet(t('passkeys'), passkeys)) : null,
      devices ? row(t('devices'), null, null, () => inSheet(t('devices'), devices)) : null,
      navigator.onLine ? row(bt('alertsSwitch'), null, null, async () => inSheet(bt('phoneAlerts'), await alertsCard(bcp ?? null, () => render()))) : null),
    navigator.onLine && bcp?.coord ? card(bt('board'), h('div', { class: 'row wrap' },
      h('button', { class: 'btn d', type: 'button', onclick: () => startSheet(bcpHooks(), false) }, bt('start')),
      h('button', { class: 'btn', type: 'button', onclick: () => startSheet(bcpHooks(), true) }, bt('startDrill')),
      ...(bcp.events.map((ev) => h('button', { class: 'btn sm', type: 'button', onclick: () => bcpHooks().openBoard!(ev) }, `${bt('openBoard')} ${ev.ref}`))))) : null,
    card(null, h('div', { class: 'row' },
      h('button', {
        class: 'btn d',
        onclick: async () => {
          const mine = (await outbox.all()).filter((x) => x.user_id === me!.user_id);
          const waiting = mine.filter((x) => !x.error).length;
          if (waiting && !confirm(`${waiting} ${t('waiting')}. ${t('signOut')}?`)) return;
          for (const x of mine) await outbox.remove(x.id);
          await cache.clear();
          await signOut();
        },
      }, t('signOut')))));
}

async function devicesCard() {
  if (!navigator.onLine) return null;
  const { data } = await sb.rpc('device_list');
  const list = (data ?? []) as Dev[];
  return card(t('devices'), list.length ? h('ul', { class: 'list' }, list.map((d) => h('li', null,
    h('div', { class: 'grow' }, h('div', null, d.label || '—', ' ', d.this_device ? h('span', { class: 'pill grn' }, t('thisDevice')) : null),
      h('div', { class: 'xs mut' }, `${d.kind === 'field' ? t('fieldApp') : t('webApp')} · ${t('lastSeen')} ${fmtDateTime(d.last_seen, lang)}`)),
    d.this_device ? null : h('button', { class: 'btn sm d', onclick: async () => {
      const { error } = await sb.rpc('device_signout', { p_session: d.session_id });
      if (error) toast(errText(error), 'err'); else toast(t('saved'));
      render();
    } }, t('signOutDevice'))))) : h('div', { class: 'mut sm' }, t('noDevices')), { flush: true });
}

start().catch((e) => mount(root, h('div', { class: 'auth' }, h('div', { class: 'box' }, errText(e), h('button', { class: 'go', onclick: () => location.reload() }, t('retry'))))));
