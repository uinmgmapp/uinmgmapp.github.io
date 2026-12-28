// Field operations screens: jobs (work orders) with checklists and photos,
// assets found by QR code, fault and incident reports, and the daily log.
// Everything a person sends goes through the same offline outbox as
// check-ins, so it works without signal and is sent when the phone is back online.
import { sb, errText, can, type Whoami } from '../../packages/shared/supabase';
import { ensureMfa } from '../../packages/shared/auth';
import { card } from '../../packages/shared/shell';
import { scanQr } from '../../packages/shared/qrscan';
import { icon } from '../../packages/shared/icons';
import { h, toast, fmtDate, fmtDateTime, todayIso } from '../../packages/shared/ui';
import { t, lang, type Key } from '../../packages/shared/i18n';
import { cache, type OutboxItem } from './store';

export type ChecklistItem = { key: string; label: string; label_th?: string; kind: 'check' | 'number' | 'text' | 'choice';
  required?: boolean; unit?: string; min?: number; max?: number; options?: string[] };
export type WO = { id: string; ref: string; kind: 'pm' | 'corrective' | 'inspection'; status: string; priority: string; title: string;
  description: string | null; site_id: string | null; site_name: string | null; asset_id: string | null; asset_code: string | null;
  asset_name: string | null; checklist: ChecklistItem[]; due_on: string | null; assignee_id: string | null; assignee_name: string | null;
  created_by: string | null; results: Record<string, unknown>; findings: string | null; completed_by: string | null;
  completed_at: string | null; verify_note: string | null; created_at: string; team?: 'facility' | 'it' };
export type Asset = { id: string; code: string; name: string; name_th: string | null; category: string; site_id: string | null;
  site_name: string | null; location: string | null; status: string; make?: string | null; model?: string | null; serial_no?: string | null; photo_path?: string | null };
export type Site = { id: string; code: string; name: string; name_th: string | null };
type LogEntry = { id: string; employee_name: string; site_name: string | null; kind: string; body: string; device_time: string };
type Incident = { id: string; ref: string; reported_by: string; reported_by_name: string; site_name: string | null; title: string;
  category: string; severity: string; status: string; occurred_at: string; injuries: boolean; description: string | null };

export type Sub = { kind: 'job'; id: string } | { kind: 'asset'; code: string } | { kind: 'fault'; asset?: Asset }
  | { kind: 'incident'; asset?: Asset } | { kind: 'log' } | { kind: 'count'; id: string };

export type Ctx = {
  me: Whoami;
  root: HTMLElement;
  pending: OutboxItem[];
  /** Put an action in the outbox and try to send it now. */
  queue: (item: Omit<OutboxItem, 'user_id' | 'tries' | 'created_at'>) => Promise<void>;
  checkIn: (raw: string) => Promise<void>;
  go: (s: Sub | null) => void;
  render: () => void;
};

const OPEN = ['open', 'in_progress', 'on_hold', 'done'];
const time = (iso: string) => new Date(iso).toLocaleTimeString(lang === 'th' ? 'th-TH' : 'en-GB', { hour: '2-digit', minute: '2-digit' });
const opt = (value: string, label: string, selected = false) => h('option', { value, selected: selected || undefined }, label);
const siteName = (s: Site) => (lang === 'th' && s.name_th ? s.name_th : s.name);
const assetName = (a: Asset) => (lang === 'th' && a.name_th ? a.name_th : a.name);
const itemLabel = (i: ChecklistItem) => (lang === 'th' && i.label_th ? i.label_th : i.label);
const prioKey = (p: string) => ({ low: 'pLow', normal: 'pNormal', high: 'pHigh', urgent: 'pUrgent' } as Record<string, Key>)[p] ?? 'pNormal';
const woPill = (st: string) => h('span', { class: `pill ${st === 'done' ? 'blu' : st === 'in_progress' ? 'acc' : st === 'on_hold' ? 'amb' : st === 'closed' ? 'grn' : ''}` }, t(`wo_${st}` as Key));
export const back = (ctx: Ctx) => h('button', { class: 'btn sm ghost', onclick: () => ctx.go(null) }, '← ' + t('back'));
const fl = (label: string, el: HTMLElement, full = true) => h('div', { class: full ? 'fl full' : 'fl' }, h('label', null, label), el);

export async function downloadOps(me: Whoami) {
  const day = new Date(); day.setHours(0, 0, 0, 0);
  const [w, a, l, pr, cp, cn] = await Promise.all([
    sb.from('work_orders').select('*').or(`status.in.(${OPEN.join(',')}),completed_at.gte.${day.toISOString()}`).order('due_on', { ascending: true, nullsFirst: false }).limit(500),
    sb.from('assets').select('id, code, name, name_th, category, site_id, site_name, location, status, make, model, serial_no, photo_path').neq('status', 'retired').order('code').limit(3000),
    sb.from('log_entries').select('id, employee_name, site_name, kind, body, device_time').gte('device_time', day.toISOString())
      .order('device_time', { ascending: false }).limit(100),
    sb.rpc('patrol_today'),
    sb.from('checkpoints').select('id, site_id, code, name, location').eq('active', true).limit(2000),
    sb.from('asset_counts').select('*').or(`status.eq.open,closed_at.gte.${day.toISOString()}`).order('started_at', { ascending: false }).limit(100),
  ]);
  if (!cn.error) await cache.set('asset_counts', cn.data);
  if (!pr.error) await cache.set('patrol', pr.data);
  if (!cp.error) await cache.set('checkpoints', cp.data);
  if (!w.error) await cache.set('work', w.data);
  if (!a.error) await cache.set('assets', a.data);
  if (!l.error) await cache.set('log', l.data);
  void me;
}

export async function jobs(): Promise<WO[]> { return (await cache.get<WO[]>('work')) ?? []; }
async function assets(): Promise<Asset[]> { return (await cache.get<Asset[]>('assets')) ?? []; }
async function sites(): Promise<Site[]> { return (await cache.get<Site[]>('sites')) ?? []; }

/** Show a change on this phone at once, before the server has it. */
async function patchJob(id: string, patch: Partial<WO>) {
  const list = await jobs();
  await cache.set('work', list.map((j) => (j.id === id ? { ...j, ...patch } : j)));
}

// ---------- photos ----------
/** Shrinks a camera photo to at most 1600 px and about 1 MB, as JPEG. */
async function compress(file: File): Promise<Blob> {
  const img = await createImageBitmap(file, { imageOrientation: 'from-image' } as ImageBitmapOptions);
  let max = 1600, q = 0.72;
  for (let i = 0; i < 5; i++) {
    const k = Math.min(1, max / Math.max(img.width, img.height));
    const c = document.createElement('canvas');
    c.width = Math.round(img.width * k); c.height = Math.round(img.height * k);
    c.getContext('2d')!.drawImage(img, 0, 0, c.width, c.height);
    const b = await new Promise<Blob | null>((r) => c.toBlob(r, 'image/jpeg', q));
    if (b && b.size <= 1_200_000) return b;
    max = Math.round(max * 0.8); q = Math.max(0.5, q - 0.08);
  }
  throw new Error('Photo is too large.');
}

/** A photo button. Picked photos are kept here until the record exists, then queued. */
function photoPicker() {
  const picked: { id: string; blob: Blob; at: string }[] = [];
  const thumbs = h('div', { class: 'thumbs' });
  const input = h('input', { type: 'file', accept: 'image/*', capture: 'environment', hidden: true, onchange: async () => {
    for (const f of Array.from(input.files ?? [])) {
      if (picked.length >= 10) break;
      try {
        const blob = await compress(f);
        picked.push({ id: crypto.randomUUID(), blob, at: new Date().toISOString() });
        thumbs.appendChild(h('img', { src: URL.createObjectURL(blob), alt: '' }));
      } catch (e) { toast(errText(e), 'err'); }
    }
    input.value = '';
  } });
  const el = h('div', { class: 'fl full' }, h('label', null, t('photos')), thumbs, input,
    h('button', { type: 'button', class: 'btn sm', onclick: () => input.click() }, '📷 ' + t('addPhoto')));
  return {
    el,
    async send(ctx: Ctx, entity: 'work_order' | 'incident' | 'log', entityId: string) {
      for (const p of picked.splice(0)) {
        await ctx.queue({ id: p.id, kind: 'photo', blob: p.blob, label: t('photos'),
          args: { p_id: p.id, p_entity: entity, p_entity_id: entityId, p_taken_at: p.at } });
      }
      thumbs.replaceChildren();
    },
  };
}

/** Photos already sent for a record, shown when online. */
export function sentPhotos(entity: string, id: string) {
  const box = h('div', { class: 'thumbs' });
  if (navigator.onLine) {
    sb.from('photos').select('path').eq('entity', entity).eq('entity_id', id).then(async ({ data }) => {
      const paths = (data ?? []).map((r: { path: string }) => r.path);
      if (!paths.length) return;
      const { data: urls } = await sb.storage.from('field-photos').createSignedUrls(paths, 600);
      for (const u of urls ?? []) if (u.signedUrl) box.appendChild(h('a', { href: u.signedUrl, target: '_blank', rel: 'noopener' }, h('img', { src: u.signedUrl, alt: '' })));
    });
  }
  return box;
}

// ---------- Today: quick actions, jobs due, daily log ----------
/** Jobs due today or late, for Home. */
export async function todayExtras(ctx: Ctx) {
  const today = todayIso();
  const mine = (await jobs()).filter((j) => j.assignee_id === ctx.me.employee!.id && ['open', 'in_progress', 'on_hold'].includes(j.status)
    && j.due_on && j.due_on <= today);
  return mine.length ? [card(t('jobsDue'), h('ul', { class: 'list' }, mine.map((j) => jobLine(ctx, j))), { flush: true })] : [];
}

/** Report a fault or an incident, for Work. */
export async function reportExtras(ctx: Ctx) {
  return [
    h('div', { class: 'qa' },
      h('button', { class: 'btn', onclick: () => ctx.go({ kind: 'fault' }) }, '🔧 ', t('reportFault')),
      h('button', { class: 'btn', onclick: () => ctx.go({ kind: 'incident' }) }, '⚠️ ', t('reportIncident'))),
  ];
}

/** The site's daily log, part of the Patrol app (Add to daily log is the note icon on the countdown card). */
async function dailyLog() {
  const log = (await cache.get<LogEntry[]>('log')) ?? [];
  return [
    card(t('dailyLog'), log.length ? h('ul', { class: 'list' }, log.slice(0, 20).map((l) => h('li', null,
      h('div', { class: 'grow' }, h('div', { class: 'sm' }, l.body),
        h('div', { class: 'xs mut' }, [time(l.device_time), l.employee_name, l.site_name, t(({ note: 'kNote', handover: 'kHandover', patrol: 'kPatrol', reading: 'kReading' } as Record<string, Key>)[l.kind] ?? 'kNote')].filter(Boolean).join(' · ')))))) : h('div', { class: 'empty' }, t('nothing')), { flush: true }),
  ];
}

export function jobLine(ctx: Ctx, j: WO) {
  const late = j.due_on && j.due_on < todayIso() && j.status !== 'done';
  const waiting = ctx.pending.some((p) => (p.kind === 'work' || p.kind === 'start') && p.args.p_id === j.id && !p.error);
  return h('li', { class: 'r', onclick: () => ctx.go({ kind: 'job', id: j.id }) },
    h('div', { class: 'grow' },
      h('div', null, h('span', { class: 'ref' }, j.ref), ' ', h('span', { class: 'b' }, j.title)),
      h('div', { class: 'xs mut' }, [t(`kind_${j.kind}` as Key), j.site_name, j.due_on ? `${t('dueOn')} ${fmtDate(j.due_on, lang)}` : '',
        j.assignee_id ? '' : t('unassigned')].filter(Boolean).join(' · '))),
    waiting ? h('span', { class: 'pill amb' }, t('waiting')) : late ? h('span', { class: 'pill red' }, t('overdue')) : woPill(j.status));
}

// ---------- Work tab ----------
export async function workView(ctx: Ctx) {
  const list = await jobs();
  const meId = ctx.me.employee!.id;
  const mine = list.filter((j) => j.assignee_id === meId && j.status !== 'closed');
  const open = list.filter((j) => !j.assignee_id && j.status === 'open');
  const code = h('input', { placeholder: t('assetCode'), autocapitalize: 'characters', autocomplete: 'off' });
  const find = () => { const c = code.value.trim().toUpperCase(); if (c) ctx.go({ kind: 'asset', code: c }); };
  return h('div', null,
    card(null, [
      h('div', { class: 'row' }, h('button', { class: 'btn p', onclick: () => scan(ctx) }, '▣ ' + t('scan'))),
      h('form', { class: 'row', onsubmit: (e: Event) => { e.preventDefault(); find(); } }, h('div', { class: 'fl grow' }, code), h('button', { class: 'btn', type: 'submit' }, t('find'))),
    ]),
    card(t('myJobs'), mine.length ? h('ul', { class: 'list' }, mine.map((j) => jobLine(ctx, j))) : h('div', { class: 'empty' }, t('noJobs')), { flush: true }),
    open.length ? card(t('siteJobs'), h('ul', { class: 'list' }, open.map((j) => jobLine(ctx, j))), { flush: true }) : null);
}

/** Reads an asset QR code with the camera (works on iPhone and Android). */
export async function scan(ctx: Ctx) {
  let raw: string | null;
  try { raw = await scanQr(t('close')); } catch (e) { toast(cameraErr(e), 'err'); return; }
  if (!raw) return;
  const cp = checkpointCode(raw);
  if (raw.trim().startsWith('TRN:')) { await ctx.checkIn(raw); return; }
  if (cp) await patrolScan(ctx, cp); else ctx.go({ kind: 'asset', code: assetCodeFrom(raw) });
}

// ---------- security patrols ----------
type Round = { route_id: string; route_name: string; site_id: string; site_code: string; round_at: string; starts?: string; ends?: string; total: number; scanned: number; state: 'done' | 'missed' | 'now' | 'later' };
type Checkpoint = { id: string; site_id: string; code: string; name: string; location: string | null };
/** Checkpoint stickers hold "CP:" and the code; a bare CP- code works too. */
const checkpointCode = (raw: string) => { const s = raw.trim().toUpperCase(); return s.startsWith('CP:') ? s.slice(3).trim() : /^CP-[A-Z0-9-]+$/.test(s) ? s : null; };

/** Shows the Patrol app only where the person's sites have checkpoints. */
export async function patrolOn() { return ((await cache.get<Checkpoint[]>('checkpoints')) ?? []).length > 0; }

async function patrolScan(ctx: Ctx, code: string) {
  const cps = (await cache.get<Checkpoint[]>('checkpoints')) ?? [];
  const cp = cps.find((c) => c.code.toUpperCase() === code);
  if (!cp) { toast(t('cpUnknown'), 'err'); return; }
  // the time is taken when the sticker is scanned, not when Save is pressed
  const at = new Date().toISOString();
  const res = await checkpointResult(cp);
  if (!res) { toast(t('cpNotSaved')); return; }
  const id = crypto.randomUUID();
  await ctx.queue({ id, kind: 'patrol', label: `${t('fPatrol')} · ${cp.code} ${cp.name}${res.abnormal ? ' · ' + t('cpAbnormal') : ''}`,
    args: { p_id: id, p_code: cp.code, p_device_time: at, p_lat: null, p_lng: null, p_note: res.note || null, p_abnormal: res.abnormal } });
  // count it on this phone at once, so the round shows progress before the server answers
  const mine = (await cache.get<MyScan[]>('patrol_mine')) ?? [];
  await cache.set('patrol_mine', [{ code: cp.code, at, abnormal: res.abnormal, note: res.note || null }, ...mine].slice(0, 100));
  toast(`${t('cpScanned')}: ${cp.name}`);
  ctx.render();
}

type MyScan = { code: string; at: string; abnormal?: boolean; note?: string | null };

/** After a checkpoint scan: Normal or Abnormal, a comment (needed for Abnormal), then Save or Cancel. Cancel records nothing. */
function checkpointResult(cp: Checkpoint): Promise<{ abnormal: boolean; note: string } | null> {
  return new Promise((resolve) => {
    let abnormal = false;
    const dlg = h('dialog', { class: 'sheet' }) as HTMLDialogElement;
    const note = h('textarea', { rows: 3, maxlength: 1000 }) as HTMLTextAreaElement;
    const lbl = h('span', null, t('cpCommentOpt'));
    const err = h('div', { class: 'xs', style: 'color:var(--red)' });
    const done = (v: { abnormal: boolean; note: string } | null) => { dlg.close(); dlg.remove(); resolve(v); };
    const pick = (v: boolean) => { abnormal = v; seg.querySelectorAll('button').forEach((b, i) => b.classList.toggle('on', (i === 1) === v));
      lbl.textContent = t(v ? 'cpComment' : 'cpCommentOpt'); note.required = v; err.textContent = ''; };
    const seg = h('div', { class: 'seg' },
      h('button', { type: 'button', class: 'on', onclick: () => pick(false) }, t('cpNormal')),
      h('button', { type: 'button', onclick: () => pick(true) }, t('cpAbnormal')));
    dlg.appendChild(h('form', { onsubmit: (e: Event) => { e.preventDefault();
        if (abnormal && !note.value.trim()) { err.textContent = t('cpCommentReq'); note.focus(); return; }
        done({ abnormal, note: note.value.trim() }); } },
      h('div', { class: 'hd' }, h('h2', null, `${cp.code} · ${cp.name}`)),
      h('div', { class: 'bd' }, cp.location ? h('div', { class: 'mut sm' }, cp.location) : null, seg, h('label', { class: 'fl' }, lbl, note), err),
      h('div', { class: 'ft' }, h('button', { type: 'submit', class: 'btn p' }, t('save')), h('button', { type: 'button', class: 'btn', onclick: () => done(null) }, t('cpCancel')))));
    dlg.addEventListener('cancel', (e) => { e.preventDefault(); done(null); });
    document.body.appendChild(dlg);
    dlg.showModal();
  });
}

/** Counts down to the next round's start, or to the end of the round under way. Stops itself once the card leaves the page. */
function countdownCard(ctx: Ctx, rounds: Round[], doer: boolean) {
  const at = (x: Round, k: 'starts' | 'ends') => (x[k] ? new Date(x[k]!).getTime() : NaN);
  const pickRound = () => {
    const now = Date.now();
    const cur = rounds.filter((x) => x.state !== 'done' && at(x, 'starts') <= now && at(x, 'ends') > now).sort((a, b) => at(a, 'ends') - at(b, 'ends'))[0];
    if (cur) return { r: cur, until: at(cur, 'ends'), now: true };
    const next = rounds.filter((x) => at(x, 'starts') > now).sort((a, b) => at(a, 'starts') - at(b, 'starts'))[0];
    return next ? { r: next, until: at(next, 'starts'), now: false } : null;
  };
  const head = h('div', { class: 'xs mut' });
  const big = h('div', { class: 'cdbig' });
  const what = h('div', { class: 'sm' });
  const fmt = (ms: number) => { const s = Math.max(0, Math.floor(ms / 1000)); const hh = Math.floor(s / 3600), mm = Math.floor((s % 3600) / 60), ss = s % 60;
    return (hh ? `${hh}:${String(mm).padStart(2, '0')}` : String(mm)) + ':' + String(ss).padStart(2, '0'); };
  const tick = () => {
    const p = pickRound();
    if (!p) { head.textContent = t('cpNext'); big.textContent = '–'; what.textContent = t('cpNoMore'); return; }
    head.textContent = `${t(p.now ? 'cpNowRound' : 'cpNext')} · ${t(p.now ? 'cpEndsIn' : 'cpStartsIn')}`;
    big.textContent = fmt(p.until - Date.now());
    what.textContent = `${p.r.round_at} · ${p.r.route_name} · ${p.r.site_code}${p.now ? ` · ${p.r.scanned}/${p.r.total}` : ''}`;
  };
  tick();
  const el = card(null, h('div', { class: 'cdrow' }, h('div', { class: 'grow' }, head, big, what),
    doer ? h('div', { class: 'cdacts' },
      h('button', { class: 'btn ibtn p', type: 'button', title: t('scanCheckpoint'), 'aria-label': t('scanCheckpoint'), onclick: () => scan(ctx) }, icon('scan')),
      h('button', { class: 'btn ibtn', type: 'button', title: t('addLog'), 'aria-label': t('addLog'), onclick: () => ctx.go({ kind: 'log' }) }, icon('note'))) : null));
  const timer = window.setInterval(() => { if (!el.isConnected) { window.clearInterval(timer); return; } tick(); }, 1000);
  return el;
}

export async function patrolView(ctx: Ctx, r = { do: true, all: false }) {
  const mySites = new Set(((await cache.get<Site[]>('sites')) ?? []).map((s) => s.id));
  const all = (await cache.get<Round[]>('patrol')) ?? [];
  const rounds = !r.all && mySites.size && all.some((x) => mySites.has(x.site_id)) ? all.filter((x) => mySites.has(x.site_id)) : all;
  const today = new Date().toDateString();
  const mine = ((await cache.get<MyScan[]>('patrol_mine')) ?? []).filter((m) => new Date(m.at).toDateString() === today);
  const waiting = ctx.pending.filter((p) => p.kind === 'patrol');
  const cls = (s: Round['state']) => (s === 'done' ? 'grn' : s === 'missed' ? 'red' : s === 'now' ? 'amb' : '');
  const lbl = (s: Round['state']) => t(({ done: 'rDone', missed: 'rMissed', now: 'rNow', later: 'rLater' } as const)[s]);
  return h('div', null,
    countdownCard(ctx, rounds, r.do),
    card(t('fRounds'), rounds.length ? h('ul', { class: 'list' }, rounds.map((x) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, h('b', null, x.round_at), ` · ${x.route_name}`), h('div', { class: 'xs mut' }, `${x.site_code} · ${x.scanned}/${x.total}`)),
      h('span', { class: `pill ${cls(x.state)}` }, lbl(x.state))))) : h('div', { class: 'empty' }, t('noRoundsToday')), { flush: true }),
    mine.length ? card(t('cpMine'), h('ul', { class: 'list' }, mine.map((m) => h('li', null,
      h('div', { class: 'grow' }, h('span', { class: 'ref' }, m.code), m.note ? h('div', { class: 'xs mut' }, m.note) : null),
      m.abnormal ? h('span', { class: 'pill red' }, t('cpAbnormal')) : null,
      h('span', { class: 'xs mut' }, time(m.at), waiting.some((w) => w.args.p_code === m.code && w.args.p_device_time === m.at) ? ' · ' + t('waitingSend') : '')))), { flush: true }) : null,
    r.all ? await recentScans() : null,
    ...(await dailyLog()));
}

/** For people who assign or view patrols: the latest scans at every site (needs signal). */
async function recentScans() {
  if (!navigator.onLine) return null;
  const { data } = await sb.from('patrol_scans').select('id, checkpoint_code, checkpoint_name, employee_name, scanned_at, note, abnormal').order('scanned_at', { ascending: false }).limit(30);
  const list = (data ?? []) as { id: string; checkpoint_code: string; checkpoint_name: string; employee_name: string | null; scanned_at: string; note: string | null; abnormal: boolean }[];
  return card(t('recentScans'), list.length ? h('ul', { class: 'list' }, list.map((x) => h('li', null,
    h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, x.checkpoint_code), ' ', x.checkpoint_name), h('div', { class: 'xs mut' }, x.employee_name ?? ''),
      x.note ? h('div', { class: 'xs' }, x.note) : null),
    x.abnormal ? h('span', { class: 'pill red' }, t('cpAbnormal')) : null,
    h('span', { class: 'xs mut' }, fmtDateTime(x.scanned_at, lang))))) : h('div', { class: 'empty' }, t('nothing')), { flush: true });
}

const cameraErr = (e: unknown) => {
  const n = (e as { name?: string })?.name ?? '';
  return n === 'NotAllowedError' || n === 'SecurityError' ? t('cameraBlocked') : n === 'NotFoundError' || (e as Error)?.message === 'no-camera' ? t('scanUnsupported') : errText(e);
};

/** QR codes hold https://…/field/#asset=CODE; a bare code works too. */
export function assetCodeFrom(raw: string) {
  const m = raw.match(/[#&?]asset=([^&]+)/);
  return decodeURIComponent(m ? m[1] : raw).trim().toUpperCase();
}

// ---------- asset ----------
export async function assetView(ctx: Ctx, code: string) {
  let a = (await assets()).find((x) => x.code.toUpperCase() === code);
  // Another team's asset is not on this phone: ask the server for just its code, name and site, so a fault can still be reported.
  if (!a && navigator.onLine) {
    const { data } = await sb.rpc('asset_lookup', { p_code: code });
    if (data) a = { id: data.id, code: data.code, name: data.name, name_th: data.name_th, category: '', site_id: data.site_id,
      site_name: data.site_name, location: null, status: data.status };
  }
  if (!a) return h('div', null, back(ctx), h('div', { class: 'banner warn' }, `${t('assetNotFound')} (${code})`));
  const open = (await jobs()).filter((j) => j.asset_id === a.id && j.status !== 'closed');
  return h('div', null, back(ctx),
    card(null, [
      h('div', null, h('span', { class: 'ref' }, a.code), ' ', h('span', { class: 'b' }, assetName(a))),
      h('div', { class: 'sm mut' }, [a.category, a.site_name, a.location].filter(Boolean).join(' · ')),
      h('div', { class: 'qa' },
        h('button', { class: 'btn p', onclick: () => ctx.go({ kind: 'fault', asset: a }) }, '🔧 ', t('reportFault')),
        h('button', { class: 'btn', onclick: () => ctx.go({ kind: 'incident', asset: a }) }, '⚠️ ', t('reportIncident'))),
    ]),
    card(t('openJobsHere'), open.length ? h('ul', { class: 'list' }, open.map((j) => jobLine(ctx, j))) : h('div', { class: 'empty' }, t('nothing')), { flush: true }));
}

// ---------- job ----------
export async function jobView(ctx: Ctx, id: string) {
  const j = (await jobs()).find((x) => x.id === id);
  if (!j) return h('div', null, back(ctx), h('div', { class: 'empty' }, t('nothing')));
  const meId = ctx.me.employee!.id;
  const canDo = can(ctx.me, 'field', j.team === 'it' ? 'itpm.do' : 'inspect.do');
  const mineToDo = canDo && (j.assignee_id === meId || !j.assignee_id) && ['open', 'in_progress', 'on_hold'].includes(j.status);
  const started = j.assignee_id === meId && j.status !== 'open';
  const answers: Record<string, unknown> = { ...(j.results ?? {}) };

  const items = (j.checklist ?? []).map((it) => {
    const v = answers[it.key];
    let ctl: HTMLElement;
    if (it.kind === 'check') {
      const mk = (val: boolean, label: string) => h('button', { type: 'button', class: `btn sm ${v === val ? (val ? 'p' : 'd') : ''}`, disabled: !started || undefined,
        onclick: (e: Event) => { answers[it.key] = val; const row = (e.target as HTMLElement).parentElement!;
          row.querySelectorAll('button').forEach((b) => b.classList.remove('p', 'd')); (e.target as HTMLElement).classList.add(val ? 'p' : 'd'); } }, label);
      ctl = h('div', { class: 'row' }, mk(true, t('ok')), mk(false, t('notOk')));
    } else if (it.kind === 'number') {
      const inp = h('input', { type: 'number', step: 'any', inputmode: 'decimal', value: v == null ? '' : String(v), disabled: !started || undefined,
        oninput: () => { answers[it.key] = inp.value === '' ? null : Number(inp.value); } });
      ctl = h('div', { class: 'row' }, inp, it.unit ? h('span', { class: 'mut sm' }, it.unit) : null);
    } else if (it.kind === 'choice') {
      const sel = h('select', { disabled: !started || undefined, onchange: () => { answers[it.key] = sel.value || null; } },
        opt('', '—', v == null), (it.options ?? []).map((o) => opt(o, o, v === o)));
      ctl = sel;
    } else {
      const ta = h('textarea', { rows: 2, disabled: !started || undefined, oninput: () => { answers[it.key] = ta.value.trim() || null; } }, v == null ? '' : String(v));
      ctl = ta;
    }
    return h('div', { class: 'fl full chk' }, h('label', null, itemLabel(it), it.required === false ? '' : ' *'), ctl);
  });

  const findings = h('textarea', { rows: 3, disabled: !started || undefined }, j.findings ?? '');
  const photos = photoPicker();

  const save = async (status: 'in_progress' | 'on_hold' | 'done') => {
    const results = { ...answers };
    await ctx.queue({ id: `work:${j.id}`, kind: 'work', label: `${j.ref} · ${t(status === 'done' ? 'finish' : status === 'on_hold' ? 'pause' : 'saveProgress')}`,
      args: { p_id: j.id, p_results: results, p_findings: findings.value.trim() || null, p_status: status } });
    await photos.send(ctx, 'work_order', j.id);
    await patchJob(j.id, { status, results, findings: findings.value.trim() || null });
    if (status === 'done') ctx.go(null); else ctx.render();
  };
  const begin = async () => {
    await ctx.queue({ id: `start:${j.id}`, kind: 'start', label: `${j.ref} · ${t('start')}`, args: { p_id: j.id } });
    await patchJob(j.id, { status: 'in_progress', assignee_id: meId, assignee_name: ctx.me.employee!.full_name });
    ctx.render();
  };

  return h('div', null, back(ctx),
    card(null, [
      h('div', null, h('span', { class: 'ref' }, j.ref), ' ', woPill(j.status)),
      h('h3', { class: 'jt' }, j.title),
      h('div', { class: 'sm mut' }, [t(`kind_${j.kind}` as Key), j.asset_code ? `${j.asset_code} · ${j.asset_name ?? ''}` : '', j.site_name,
        j.due_on ? `${t('dueOn')} ${fmtDate(j.due_on, lang)}` : '', t(prioKey(j.priority))].filter(Boolean).join(' · ')),
      j.description ? h('p', { class: 'sm' }, j.description) : null,
      j.verify_note && j.status === 'in_progress' ? h('div', { class: 'banner warn' }, `${t('jobBack')}: ${j.verify_note}`) : null,
      j.status === 'done' ? h('div', { class: 'banner info' }, t('jobDone')) : null,
      mineToDo && !started ? h('button', { class: 'btn p lg', onclick: begin }, t('start')) : null,
    ].filter(Boolean) as Node[]),
    items.length ? card(t('checklist'), h('div', { class: 'fg' }, items)) : null,
    card(t('findings'), [h('div', { class: 'fl full' }, findings), started ? photos.el : null, sentPhotos('work_order', j.id)].filter(Boolean) as Node[]),
    started && mineToDo ? h('div', { class: 'punch' },
      h('button', { class: 'btn', onclick: () => save('on_hold') }, t('pause')),
      h('button', { class: 'btn p', onclick: () => save('done') }, t('finish'))) : null,
    started && mineToDo ? h('button', { class: 'lnk', onclick: () => save('in_progress') }, t('saveProgress')) : null);
}

// ---------- forms ----------
async function siteSelect(selected?: string | null) {
  const list = await sites();
  return h('select', null, opt('', t('none'), !selected), list.map((s) => opt(s.id, siteName(s), s.id === selected || list.length === 1)));
}

export async function faultForm(ctx: Ctx, asset?: Asset) {
  const title = h('input', { required: true, minlength: 3, maxlength: 200 });
  const desc = h('textarea', { rows: 3 });
  const site = await siteSelect(asset?.site_id);
  const prio = h('select', null, ['low', 'normal', 'high', 'urgent'].map((p) => opt(p, t(prioKey(p)), p === 'normal')));
  const photos = photoPicker();
  return h('div', null, back(ctx), card(t('reportFault'), h('form', { onsubmit: async (e: Event) => {
    e.preventDefault();
    const id = crypto.randomUUID();
    await ctx.queue({ id, kind: 'fault', label: t('reportFault'), args: { p_id: id, p_title: title.value.trim(), p_description: desc.value.trim() || null,
      p_site: site.value || null, p_asset: asset?.id ?? null, p_priority: prio.value } });
    await photos.send(ctx, 'work_order', id);
    ctx.go(null);
  } },
    h('div', { class: 'fg' },
      asset ? fl(t('asset'), h('div', { class: 'b' }, `${asset.code} · ${assetName(asset)}`)) : null,
      fl(t('title'), title), fl(t('site'), site, false), fl(t('priority'), prio, false), fl(t('details'), desc), photos.el),
    h('button', { class: 'btn p lg', type: 'submit' }, t('send')))));
}

export async function incidentForm(ctx: Ctx, asset?: Asset) {
  const title = h('input', { required: true, minlength: 3, maxlength: 200 });
  const cats: [string, Key][] = [['safety', 'catSafety'], ['security', 'catSecurity'], ['equipment', 'catEquipment'], ['environment', 'catEnvironment'], ['service', 'catService'], ['other', 'catOther']];
  const sevs: [string, Key][] = [['low', 'sevLow'], ['medium', 'sevMedium'], ['high', 'sevHigh'], ['critical', 'sevCritical']];
  const cat = h('select', null, cats.map(([v, k]) => opt(v, t(k), v === (asset ? 'equipment' : 'safety'))));
  const sev = h('select', null, sevs.map(([v, k]) => opt(v, t(k), v === 'medium')));
  const now = new Date(); now.setSeconds(0, 0);
  const when = h('input', { type: 'datetime-local', value: new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 16), required: true });
  const desc = h('textarea', { rows: 3 });
  const action = h('textarea', { rows: 2 });
  const hurt = h('input', { type: 'checkbox' });
  const site = await siteSelect(asset?.site_id);
  const photos = photoPicker();
  return h('div', null, back(ctx), card(t('reportIncident'), h('form', { onsubmit: async (e: Event) => {
    e.preventDefault();
    const id = crypto.randomUUID();
    await ctx.queue({ id, kind: 'incident', label: t('reportIncident'), args: { p_id: id, p_title: title.value.trim(), p_category: cat.value,
      p_severity: sev.value, p_occurred_at: new Date(when.value).toISOString(), p_description: desc.value.trim() || null,
      p_site: site.value || null, p_asset: asset?.id ?? null, p_injuries: hurt.checked, p_immediate_action: action.value.trim() || null } });
    await photos.send(ctx, 'incident', id);
    ctx.go(null);
  } },
    h('div', { class: 'fg' },
      asset ? fl(t('asset'), h('div', { class: 'b' }, `${asset.code} · ${assetName(asset)}`)) : null,
      fl(t('whatHappened'), title), fl(t('category'), cat, false), fl(t('severity'), sev, false),
      fl(t('whenHappened'), when, false), fl(t('site'), site, false),
      h('label', { class: 'fl full chkline' }, hurt, ' ', t('injuries')),
      fl(t('details'), desc), fl(t('immediateAction'), action), photos.el),
    h('button', { class: 'btn p lg', type: 'submit' }, t('send')))));
}

export async function logForm(ctx: Ctx) {
  const kinds: [string, Key][] = [['note', 'kNote'], ['handover', 'kHandover'], ['patrol', 'kPatrol'], ['reading', 'kReading']];
  const kind = h('select', null, kinds.map(([v, k]) => opt(v, t(k))));
  const body = h('textarea', { rows: 4, required: true, maxlength: 4000 });
  const site = await siteSelect();
  const photos = photoPicker();
  return h('div', null, back(ctx), card(t('addLog'), h('form', { onsubmit: async (e: Event) => {
    e.preventDefault();
    const id = crypto.randomUUID();
    await ctx.queue({ id, kind: 'log', label: t('addLog'), args: { p_id: id, p_body: body.value.trim(), p_kind: kind.value,
      p_site: site.value || null, p_readings: null, p_device_time: new Date().toISOString() } });
    await photos.send(ctx, 'log', id);
    ctx.go(null);
  } },
    h('div', { class: 'fg' }, fl(t('logKind'), kind, false), fl(t('site'), site, false), fl(t('logText'), body), photos.el),
    h('button', { class: 'btn p lg', type: 'submit' }, t('send')))));
}

// ---------- Team: open incidents (jobs to check and assigning live in Work, per task) ----------
export async function teamExtras(ctx: Ctx) {
  const meId = ctx.me.employee!.id;
  if (!can(ctx.me, 'field', 'lead.incidents')) return [];
  const i = await sb.from('incidents').select('*').neq('status', 'closed').neq('reported_by', meId).order('occurred_at', { ascending: false }).limit(50);
  if (i.error) return [h('div', { class: 'banner bad' }, errText(i.error))];
  const incidents = i.data as Incident[];
  const mfa = () => ensureMfa(ctx.root, () => ctx.render());
  const run = async (fn: string, args: Record<string, unknown>) => {
    const { error } = await sb.rpc(fn, args);
    if (error) toast(errText(error), 'err'); else toast(t('saved'));
    ctx.render();
  };
  const sevPill = (s: string) => h('span', { class: `pill ${s === 'critical' || s === 'high' ? 'red' : s === 'medium' ? 'amb' : ''}` },
    t(({ low: 'sevLow', medium: 'sevMedium', high: 'sevHigh', critical: 'sevCritical' } as Record<string, Key>)[s] ?? 'sevLow'));

  return [
    card(`${t('openIncidents')} (${incidents.length})`, !incidents.length ? h('div', { class: 'empty' }, t('nothing')) : h('ul', { class: 'list' }, incidents.map((x) => h('li', null,
      h('div', { class: 'grow' },
        h('div', null, h('span', { class: 'ref' }, x.ref), ' ', h('span', { class: 'b' }, x.title), ' ', sevPill(x.severity)),
        h('div', { class: 'xs mut' }, [x.reported_by_name, x.site_name, fmtDateTime(x.occurred_at, lang), x.injuries ? t('injuries') : '',
          t(`inc_${x.status}` as Key)].filter(Boolean).join(' · ')),
        x.description ? h('div', { class: 'xs' }, x.description) : null, sentPhotos('incident', x.id)),
      h('div', { class: 'row' },
        x.status === 'reported' ? h('button', { class: 'btn sm', onclick: () => run('ack_incident', { p_id: x.id }) }, t('acknowledge')) : null,
        h('button', { class: 'btn sm p', onclick: async () => {
          const how = prompt(t('howResolved')); if (!how) return;
          if (await mfa()) await run('close_incident', { p_id: x.id, p_note: how });
        } }, t('closeIncident')))))), { flush: true }),
  ];
}
