import '../../packages/shared/styles.css';
import { sb, whoami, errText, isNetworkError, type Whoami } from '../../packages/shared/supabase';
import { requireSession, ensureMfa, signOut } from '../../packages/shared/auth';
import { h, mount, toast, fmtDateTime, fmtDate, todayIso } from '../../packages/shared/ui';
import { t, toggleLang, lang, type Key } from '../../packages/shared/i18n';
import { CONFIG } from '../../packages/shared/config';
import { outbox, cache, type OutboxItem } from './store';

type Punch = { id: string; employee_id: string; employee_name?: string; kind: 'in' | 'out'; site_name?: string | null; method: string;
  distance_m: number | null; inside_fence: boolean; device_time: string; offline: boolean; voided: boolean; void_reason?: string | null };
type Leave = { id: string; employee_id: string; employee_name?: string; leave_type: string; start_date: string; end_date: string;
  part: string; days: number; reason: string | null; status: string; decision_note?: string | null };
type LeaveType = { code: string; name: string; name_th: string | null; sensitive: boolean };

const root = document.getElementById('app')!;
const TOKEN_KEY = `sb-${new URL(CONFIG.supabaseUrl).hostname.split('.')[0]}-auth-token`;
let view: 'home' | 'leave' | 'team' | 'more' = 'home';
let me: Whoami | undefined;
let pending: OutboxItem[] = [];
let syncing = false;

// ---------- start ----------
async function start() {
  if ('serviceWorker' in navigator && import.meta.env.PROD) {
    navigator.serviceWorker.register('./sw.js', { scope: './' }).catch(() => {});
  }
  navigator.storage?.persist?.().catch(() => {});
  if (!navigator.onLine && localStorage.getItem(TOKEN_KEY)) {
    me = await cache.get<Whoami>('whoami');       // work offline with what was downloaded last time
  }
  if (!me) {
    if (!navigator.onLine) { mount(root, h('div', { class: 'card narrow' }, h('p', null, t('offline')), h('p', { class: 'muted' }, t('signIn')))); return; }
    await requireSession(root);
    try { me = await whoami(); await cache.set('whoami', me); }
    catch (e) { me = await cache.get<Whoami>('whoami'); if (!me) throw e; }
  }
  if (!me.employee || !me.access.field) { mount(root, h('div', { class: 'card narrow' }, h('p', null, t('notLinked')), h('button', { onclick: signOut }, t('signOut')))); return; }
  window.addEventListener('online', () => { render(); sync(); });
  window.addEventListener('offline', () => render());
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible') sync(); });
  setInterval(sync, 60_000);
  await render();
  sync();
}

// ---------- sync ----------
async function sync() {
  if (syncing || !navigator.onLine) return;
  syncing = true;
  try {
    for (const item of await outbox.all()) {
      if (item.error || item.user_id !== me?.user_id) continue;
      const fn = item.kind === 'punch' ? 'punch' : 'request_leave';
      const { error } = await sb.rpc(fn, item.args);
      if (!error) { await outbox.remove(item.id); continue; }
      if (isNetworkError(error)) break;
      await outbox.put({ ...item, tries: item.tries + 1, error: errText(error) });
    }
    await refresh();
  } catch (e) {
    if (!isNetworkError(e)) console.warn(e);
  } finally {
    syncing = false;
    render();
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
  pending = (await outbox.all()).filter((p) => p.user_id === me!.user_id);
  const isSup = me!.access.field === 'supervisor' || me!.access.admin || me!.reports > 0;
  const tabBtn = (k: typeof view, label: string) => h('button', { class: view === k ? 'on' : '', onclick: () => { view = k; render(); } }, label);
  const body = view === 'home' ? await homeView() : view === 'leave' ? await leaveView() : view === 'team' ? await teamView() : moreView();
  mount(root, statusBar(), body,
    h('nav', { class: 'tabs' }, tabBtn('home', t('home')), tabBtn('leave', t('leave')), isSup ? tabBtn('team', t('team')) : null, tabBtn('more', t('more'))));
}

function statusBar() {
  const waiting = pending.filter((p) => !p.error).length;
  return h('div', { class: 'topbar' },
    h('strong', null, me!.employee!.full_name),
    h('span', { class: 'row actions small' },
      h('span', { class: navigator.onLine ? 'pill ok' : 'pill warn' }, navigator.onLine ? t('online') : t('offline')),
      waiting ? h('button', { onclick: sync, disabled: !navigator.onLine || undefined }, `${waiting} ${t('waiting')} · ${t('sendNow')}`)
              : h('span', { class: 'muted' }, t('allSent'))));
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
    const btn: HTMLButtonElement = h('button', { class: kind === nextKind ? 'big primary' : 'big', onclick: () => doPunch(kind, btn) }, t(kind === 'in' ? 'checkIn' : 'checkOut'));
    return btn;
  };

  return h('div', null,
    h('div', { class: 'card' },
      h('div', { class: 'row' }, b('in'), b('out')),
      h('label', null, t('siteCode'), code), msg),
    h('div', { class: 'card' },
      h('h2', null, t('home')),
      todays.length ? h('ul', { class: 'list' }, todays.map((r) => punchLine(r))) : h('p', { class: 'muted' }, t('noPunch'))),
    failedList());
}

function punchLine(r: { kind: 'in' | 'out'; time: string; item?: OutboxItem; punch?: Punch }) {
  const p = r.punch;
  const where = p ? (p.method === 'code' ? t('byCode') : p.inside_fence ? t('inside') : t('outside')) : '';
  return h('li', { class: 'row' },
    h('span', null, h('strong', null, t(r.kind === 'in' ? 'checkIn' : 'checkOut')), ' ', fmtDateTime(r.time, lang),
      h('div', { class: 'small muted' }, [p?.site_name, where, p?.distance_m != null && p.method === 'gps' ? `${Math.round(p.distance_m)} m` : ''].filter(Boolean).join(' · '))),
    h('span', { class: 'actions small' },
      p?.voided ? h('span', { class: 'pill bad' }, t('voided'))
      : r.item ? h('span', { class: r.item.error ? 'pill bad' : 'pill warn' }, r.item.error ? t('failed') : t('waiting'))
      : h('span', { class: p?.inside_fence ? 'pill ok' : 'pill warn' }, t('sent'))));
}

function failedList() {
  const bad = pending.filter((p) => p.error);
  if (!bad.length) return null;
  return h('div', { class: 'card' }, h('h2', { class: 'bad' }, t('failed')),
    h('ul', { class: 'list' }, bad.map((p) => h('li', null,
      h('div', null, p.kind === 'punch' ? t(p.args.p_kind === 'in' ? 'checkIn' : 'checkOut') : t('leave'), ' · ', fmtDateTime(p.created_at, lang)),
      h('div', { class: 'small bad' }, p.error ?? ''),
      h('button', { onclick: async () => { await outbox.remove(p.id); render(); } }, t('discard'))))));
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
  const statusPill = (s: string) => h('span', { class: `pill ${s === 'approved' ? 'ok' : s === 'rejected' ? 'bad' : s === 'pending' ? 'warn' : ''}` }, t(s as Key));

  return h('div', null,
    h('form', {
      class: 'card',
      onsubmit: async (e: Event) => {
        e.preventDefault();
        if (part.value !== 'full') to.value = from.value;
        const id = crypto.randomUUID();
        await outbox.put({ id, kind: 'leave', user_id: me!.user_id, tries: 0, created_at: new Date().toISOString(), args: {
          p_id: id, p_type: type.value, p_start: from.value, p_end: to.value, p_part: part.value,
          p_reason: reason.value.trim() || null, p_client_created_at: new Date().toISOString() } });
        toast(navigator.onLine ? t('sent') : t('savedOffline'));
        await sync();
        if (!navigator.onLine) render();
      },
    },
      h('h2', null, t('leave')),
      h('label', null, t('leaveType'), type),
      h('div', { class: 'row' }, h('label', null, t('from'), from), h('label', null, t('to'), to), h('label', null, t('part'), part)),
      h('label', null, t('reason'), reason), note,
      h('button', { class: 'primary', type: 'submit' }, t('request'))),
    h('div', { class: 'card' }, h('h2', null, t('myRequests')),
      !mine.length && !waiting.length ? h('p', { class: 'muted' }, t('nothing')) : null,
      h('ul', { class: 'list' },
        waiting.map((w) => h('li', null, typeName(String(w.args.p_type)), ' · ', fmtDate(String(w.args.p_start), lang), ' → ', fmtDate(String(w.args.p_end), lang), ' ',
          h('span', { class: w.error ? 'pill bad' : 'pill warn' }, w.error ? t('failed') : t('waiting')), w.error ? h('div', { class: 'small bad' }, w.error) : null)),
        mine.map((r) => h('li', null,
          h('div', null, typeName(r.leave_type), ' · ', fmtDate(r.start_date, lang), r.end_date !== r.start_date ? ' → ' + fmtDate(r.end_date, lang) : '',
            r.part !== 'full' ? ` (${t(r.part as Key)})` : '', ` · ${r.days} ${t('days')} `, statusPill(r.status)),
          r.decision_note ? h('div', { class: 'small muted' }, r.decision_note) : null,
          r.status === 'pending' && navigator.onLine ? h('button', { class: 'link', onclick: async () => {
            const { error } = await sb.rpc('cancel_leave', { p_id: r.id });
            if (error) toast(errText(error), 'err'); else { await sync(); }
          } }, t('cancel')) : null)))),
    failedList());
}

async function teamView() {
  if (!navigator.onLine) return h('div', { class: 'card' }, h('p', { class: 'muted' }, t('offline')));
  const today = new Date(); today.setHours(0, 0, 0, 0);
  const [lv, pu] = await Promise.all([
    sb.from('leave_requests').select('*').eq('status', 'pending').neq('employee_id', me!.employee!.id).order('start_date'),
    sb.from('punches').select('*').neq('employee_id', me!.employee!.id).gte('device_time', today.toISOString()).order('device_time', { ascending: false }),
  ]);
  if (lv.error || pu.error) return h('div', { class: 'card bad' }, errText(lv.error || pu.error));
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
  return h('div', null,
    h('div', { class: 'card' }, h('h2', null, t('toDecide')),
      !(lv.data as Leave[]).length ? h('p', { class: 'muted' }, t('nothing')) : null,
      h('ul', { class: 'list' }, (lv.data as Leave[]).map((r) => h('li', null,
        h('div', null, h('strong', null, r.employee_name ?? ''), ' · ', r.leave_type, ' · ', fmtDate(r.start_date, lang),
          r.end_date !== r.start_date ? ' → ' + fmtDate(r.end_date, lang) : '', ` · ${r.days} ${t('days')}`),
        r.reason ? h('div', { class: 'small muted' }, r.reason) : null,
        h('div', { class: 'row' }, h('button', { class: 'primary', onclick: () => decide(r, 'approved') }, t('approve')),
          h('button', { onclick: () => decide(r, 'rejected') }, t('reject'))))))),
    h('div', { class: 'card' }, h('h2', null, t('teamToday')),
      !(pu.data as Punch[]).length ? h('p', { class: 'muted' }, t('nothing')) : null,
      h('ul', { class: 'list' }, (pu.data as Punch[]).map((p) => h('li', { class: 'row' },
        h('span', null, h('strong', null, p.employee_name ?? ''), ' ', t(p.kind === 'in' ? 'checkIn' : 'checkOut'), ' ', fmtDateTime(p.device_time, lang),
          h('div', { class: 'small muted' }, [p.site_name, p.method === 'code' ? t('byCode') : p.inside_fence ? t('inside') : t('outside'), p.offline ? t('offline') : ''].filter(Boolean).join(' · '))),
        p.voided ? h('span', { class: 'pill bad actions' }, t('voided')) : h('button', { class: 'actions', onclick: () => voidIt(p) }, t('voidEntry')))))));
}

function moreView() {
  return h('div', { class: 'card' },
    h('p', null, me!.employee!.full_name, h('div', { class: 'muted small' }, me!.employee!.email)),
    h('button', { onclick: () => { toggleLang(); render(); } }, t('language')),
    h('p', { class: 'muted small' }, t('install')),
    h('a', { href: '../' }, '← ' + t('appName')),
    h('p', null, h('button', {
      onclick: async () => {
        const mine = (await outbox.all()).filter((p) => p.user_id === me!.user_id);
        const waiting = mine.filter((p) => !p.error).length;
        if (waiting && !confirm(`${waiting} ${t('waiting')}. ${t('signOut')}?`)) return;
        for (const p of mine) await outbox.remove(p.id);
        await cache.clear();
        await signOut();
      },
    }, t('signOut'))));
}

start().catch((e) => mount(root, h('div', { class: 'card' }, errText(e), h('button', { onclick: () => location.reload() }, t('retry')))));
