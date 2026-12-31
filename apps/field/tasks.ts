// Work tab: the field tasks a person has rights to (Do, Assign or View in Roles & rights).
// One task opens straight into its list; two or more show "My jobs today" and a tile per task.
// Equipment inspection (Facility) and IT asset PM (IT) share the same job engine, split by team.
import { sb, errText, can, type Whoami } from '../../packages/shared/supabase';
import { ensureMfa } from '../../packages/shared/auth';
import { card, field, sheet } from '../../packages/shared/shell';
import { scanQr } from '../../packages/shared/qrscan';
import { icon } from '../../packages/shared/icons';
import { h, toast, fmtDate, fmtDateTime, todayIso } from '../../packages/shared/ui';
import { t, lang, type Key } from '../../packages/shared/i18n';
import { cache } from './store';
import { type Ctx, type WO, type Asset, type Site, jobs, jobLine, scan, back, patrolView, sentPhotos, assetCodeFrom } from './ops';

export type TaskKey = 'inspect' | 'patrol' | 'itpm' | 'count';
const ORDER: TaskKey[] = ['inspect', 'patrol', 'itpm', 'count'];
const NAME: Record<TaskKey, Key> = { inspect: 'tInspect', patrol: 'tPatrol', itpm: 'tItpm', count: 'tCount' };
const TEAM = { inspect: 'facility', itpm: 'it' } as const;
/** Which licence a task needs. */
const LICENCE: Record<TaskKey, string[]> = { inspect: ['facility'], patrol: ['facility'], itpm: ['it'], count: ['assets'] };

type Rights = { do: boolean; assign: boolean; view: boolean };
export const rightsFor = (me: Whoami, k: TaskKey): Rights =>
  ({ do: can(me, 'field', `${k}.do`), assign: can(me, 'field', `${k}.assign`), view: can(me, 'field', `${k}.view`) });

/** The tasks this person has any right to, in a fixed order. */
export function myTasks(me: Whoami, licensed: (k: string) => boolean): TaskKey[] {
  // asset counts are a Standard feature: the Free plan of Assets leaves them out
  return ORDER.filter((k) => LICENCE[k].some(licensed) && !(k === 'count' && me.plan_off?.includes('assets.counts')) && Object.values(rightsFor(me, k)).some(Boolean));
}

/** What the Work page shows: Equipment inspection (Facility) and IT asset PM (IT) share one icon, "Inspection & PM",
 *  because they are the same workflow for two teams. Rights stay per task, so each person only sees their own team's jobs. */
export type TileKey = 'ipm' | 'patrol' | 'count';
const TILE_NAME: Record<TileKey, Key> = { ipm: 'tIpm', patrol: 'tPatrol', count: 'tCount' };
const TILE_ICON: Record<TileKey, string> = { ipm: 'wrench', patrol: 'route', count: 'clipboard' };
const tileOf = (k: TaskKey): TileKey => (k === 'inspect' || k === 'itpm' ? 'ipm' : k);
const tasksOf = (tile: TileKey, all: TaskKey[]): TaskKey[] => all.filter((k) => tileOf(k) === tile);
export function myTiles(me: Whoami, licensed: (k: string) => boolean): TileKey[] {
  return [...new Set(myTasks(me, licensed).map(tileOf))];
}
const IPM_TAB = 'field.ipm_tab';

type Round = { route_id: string; route_name: string; site_id: string; site_code: string; round_at: string; total: number; scanned: number; state: 'done' | 'missed' | 'now' | 'later' };
export type Count = { id: string; ref: string; group_name: string; site_name: string | null; title: string; status: string; expected: number; found: number;
  unexpected?: number; unknown?: number; closed_at: string | null };
type AssetInfo = { code: string; name: string; location: string | null; make?: string | null; model?: string | null; serial_no?: string | null;
  photo_path?: string | null; site_name?: string | null; condition?: string | null; note?: string | null; wrong_location?: boolean };
type CountItem = AssetInfo & { found: boolean | null; at: string | null };
type CountDetail = { id: string; ref: string; title: string; status: string; unknown: string[]; can_scan: boolean; can_close: boolean;
  items: CountItem[]; extra: (AssetInfo & { at?: string | null })[] };

const today = () => todayIso();
const isToday = (iso: string | null) => Boolean(iso) && new Date(iso!).toDateString() === new Date().toDateString();
const live = (j: WO) => ['open', 'in_progress', 'on_hold'].includes(j.status);
const teamOf = (j: WO) => j.team ?? 'facility';

async function rounds(ctx: Ctx, all: boolean) {
  const mySites = new Set((await list<Site>('sites')).map((s) => s.id));
  const rows = await list<Round>('patrol');
  return all || !mySites.size ? rows : rows.filter((r) => mySites.has(r.site_id));
}
/** Reads a list from the phone's cache; anything that is not a list counts as empty, so one bad entry never stops the page. */
async function list<T>(key: string): Promise<T[]> { const v = await cache.get<T[]>(key); return Array.isArray(v) ? v : []; }
async function counts() { return list<Count>('asset_counts'); }

/** The jobs of one task that this person looks after: their own, plus everything for those who assign or view. */
async function taskJobs(ctx: Ctx, k: 'inspect' | 'itpm', r: Rights) {
  const meId = ctx.me.employee!.id;
  return (await jobs()).filter((j) => teamOf(j) === TEAM[k] && (r.assign || r.view || j.assignee_id === meId || !j.assignee_id));
}

/** Due, overdue and done numbers for a task's tile. */
async function tally(ctx: Ctx, k: TaskKey, r: Rights): Promise<{ due: number; late: number; done: number; open?: number }> {
  if (k === 'inspect' || k === 'itpm') {
    const list = await taskJobs(ctx, k, r);
    return {
      due: list.filter((j) => live(j) && (!j.due_on || j.due_on <= today())).length,
      late: list.filter((j) => live(j) && j.due_on && j.due_on < today()).length,
      done: list.filter((j) => (j.status === 'done' || j.status === 'closed') && isToday(j.completed_at)).length,
    };
  }
  if (k === 'patrol') {
    const list = await rounds(ctx, r.assign || r.view);
    return { due: list.filter((x) => x.state === 'now' || x.state === 'later').length, late: list.filter((x) => x.state === 'missed').length,
      done: list.filter((x) => x.state === 'done').length };
  }
  const list = await counts();
  return { due: 0, late: 0, done: list.filter((c) => c.status !== 'open' && isToday(c.closed_at)).length, open: list.filter((c) => c.status === 'open').length };
}

// ---------- the Work page ----------
export async function workHome(ctx: Ctx, tiles: TileKey[], all: TaskKey[], open: (k: TileKey) => void) {
  const meId = ctx.me.employee!.id;
  const tasks = all;
  type Row = { sort: string; el: HTMLElement };
  const rows: Row[] = [];
  for (const k of tasks) {
    const r = rightsFor(ctx.me, k);
    if (!r.do) continue;
    if (k === 'inspect' || k === 'itpm') {
      for (const j of (await jobs()).filter((x) => teamOf(x) === TEAM[k] && x.assignee_id === meId && live(x) && (!x.due_on || x.due_on <= today()))) {
        rows.push({ sort: j.due_on && j.due_on < today() ? '0' : '2', el: tagged(k, jobLine(ctx, j)) });
      }
    } else if (k === 'patrol') {
      for (const x of (await rounds(ctx, false)).filter((y) => y.state === 'now' || y.state === 'later')) {
        rows.push({ sort: (x.state === 'now' ? '1' : '3') + x.round_at, el: tagged(k, h('li', { class: 'r', onclick: () => open('patrol') },
          h('div', { class: 'grow' }, h('div', null, h('b', null, x.round_at), ` · ${x.route_name}`), h('div', { class: 'xs mut' }, `${x.site_code} · ${x.scanned}/${x.total}`)),
          h('span', { class: `pill ${x.state === 'now' ? 'amb' : ''}` }, t(x.state === 'now' ? 'rNow' : 'rLater')))) });
      }
    } else {
      for (const c of (await counts()).filter((y) => y.status === 'open')) rows.push({ sort: '4', el: tagged(k, countLine(ctx, c)) });
    }
  }
  rows.sort((a, b) => a.sort.localeCompare(b.sort));
  const tileEls = await Promise.all(tiles.map(async (tile) => {
    const ks = tasksOf(tile, tasks);
    const n = { due: 0, late: 0, done: 0, open: undefined as number | undefined };
    for (const k of ks) { const x = await tally(ctx, k, rightsFor(ctx.me, k)); n.due += x.due; n.late += x.late; n.done += x.done; if (x.open !== undefined) n.open = (n.open ?? 0) + x.open; }
    const viewOnly = ks.every((k) => { const r = rightsFor(ctx.me, k); return !r.do && !r.assign; });
    const sub = n.open !== undefined ? `${n.open} ${t('tOpen')}` : [`${n.due} ${t('tDue')}`, n.late ? `${n.late} ${t('overdue').toLowerCase()}` : '', `${n.done} ${t('tDone')}`].filter(Boolean).join(' · ');
    return h('button', { class: 'stile', onclick: () => open(tile) },
      h('span', { class: 'sti' }, icon(TILE_ICON[tile]), n.late ? h('span', { class: 'badge' }, n.late > 9 ? '9+' : n.late) : null),
      h('span', { class: 'stl' }, t(TILE_NAME[tile])), h('span', { class: 'sts' }, viewOnly ? t('viewOnly') : sub));
  }));
  // the tasks in one row, four across, sliding sideways when there are more; then today's jobs
  return h('div', null,
    h('div', { class: 'stiles c4 trow' }, tileEls),
    tasks.some((k) => rightsFor(ctx.me, k).do) ? card(t('jobsToday'), rows.length ? h('ul', { class: 'list' }, rows.map((x) => x.el)) : h('div', { class: 'empty' }, t('nothingToday')), { flush: true }) : null);
}

/** Adds the task's name under a line in the mixed list. */
function tagged(k: TaskKey, li: HTMLElement) {
  const meta = li.querySelector('.grow');
  meta?.appendChild(h('div', { class: 'xs mut' }, t(NAME[k])));
  return li;
}

/** One icon's page. With `home` set, a back link returns to the tiles. Inspection & PM shows Facility and IT tabs
 *  only for someone with rights to both; everyone else goes straight to their own team's jobs. */
export async function taskView(ctx: Ctx, tile: TileKey, all: TaskKey[], home: (() => void) | null) {
  const ks = tasksOf(tile, all);
  const saved = localStorage.getItem(IPM_TAB) as TaskKey | null;
  const k: TaskKey = ks.length > 1 && saved && ks.includes(saved) ? saved : ks[0];
  const r = rightsFor(ctx.me, k);
  const head = h('div', { class: 'row' }, home ? h('button', { class: 'btn sm ghost', onclick: home }, '← ' + t('back')) : null,
    h('b', { class: 'grow' }, t(TILE_NAME[tile])), !r.do && !r.assign ? h('span', { class: 'pill' }, t('viewOnly')) : null);
  const tabs = ks.length > 1 ? h('div', { class: 'seg' }, ks.map((x) => h('button', { class: x === k ? 'on' : '',
    onclick: () => { localStorage.setItem(IPM_TAB, x); ctx.render(); } }, t(x === 'inspect' ? 'tileFac' : 'tileIt')))) : null;
  const body = k === 'patrol' ? await patrolView(ctx, { do: r.do, all: r.assign || r.view }) : k === 'count' ? await countsView(ctx, r) : await jobsView(ctx, k, r);
  return h('div', null, head, tabs, body);
}

// ---------- equipment inspection and IT asset PM ----------
async function jobsView(ctx: Ctx, k: 'inspect' | 'itpm', r: Rights) {
  const meId = ctx.me.employee!.id;
  const list = await taskJobs(ctx, k, r);
  const mine = list.filter((j) => j.assignee_id === meId && j.status !== 'closed');
  const open = list.filter((j) => !j.assignee_id && j.status === 'open');
  const toCheck = list.filter((j) => j.status === 'done' && j.completed_by !== meId);
  const unassigned = list.filter((j) => j.status === 'open' && !j.assignee_id);
  const others = list.filter((j) => live(j) && j.assignee_id && j.assignee_id !== meId);
  const code = h('input', { placeholder: t('assetCode'), autocapitalize: 'characters', autocomplete: 'off' }) as HTMLInputElement;
  const find = () => { const c = code.value.trim().toUpperCase(); if (c) ctx.go({ kind: 'asset', code: c }); };
  const run = async (fn: string, args: Record<string, unknown>) => {
    const { error } = await sb.rpc(fn, args);
    if (error) { toast(errText(error), 'err'); return; }
    toast(t('saved'));
    const fresh = await sb.from('work_orders').select('*').eq('id', args.p_id as string).maybeSingle();
    if (fresh.data) await cache.set('work', (await jobs()).map((j) => (j.id === fresh.data.id ? fresh.data : j)));
    ctx.render();
  };
  const mfa = () => ensureMfa(ctx.root, () => ctx.render());
  const failed = (j: WO) => (j.checklist ?? []).filter((it) => it.kind === 'check' && j.results?.[it.key] === false).length;
  let people: { id: string; full_name: string }[] = [];
  if (r.assign && unassigned.length && navigator.onLine) people = ((await sb.rpc('field_task_people', { p_task: k })).data ?? []) as typeof people;

  return h('div', null,
    r.do ? card(null, h('form', { class: 'codebar', onsubmit: (e: Event) => { e.preventDefault(); find(); } }, h('div', { class: 'fl' }, code),
      h('button', { class: 'btn ibtn', type: 'submit', title: t('find'), 'aria-label': t('find') }, icon('search')),
      h('button', { class: 'btn ibtn', type: 'button', title: t('scan'), 'aria-label': t('scan'), onclick: () => scan(ctx) }, icon('scan')))) : null,
    r.do ? card(t('myJobs'), mine.length ? h('ul', { class: 'list' }, mine.map((j) => jobLine(ctx, j))) : h('div', { class: 'empty' }, t('noJobs')), { flush: true }) : null,
    r.do && open.length && !r.assign ? card(t('siteJobs'), h('ul', { class: 'list' }, open.map((j) => jobLine(ctx, j))), { flush: true }) : null,
    r.assign ? card(`${t('toCheck')} (${toCheck.length})`, !toCheck.length ? h('div', { class: 'empty' }, t('nothing')) : h('ul', { class: 'list' }, toCheck.map((j) => h('li', null,
      h('div', { class: 'grow' },
        h('div', null, h('span', { class: 'ref' }, j.ref), ' ', h('span', { class: 'b' }, j.title)),
        h('div', { class: 'xs mut' }, [j.assignee_name, j.completed_at ? fmtDateTime(j.completed_at, lang) : '', failed(j) ? `${failed(j)} × ${t('notOk')}` : ''].filter(Boolean).join(' · ')),
        j.findings ? h('div', { class: 'xs' }, j.findings) : null, sentPhotos('work_order', j.id)),
      h('div', { class: 'row' },
        h('button', { class: 'btn p sm', onclick: async () => { if (await mfa()) await run('verify_work', { p_id: j.id, p_ok: true, p_note: null }); } }, t('checkOk')),
        h('button', { class: 'btn sm d', onclick: async () => {
          const why = prompt(t('redoWhat')); if (!why) return;
          if (await mfa()) await run('verify_work', { p_id: j.id, p_ok: false, p_note: why });
        } }, t('sendBack')))))), { flush: true }) : null,
    r.assign && unassigned.length ? card(`${t('unassigned')} (${unassigned.length})`, h('ul', { class: 'list' }, unassigned.map((j) => {
      const sel = h('select', { disabled: !people.length || undefined, onchange: () => sel.value && run('assign_work', { p_id: j.id, p_employee: sel.value }) },
        h('option', { value: '' }, t('assign')), people.map((p) => h('option', { value: p.id }, p.full_name))) as HTMLSelectElement;
      return h('li', null, h('div', { class: 'grow', onclick: () => ctx.go({ kind: 'job', id: j.id }) }, h('div', null, h('span', { class: 'ref' }, j.ref), ' ', j.title),
        h('div', { class: 'xs mut' }, [j.site_name, j.due_on ? `${t('dueOn')} ${fmtDate(j.due_on, lang)}` : ''].filter(Boolean).join(' · '))), sel);
    })), { flush: true }) : null,
    r.assign || r.view ? card(`${t('allJobs')} (${others.length + (r.assign ? 0 : unassigned.length)})`,
      (others.length || (!r.assign && unassigned.length)) ? h('ul', { class: 'list' }, [...others, ...(r.assign ? [] : unassigned)].map((j) => jobLine(ctx, j))) : h('div', { class: 'empty' }, t('nothing')), { flush: true }) : null);
}

// ---------- asset counts ----------
function countLine(ctx: Ctx, c: Count) {
  return h('li', { class: 'r', onclick: () => ctx.go({ kind: 'count', id: c.id }) },
    h('div', { class: 'grow' },
      h('div', null, h('span', { class: 'ref' }, c.ref), ' ', h('span', { class: 'b' }, c.title)),
      h('div', { class: 'xs mut' }, [c.group_name, c.site_name, `${c.found} ${t('cOf')} ${c.expected}`].filter(Boolean).join(' · '))),
    h('span', { class: `pill ${c.status === 'open' ? 'acc' : 'grn'}` }, c.status === 'open' ? t('tOpen') : t('cClosed')));
}

async function countsView(ctx: Ctx, r: Rights) {
  const list = await counts();
  const open = list.filter((c) => c.status === 'open');
  const closed = list.filter((c) => c.status !== 'open');
  return h('div', null,
    card(`${t('tCount')} (${open.length})`, open.length ? h('ul', { class: 'list' }, open.map((c) => countLine(ctx, c))) : h('div', { class: 'empty' }, t('cNone')), {
      flush: true, acts: r.assign && navigator.onLine ? [h('button', { class: 'btn sm p', onclick: () => startCount(ctx) }, '+ ' + t('cStart'))] : [] }),
    closed.length ? card(t('cClosed'), h('ul', { class: 'list' }, closed.map((c) => countLine(ctx, c))), { flush: true }) : null);
}

async function startCount(ctx: Ctx) {
  const { data, error } = await sb.rpc('count_groups');
  if (error) { toast(errText(error), 'err'); return; }
  const groups = (data ?? []) as { id: string; code: string; name: string }[];
  if (!groups.length) { toast(t('cNoGroups'), 'err'); return; }
  const sites = (await cache.get<Site[]>('sites')) ?? [];
  const group = h('select', null, groups.map((g) => h('option', { value: g.id }, g.name))) as HTMLSelectElement;
  const site = h('select', null, h('option', { value: '' }, '—'), sites.map((s) => h('option', { value: s.id }, lang === 'th' && s.name_th ? s.name_th : s.name))) as HTMLSelectElement;
  const title = h('input', { maxlength: 120 }) as HTMLInputElement;
  const { close } = sheet(t('cStart'), [h('div', { class: 'fg' }, field(t('cGroup'), group, { full: true }), field(t('cWhere'), site, { full: true }), field(t('cTitle'), title, { full: true }))],
    [h('button', { type: 'submit', class: 'btn p' }, t('cStart'))], async () => {
      const res = await sb.rpc('count_start', { p_group: group.value, p_site: site.value || null, p_title: title.value.trim() || null });
      if (res.error) { toast(errText(res.error), 'err'); return; }
      close();
      const id = (res.data as { id: string }).id;
      const fresh = await sb.from('asset_counts').select('*').eq('id', id).maybeSingle();
      if (fresh.data) await cache.set('asset_counts', [fresh.data, ...(await counts())]);
      ctx.go({ kind: 'count', id });
    });
}

/** One count: scan assets, see what is found, missing, not on the list, or not in the register. Works offline once opened. */
export async function countView(ctx: Ctx, id: string) {
  const key = `count:${id}`;
  if (navigator.onLine) {
    const { data, error } = await sb.rpc('count_detail', { p_count: id });
    if (!error && data) await cache.set(key, data);
  }
  const d = await cache.get<CountDetail>(key);
  if (!d) return h('div', null, back(ctx), h('div', { class: 'banner warn' }, t('cOffline')));
  // scans still waiting to be sent count as found here at once
  const waiting = ctx.pending.filter((p) => p.kind === 'count' && p.args.p_count === id && !p.error).map((p) => String(p.args.p_asset_code).toUpperCase());
  const known = new Set(d.items.map((i) => i.code.toUpperCase()));
  const found = d.items.filter((i) => i.found || waiting.includes(i.code.toUpperCase()));
  const missing = d.items.filter((i) => !(i.found || waiting.includes(i.code.toUpperCase())));
  const extraWaiting = waiting.filter((c) => !known.has(c) && !d.extra.some((x) => x.code.toUpperCase() === c) && !d.unknown.includes(c));
  const open = d.status === 'open';

  const mark = async (raw: string) => {
    const code = assetCodeFrom(raw);
    if (!code) return;
    // show the asset so the counter can check it is the right one, then record its condition, a comment and whether it is in the wrong place
    const listed = d.items.find((i) => i.code.toUpperCase() === code) ?? d.extra.find((i) => i.code.toUpperCase() === code);
    const reg = ((await cache.get<Asset[]>('assets')) ?? []).find((a) => a.code.toUpperCase() === code);
    const info: AssetInfo | null = listed ?? (reg ? { code: reg.code, name: reg.name, location: reg.location, make: reg.make, model: reg.model,
      serial_no: reg.serial_no, photo_path: reg.photo_path, site_name: reg.site_name } : null);
    const onList = known.has(code);
    let res: { condition: string; note: string; wrong: boolean } | null = { condition: '', note: '', wrong: false };
    if (info) { res = await verifyAsset(info, onList); if (!res) return; }
    await ctx.queue({ id: `count:${id}:${code}`, kind: 'count', label: `${d.ref} · ${code}`,
      args: { p_count: id, p_asset_code: code, p_found: true, p_condition: res.condition || null, p_note: res.note || null, p_wrong_location: res.wrong } });
    toast(onList ? `${t('cCounted')}: ${code}` : reg || !navigator.onLine ? `${code}: ${t('cNotList')}` : `${code}: ${t('cUnknownCode')}`);
    ctx.render();
  };
  const camera = async () => {
    let raw: string | null;
    try { raw = await scanQr(t('close')); } catch (e) { toast(errText(e), 'err'); return; }
    if (raw) await mark(raw);
  };
  const code = h('input', { placeholder: t('assetCode'), autocapitalize: 'characters', autocomplete: 'off' }) as HTMLInputElement;
  const closeCount = async () => {
    if (!confirm(t('cCloseConfirm'))) return;
    if (!(await ensureMfa(ctx.root, () => ctx.render()))) return;
    const { error } = await sb.rpc('count_close', { p_count: id, p_note: null });
    if (error) { toast(errText(error), 'err'); return; }
    await cache.set('asset_counts', (await counts()).map((c) => (c.id === id ? { ...c, status: 'closed', closed_at: new Date().toISOString() } : c)));
    toast(t('saved'));
    ctx.go(null);
  };
  const line = (i: AssetInfo, extra?: string) => h('li', null,
    h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, i.code), ' ', i.name), i.location ? h('div', { class: 'xs mut' }, i.location) : null,
      i.note ? h('div', { class: 'xs' }, i.note) : null),
    i.wrong_location ? h('span', { class: 'pill amb' }, t('cvWrongLoc')) : null,
    i.condition && i.condition !== 'Good' ? h('span', { class: 'pill red' }, condLabel(i.condition)) : null,
    extra ? h('span', { class: 'xs mut' }, extra) : null);

  return h('div', null, back(ctx),
    card(null, [
      h('div', null, h('span', { class: 'ref' }, d.ref), ' ', h('span', { class: 'b' }, d.title)),
      h('div', { class: 'cntbig' }, `${found.length} ${t('cOf')} ${d.items.length}`),
      open && d.can_scan ? h('form', { class: 'codebar', onsubmit: (e: Event) => { e.preventDefault(); const v = code.value; code.value = ''; void mark(v); } },
        h('div', { class: 'fl' }, code),
        h('button', { class: 'btn ibtn', type: 'submit', title: t('find'), 'aria-label': t('find') }, icon('search')),
        h('button', { class: 'btn ibtn', type: 'button', title: t('cScan'), 'aria-label': t('cScan'), onclick: camera }, icon('scan'))) : null,
      !open ? h('div', { class: 'banner info' }, t('cClosed')) : null,
    ].filter(Boolean) as Node[]),
    card(`${t('cMissing')} (${missing.length})`, missing.length ? h('ul', { class: 'list' }, missing.map((i) => line(i))) : h('div', { class: 'empty' }, t('nothing')), { flush: true }),
    d.extra.length || extraWaiting.length ? card(`${t('cExtra')} (${d.extra.length + extraWaiting.length})`, h('ul', { class: 'list' },
      [...d.extra.map((i) => line(i)), ...extraWaiting.map((c) => line({ code: c, name: '', location: null }, t('waitingSend')))]), { flush: true }) : null,
    d.unknown.length ? card(`${t('cUnknown')} (${d.unknown.length})`, h('ul', { class: 'list' }, d.unknown.map((c) => h('li', null, h('span', { class: 'ref' }, c)))), { flush: true }) : null,
    card(`${t('cFound')} (${found.length})`, found.length ? h('ul', { class: 'list' }, found.map((i) => line(i, i.at ? fmtDateTime(i.at, lang) : t('waitingSend')))) : h('div', { class: 'empty' }, t('nothing')), { flush: true }),
    open && d.can_close ? h('button', { class: 'btn d', onclick: closeCount }, t('cClose')) : null);
}

const CONDS: [string, Key][] = [['Good', 'cvGood'], ['Damaged', 'cvDamaged'], ['Not working', 'cvNotWorking']];
const condLabel = (v: string) => { const c = CONDS.find(([x]) => x === v); return c ? t(c[1]) : v; };

/** After an asset is scanned in a count: its picture and details to check it is the right one, then its condition,
 *  whether it is in the wrong place, and a comment. Save records the scan; Cancel records nothing. */
function verifyAsset(a: AssetInfo, onList: boolean): Promise<{ condition: string; note: string; wrong: boolean } | null> {
  return new Promise((resolve) => {
    let cond = 'Good';
    const dlg = h('dialog', { class: 'sheet' }) as HTMLDialogElement;
    const pic = h('div', { class: 'avpic' }, h('span', { class: 'xs mut' }, t('cvNoPhoto')));
    if (a.photo_path && navigator.onLine) void sb.storage.from('asset-photos').createSignedUrl(a.photo_path, 600).then(({ data }) => {
      if (data?.signedUrl) pic.replaceChildren(h('img', { src: data.signedUrl, alt: a.name, role: 'button', title: t('cvZoom'), onclick: () => zoomPhoto(data.signedUrl, a.name) }));
    });
    const note = h('textarea', { rows: 2, maxlength: 500, placeholder: onList ? '' : t('cvWhere') }) as HTMLTextAreaElement;
    const wrong = h('input', { type: 'checkbox', class: 'switch', checked: !onList || undefined,
      onchange: () => { note.placeholder = wrong.checked ? t('cvWhere') : ''; } }) as HTMLInputElement;
    const seg = h('div', { class: 'seg' }, CONDS.map(([v, k], i) => h('button', { type: 'button', class: i === 0 ? 'on' : '',
      onclick: (e: Event) => { cond = v; seg.querySelectorAll('button').forEach((b) => b.classList.toggle('on', b === e.currentTarget)); } }, t(k))));
    const done = (v: { condition: string; note: string; wrong: boolean } | null) => { dlg.close(); dlg.remove(); resolve(v); };
    const row = (k: Key, v: string | null | undefined) => (v ? h('div', { class: 'avrow' }, h('span', { class: 'mut' }, t(k)), h('span', null, v)) : null);
    dlg.appendChild(h('form', { onsubmit: (e: Event) => { e.preventDefault(); done({ condition: cond, note: note.value.trim(), wrong: wrong.checked }); } },
      h('div', { class: 'hd' }, h('h2', null, a.name || a.code)),
      h('div', { class: 'bd' },
        h('div', { class: 'avtop' }, pic, h('div', { class: 'grow' },
          h('div', null, h('span', { class: 'ref' }, a.code)),
          !onList ? h('span', { class: 'pill amb' }, t('cvNotOnList')) : null,
          row('cvBrand', [a.make, a.model].filter(Boolean).join(' · ')), row('cvSerial', a.serial_no),
          row('cvShouldBe', [a.site_name, a.location].filter(Boolean).join(' · ')))),
        h('div', { class: 'xs mut' }, t('cvCondition')), seg,
        h('label', { class: 'swrow' }, h('div', { class: 'grow' }, h('div', null, t('cvWrongLoc')), h('div', { class: 'xs mut' }, t('cvWrongLocSub'))), wrong),
        h('label', { class: 'fl' }, h('span', null, t('cvNote')), note)),
      h('div', { class: 'ft' }, h('button', { type: 'submit', class: 'btn p' }, t('save')), h('button', { type: 'button', class: 'btn', onclick: () => done(null) }, t('cvCancel')))));
    dlg.addEventListener('cancel', (e) => { e.preventDefault(); done(null); });
    document.body.appendChild(dlg);
    dlg.showModal();
  });
}

/** Shows a picture full screen; a tap anywhere or the close button closes it. */
export function zoomPhoto(src: string, alt: string) {
  const dlg = h('dialog', { class: 'zoomdlg', onclick: () => { dlg.close(); dlg.remove(); } }) as HTMLDialogElement;
  dlg.append(h('img', { src, alt }), h('button', { type: 'button', class: 'zx', 'aria-label': t('close') }, '✕'));
  dlg.addEventListener('cancel', () => dlg.remove());
  document.body.appendChild(dlg);
  dlg.showModal();
}
