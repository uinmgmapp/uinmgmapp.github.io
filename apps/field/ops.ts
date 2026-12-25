// Field operations screens: jobs (work orders) with checklists and photos,
// assets found by QR code, fault and incident reports, and the daily log.
// Everything a person sends goes through the same offline outbox as
// check-ins, so it works without signal and is sent when the phone is back online.
import { sb, errText, type Whoami } from '../../packages/shared/supabase';
import { ensureMfa } from '../../packages/shared/auth';
import { card } from '../../packages/shared/shell';
import { scanQr } from '../../packages/shared/qrscan';
import { h, toast, fmtDate, fmtDateTime, todayIso } from '../../packages/shared/ui';
import { t, lang, type Key } from '../../packages/shared/i18n';
import { cache, type OutboxItem } from './store';

export type ChecklistItem = { key: string; label: string; label_th?: string; kind: 'check' | 'number' | 'text' | 'choice';
  required?: boolean; unit?: string; min?: number; max?: number; options?: string[] };
export type WO = { id: string; ref: string; kind: 'pm' | 'corrective' | 'inspection'; status: string; priority: string; title: string;
  description: string | null; site_id: string | null; site_name: string | null; asset_id: string | null; asset_code: string | null;
  asset_name: string | null; checklist: ChecklistItem[]; due_on: string | null; assignee_id: string | null; assignee_name: string | null;
  created_by: string | null; results: Record<string, unknown>; findings: string | null; completed_by: string | null;
  completed_at: string | null; verify_note: string | null; created_at: string };
export type Asset = { id: string; code: string; name: string; name_th: string | null; category: string; site_id: string | null;
  site_name: string | null; location: string | null; status: string };
export type Site = { id: string; code: string; name: string; name_th: string | null };
type LogEntry = { id: string; employee_name: string; site_name: string | null; kind: string; body: string; device_time: string };
type Incident = { id: string; ref: string; reported_by: string; reported_by_name: string; site_name: string | null; title: string;
  category: string; severity: string; status: string; occurred_at: string; injuries: boolean; description: string | null };

export type Sub = { kind: 'job'; id: string } | { kind: 'asset'; code: string } | { kind: 'fault'; asset?: Asset }
  | { kind: 'incident'; asset?: Asset } | { kind: 'log' };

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
const back = (ctx: Ctx) => h('button', { class: 'btn sm ghost', onclick: () => ctx.go(null) }, '← ' + t('back'));
const fl = (label: string, el: HTMLElement, full = true) => h('div', { class: full ? 'fl full' : 'fl' }, h('label', null, label), el);

export async function downloadOps(me: Whoami) {
  const day = new Date(); day.setHours(0, 0, 0, 0);
  const [w, a, l, pr, cp] = await Promise.all([
    sb.from('work_orders').select('*').in('status', OPEN).order('due_on', { ascending: true, nullsFirst: false }).limit(300),
    sb.from('assets').select('id, code, name, name_th, category, site_id, site_name, location, status').neq('status', 'retired').order('code').limit(3000),
    sb.from('log_entries').select('id, employee_name, site_name, kind, body, device_time').gte('device_time', day.toISOString())
      .order('device_time', { ascending: false }).limit(100),
    sb.rpc('patrol_today'),
    sb.from('checkpoints').select('id, site_id, code, name, location').eq('active', true).limit(2000),
  ]);
  if (!pr.error) await cache.set('patrol', pr.data);
  if (!cp.error) await cache.set('checkpoints', cp.data);
  if (!w.error) await cache.set('work', w.data);
  if (!a.error) await cache.set('assets', a.data);
  if (!l.error) await cache.set('log', l.data);
  void me;
}

async function jobs(): Promise<WO[]> { return (await cache.get<WO[]>('work')) ?? []; }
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
function sentPhotos(entity: string, id: string) {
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

/** Report a fault, an incident or a log entry, and the site's daily log, for Work. */
export async function reportExtras(ctx: Ctx) {
  const log = (await cache.get<LogEntry[]>('log')) ?? [];
  return [
    h('div', { class: 'qa' },
      h('button', { class: 'btn', onclick: () => ctx.go({ kind: 'fault' }) }, '🔧 ', t('reportFault')),
      h('button', { class: 'btn', onclick: () => ctx.go({ kind: 'incident' }) }, '⚠️ ', t('reportIncident')),
      h('button', { class: 'btn', onclick: () => ctx.go({ kind: 'log' }) }, '📝 ', t('addLog'))),
    card(t('dailyLog'), log.length ? h('ul', { class: 'list' }, log.slice(0, 20).map((l) => h('li', null,
      h('div', { class: 'grow' }, h('div', { class: 'sm' }, l.body),
        h('div', { class: 'xs mut' }, [time(l.device_time), l.employee_name, l.site_name, t(({ note: 'kNote', handover: 'kHandover', patrol: 'kPatrol', reading: 'kReading' } as Record<string, Key>)[l.kind] ?? 'kNote')].filter(Boolean).join(' · ')))))) : h('div', { class: 'empty' }, t('nothing')), { flush: true }),
  ];
}

function jobLine(ctx: Ctx, j: WO) {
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
async function scan(ctx: Ctx) {
  let raw: string | null;
  try { raw = await scanQr(t('close')); } catch (e) { toast(cameraErr(e), 'err'); return; }
  if (!raw) return;
  const cp = checkpointCode(raw);
  if (raw.trim().startsWith('TRN:')) { await ctx.checkIn(raw); return; }
  if (cp) await patrolScan(ctx, cp); else ctx.go({ kind: 'asset', code: assetCodeFrom(raw) });
}

// ---------- security patrols ----------
type Round = { route_id: string; route_name: string; site_id: string; site_code: string; round_at: string; total: number; scanned: number; state: 'done' | 'missed' | 'now' | 'later' };
type Checkpoint = { id: string; site_id: string; code: string; name: string; location: string | null };
/** Checkpoint stickers hold "CP:" and the code; a bare CP- code works too. */
const checkpointCode = (raw: string) => { const s = raw.trim().toUpperCase(); return s.startsWith('CP:') ? s.slice(3).trim() : /^CP-[A-Z0-9-]+$/.test(s) ? s : null; };

/** Shows the Patrol app only where the person's sites have checkpoints. */
export async function patrolOn() { return ((await cache.get<Checkpoint[]>('checkpoints')) ?? []).length > 0; }

async function patrolScan(ctx: Ctx, code: string) {
  const cps = (await cache.get<Checkpoint[]>('checkpoints')) ?? [];
  const cp = cps.find((c) => c.code.toUpperCase() === code);
  if (!cp) { toast(t('cpUnknown'), 'err'); return; }
  const id = crypto.randomUUID(), at = new Date().toISOString();
  await ctx.queue({ id, kind: 'patrol', label: `${t('fPatrol')} · ${cp.code} ${cp.name}`,
    args: { p_id: id, p_code: cp.code, p_device_time: at, p_lat: null, p_lng: null, p_note: null } });
  // count it on this phone at once, so the round shows progress before the server answers
  const mine = (await cache.get<{ code: string; at: string }[]>('patrol_mine')) ?? [];
  await cache.set('patrol_mine', [{ code: cp.code, at }, ...mine].slice(0, 100));
  toast(`${t('cpScanned')}: ${cp.name}`);
  ctx.render();
}

export async function patrolView(ctx: Ctx) {
  const mySites = new Set(((await cache.get<Site[]>('sites')) ?? []).map((s) => s.id));
  const all = (await cache.get<Round[]>('patrol')) ?? [];
  const rounds = mySites.size && all.some((r) => mySites.has(r.site_id)) ? all.filter((r) => mySites.has(r.site_id)) : all;
  const today = new Date().toDateString();
  const mine = ((await cache.get<{ code: string; at: string }[]>('patrol_mine')) ?? []).filter((m) => new Date(m.at).toDateString() === today);
  const waiting = ctx.pending.filter((p) => p.kind === 'patrol');
  const cls = (s: Round['state']) => (s === 'done' ? 'grn' : s === 'missed' ? 'red' : s === 'now' ? 'amb' : '');
  const lbl = (s: Round['state']) => t(({ done: 'rDone', missed: 'rMissed', now: 'rNow', later: 'rLater' } as const)[s]);
  return h('div', null,
    card(null, [h('div', { class: 'row' }, h('button', { class: 'btn p', onclick: () => scan(ctx) }, '▣ ' + t('scanCheckpoint'))), h('div', { class: 'mut sm' }, t('cpHelp'))]),
    card(t('fRounds'), rounds.length ? h('ul', { class: 'list' }, rounds.map((r) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, h('b', null, r.round_at), ` · ${r.route_name}`), h('div', { class: 'xs mut' }, `${r.site_code} · ${r.scanned}/${r.total}`)),
      h('span', { class: `pill ${cls(r.state)}` }, lbl(r.state))))) : h('div', { class: 'empty' }, t('noRoundsToday')), { flush: true }),
    mine.length ? card(t('cpMine'), h('ul', { class: 'list' }, mine.map((m) => h('li', null,
      h('div', { class: 'grow' }, h('span', { class: 'ref' }, m.code)),
      h('span', { class: 'xs mut' }, time(m.at), waiting.some((w) => w.args.p_code === m.code && w.args.p_device_time === m.at) ? ' · ' + t('waitingSend') : '')))), { flush: true }) : null);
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
  const mineToDo = (j.assignee_id === meId || !j.assignee_id) && ['open', 'in_progress', 'on_hold'].includes(j.status);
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

// ---------- Team: jobs to check and open incidents ----------
export async function teamExtras(ctx: Ctx) {
  const meId = ctx.me.employee!.id;
  const [w, i, people] = await Promise.all([
    sb.from('work_orders').select('*').in('status', ['done', 'open']).order('completed_at', { ascending: true }).limit(100),
    sb.from('incidents').select('*').neq('status', 'closed').neq('reported_by', meId).order('occurred_at', { ascending: false }).limit(50),
    sb.from('employees').select('id, full_name').eq('status', 'active'),
  ]);
  if (w.error || i.error) return [h('div', { class: 'banner bad' }, errText(w.error || i.error))];
  const toCheck = (w.data as WO[]).filter((j) => j.status === 'done' && j.completed_by !== meId);
  const unassigned = (w.data as WO[]).filter((j) => j.status === 'open' && !j.assignee_id);
  const incidents = i.data as Incident[];
  const team = (people.data ?? []) as { id: string; full_name: string }[];
  const mfa = () => ensureMfa(ctx.root, () => ctx.render());
  const run = async (fn: string, args: Record<string, unknown>) => {
    const { error } = await sb.rpc(fn, args);
    if (error) toast(errText(error), 'err'); else toast(t('saved'));
    ctx.render();
  };
  const failedCount = (j: WO) => (j.checklist ?? []).filter((it) => it.kind === 'check' && j.results?.[it.key] === false).length;
  const sevPill = (s: string) => h('span', { class: `pill ${s === 'critical' || s === 'high' ? 'red' : s === 'medium' ? 'amb' : ''}` },
    t(({ low: 'sevLow', medium: 'sevMedium', high: 'sevHigh', critical: 'sevCritical' } as Record<string, Key>)[s] ?? 'sevLow'));

  return [
    card(`${t('toCheck')} (${toCheck.length})`, !toCheck.length ? h('div', { class: 'empty' }, t('nothing')) : h('ul', { class: 'list' }, toCheck.map((j) => h('li', null,
      h('div', { class: 'grow' },
        h('div', null, h('span', { class: 'ref' }, j.ref), ' ', h('span', { class: 'b' }, j.title)),
        h('div', { class: 'xs mut' }, [j.assignee_name, j.completed_at ? fmtDateTime(j.completed_at, lang) : '',
          failedCount(j) ? `${failedCount(j)} × ${t('notOk')}` : ''].filter(Boolean).join(' · ')),
        j.findings ? h('div', { class: 'xs' }, j.findings) : null, sentPhotos('work_order', j.id)),
      h('div', { class: 'row' },
        h('button', { class: 'btn p sm', onclick: async () => { if (await mfa()) await run('verify_work', { p_id: j.id, p_ok: true, p_note: null }); } }, t('checkOk')),
        h('button', { class: 'btn sm d', onclick: async () => {
          const why = prompt(t('redoWhat')); if (!why) return;
          if (await mfa()) await run('verify_work', { p_id: j.id, p_ok: false, p_note: why });
        } }, t('sendBack')))))), { flush: true }),
    unassigned.length ? card(`${t('unassigned')} (${unassigned.length})`, h('ul', { class: 'list' }, unassigned.map((j) => {
      const sel = h('select', { onchange: () => sel.value && run('assign_work', { p_id: j.id, p_employee: sel.value }) },
        opt('', t('assign')), team.map((p) => opt(p.id, p.full_name)));
      return h('li', null, h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, j.ref), ' ', j.title),
        h('div', { class: 'xs mut' }, [j.site_name, j.due_on ? `${t('dueOn')} ${fmtDate(j.due_on, lang)}` : ''].filter(Boolean).join(' · '))), sel);
    })), { flush: true }) : null,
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
