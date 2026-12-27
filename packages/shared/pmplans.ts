// Planned maintenance for a team's own assets: plans, checklists and the jobs they make.
// IT uses it for IT asset PM; the jobs show in the field app under the IT asset PM task.
// Facility keeps its own screens for equipment inspections; both use the same server engine.
import { sb, errText } from './supabase';
import { card, field, sheet } from './shell';
import { h, toast, fmtDate } from './ui';
import { t, lang, type Key } from './i18n';

export type PmItem = { key: string; label: string; label_th?: string; kind: 'check' | 'number' | 'text' | 'choice'; required?: boolean; unit?: string; options?: string[] };
export type PmChecklist = { id: string; name: string; name_th: string | null; items: PmItem[]; active: boolean };
export type PmPlan = { id: string; code: string; name: string; asset_id: string | null; asset_code: string | null; asset_name: string | null; site_id: string | null;
  site_name: string | null; checklist_id: string | null; checklist_name: string | null; every_n: number; every_unit: string; next_due: string; lead_days: number;
  assignee_id: string | null; assignee_name: string | null; priority: string; active: boolean };
export type PmJob = { id: string; ref: string; kind: string; status: string; title: string; site_name: string | null; asset_code: string | null;
  assignee_name: string | null; due_on: string | null; completed_at: string | null };
export type PmAsset = { id: string; code: string; name: string; name_th: string | null; site_id: string | null; site_name: string | null };

export type PmData = { plans: PmPlan[]; checklists: PmChecklist[]; jobs: PmJob[]; assets: PmAsset[]; people: { id: string; full_name: string }[] };

const TXT = {
  en: { plans: 'PM plans', checklists: 'Checklists', jobs: 'Open PM jobs', code: 'Plan code', name: 'Plan name', asset: 'Asset', site: 'Site (when no asset)',
    madeNow: 'Saved. The plan is due, so its job is ready in the field app now.', noPeople: 'Nobody can do these jobs yet. Give people "Do IT asset PM jobs" in Users Management > Roles & rights.',
    mfa: 'Saving asks for your second sign-in step.', every: 'Every' },
  th: { plans: 'แผนบำรุงรักษา', checklists: 'รายการตรวจ', jobs: 'งานบำรุงรักษาที่เปิดอยู่', code: 'รหัสแผน', name: 'ชื่อแผน', asset: 'ทรัพย์สิน', site: 'สถานที่ (เมื่อไม่ระบุทรัพย์สิน)',
    madeNow: 'บันทึกแล้ว แผนนี้ถึงกำหนด จึงสร้างงานในแอปภาคสนามให้ทันที', noPeople: 'ยังไม่มีผู้ที่ทำงานนี้ได้ ให้สิทธิ์ "ทำงานบำรุงรักษาทรัพย์สินไอที" ได้ที่ จัดการผู้ใช้ > บทบาทและสิทธิ์',
    mfa: 'การบันทึกต้องยืนยันตัวตนขั้นที่สอง', every: 'ทุก' },
};
const p = (k: keyof typeof TXT.en) => (lang === 'th' ? TXT.th : TXT.en)[k];
const opt = (v: string, label: string, sel = false) => h('option', { value: v, selected: sel || undefined }, label);
const everyKey = (u: string) => ({ day: 'unitDay', week: 'unitWeek', month: 'unitMonth', year: 'unitYear' } as Record<string, Key>)[u] ?? 'unitMonth';
const prioKey = (x: string) => ({ low: 'pLow', normal: 'pNormal', high: 'pHigh', urgent: 'pUrgent' } as Record<string, Key>)[x] ?? 'pNormal';
const today = () => new Date().toLocaleDateString('en-CA');

/** Loads a team's plans, checklists, open jobs, assets (by asset group code) and the people who can do its jobs. */
export async function loadPm(team: 'it', groupCode: string, task: 'itpm'): Promise<PmData> {
  const [pl, cl, jb, as, pe] = await Promise.all([
    sb.from('pm_plans').select('*').eq('team', team).order('next_due'),
    sb.from('checklists').select('*').eq('team', team).order('name'),
    sb.from('work_orders').select('id, ref, kind, status, title, site_name, asset_code, assignee_name, due_on, completed_at').eq('team', team)
      .in('status', ['open', 'in_progress', 'on_hold', 'done']).order('due_on', { ascending: true, nullsFirst: false }).limit(500),
    sb.from('assets').select('id, code, name, name_th, site_id, site_name').eq('group_code', groupCode).neq('status', 'retired').order('code').limit(5000),
    sb.rpc('field_task_people', { p_task: task }),
  ]);
  return { plans: (pl.data ?? []) as PmPlan[], checklists: (cl.data ?? []) as PmChecklist[], jobs: (jb.data ?? []) as PmJob[],
    assets: (as.data ?? []) as PmAsset[], people: (pe.data ?? []) as PmData['people'] };
}

type Opts = { team: 'it'; data: PmData; canEdit: boolean; mfa: () => Promise<boolean>; refresh: () => Promise<void> };

async function call<T = unknown>(fn: string, args: Record<string, unknown>): Promise<T | null> {
  const { data, error } = await sb.rpc(fn, args);
  if (error) { toast(errText(error), 'err'); return null; }
  return data as T;
}

/** The PM page: plans, checklists, and open jobs. */
export function pmView(o: Opts): Node[] {
  const { plans, checklists, jobs } = o.data;
  const pill = (s: string) => h('span', { class: `pill ${s === 'done' ? 'blu' : s === 'in_progress' ? 'acc' : s === 'on_hold' ? 'amb' : ''}` }, t(`wo_${s}` as Key));
  return [
    card(`${p('plans')} (${plans.length})`, plans.length ? h('table', { class: 'tbl' },
      h('thead', null, h('tr', null, h('th', null, p('code')), h('th', null, p('name')), h('th', null, p('every')), h('th', null, t('nextDue')), h('th', null, t('assignee')))),
      h('tbody', null, plans.map((x) => h('tr', { class: 'r', onclick: o.canEdit ? () => editPlan(o, x) : undefined },
        h('td', { class: 'mono' }, x.code),
        h('td', null, h('div', null, x.name), h('div', { class: 'mut xs' }, [x.asset_code, x.site_name, x.checklist_name].filter(Boolean).join(' · '))),
        h('td', { class: 'sm' }, `${x.every_n} ${t(everyKey(x.every_unit))}`),
        h('td', { class: `mono sm ${x.active && x.next_due < today() ? 'bad' : ''}` }, x.next_due),
        h('td', { class: 'sm' }, x.active ? (x.assignee_name ?? t('unassigned')) : h('span', { class: 'pill' }, '—')))))) : h('div', { class: 'empty' }, t('nothing')), {
      flush: true,
      acts: o.canEdit ? [
        h('button', { class: 'btn sm', onclick: async () => { if (!(await o.mfa())) return; const n = await call<number>('admin_run_pm', {}); if (n !== null) { toast(`${t('pmMade')}: ${n}`); await o.refresh(); } } }, t('runPm')),
        h('button', { class: 'btn sm p', onclick: () => editPlan(o) }, '+ ' + t('add')),
      ] : [],
    }),
    card(`${p('jobs')} (${jobs.length})`, jobs.length ? h('ul', { class: 'list' }, jobs.map((j) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, j.ref), ' ', j.title),
        h('div', { class: 'xs mut' }, [t(`kind_${j.kind}` as Key), j.asset_code, j.site_name, j.assignee_name ?? t('unassigned'), j.due_on ? `${t('dueOn')} ${fmtDate(j.due_on, lang)}` : ''].filter(Boolean).join(' · '))),
      j.due_on && j.due_on < today() && j.status !== 'done' ? h('span', { class: 'pill red' }, t('overdue')) : pill(j.status)))) : h('div', { class: 'empty' }, t('nothing')), { flush: true }),
    card(`${p('checklists')} (${checklists.length})`, checklists.length ? h('ul', { class: 'list' }, checklists.map((c) => h('li', { class: o.canEdit ? 'r' : '', onclick: o.canEdit ? () => editChecklist(o, c) : undefined },
      h('div', { class: 'grow' }, h('div', { class: 'b' }, c.name), h('div', { class: 'xs mut' }, `${c.items.length} ${t('items')}`))))) :
      h('div', { class: 'empty' }, t('nothing')), { flush: true, acts: o.canEdit ? [h('button', { class: 'btn sm', onclick: () => editChecklist(o) }, '+ ' + t('add'))] : [] }),
  ];
}

function editPlan(o: Opts, x?: PmPlan) {
  const { assets, checklists, people } = o.data;
  const sites = [...new Map(assets.filter((a) => a.site_id).map((a) => [a.site_id!, a.site_name ?? ''])).entries()];
  const f = {
    code: h('input', { value: x?.code ?? '', required: true, autocapitalize: 'characters' }) as HTMLInputElement,
    name: h('input', { value: x?.name ?? '', required: true }) as HTMLInputElement,
    asset_id: h('select', null, opt('', t('none'), !x?.asset_id), assets.map((a) => opt(a.id, `${a.code} · ${lang === 'th' && a.name_th ? a.name_th : a.name}${a.site_name ? ' · ' + a.site_name : ''}`, a.id === x?.asset_id))) as HTMLSelectElement,
    site_id: h('select', null, opt('', t('none'), !(x && !x.asset_id)), sites.map(([id, n]) => opt(id, n, Boolean(x && !x.asset_id && x.site_id === id)))) as HTMLSelectElement,
    checklist_id: h('select', null, opt('', t('none'), !x?.checklist_id), checklists.map((c) => opt(c.id, c.name, c.id === x?.checklist_id))) as HTMLSelectElement,
    every_n: h('input', { type: 'number', min: 1, max: 366, value: x?.every_n ?? 1, required: true }) as HTMLInputElement,
    every_unit: h('select', null, ['day', 'week', 'month', 'year'].map((u) => opt(u, t(everyKey(u)), u === (x?.every_unit ?? 'month')))) as HTMLSelectElement,
    next_due: h('input', { type: 'date', value: x?.next_due ?? today(), required: true }) as HTMLInputElement,
    lead_days: h('input', { type: 'number', min: 0, max: 60, value: x?.lead_days ?? 3 }) as HTMLInputElement,
    assignee_id: h('select', null, opt('', t('none'), !x?.assignee_id), people.map((q) => opt(q.id, q.full_name, q.id === x?.assignee_id))) as HTMLSelectElement,
    priority: h('select', null, ['low', 'normal', 'high', 'urgent'].map((q) => opt(q, t(prioKey(q)), q === (x?.priority ?? 'normal')))) as HTMLSelectElement,
  };
  const active = h('input', { type: 'checkbox', checked: x ? x.active : true }) as HTMLInputElement;
  const { close } = sheet(x ? `${t('edit')} · ${x.code}` : `${t('add')} · ${p('plans')}`, [
    h('div', { class: 'fg' }, field(p('code'), f.code), field(p('name'), f.name), field(p('asset'), f.asset_id), field(p('site'), f.site_id),
      field(t('checklist'), f.checklist_id), field(t('priority'), f.priority), field(t('every'), f.every_n), field(' ', f.every_unit),
      field(t('nextDue'), f.next_due), field(t('leadDays'), f.lead_days), field(t('assignee'), f.assignee_id),
      h('label', { class: 'fl chkline' }, active, ' ', t('active'))),
    people.length ? null : h('div', { class: 'mut sm' }, p('noPeople')),
    h('div', { class: 'mut sm' }, p('mfa')),
  ].filter(Boolean) as Node[], [h('button', { type: 'submit', class: 'btn p' }, t('save'))], async () => {
    if (!(await o.mfa())) return;
    const body: Record<string, unknown> = { id: x?.id ?? '', active: active.checked, team: o.team };
    for (const [k, el] of Object.entries(f)) body[k] = el.value.trim();
    const r = await call<{ jobs_made?: number }>('admin_save_plan', { p: body });
    if (r === null) return;
    close(); toast(r?.jobs_made ? p('madeNow') : t('saved')); await o.refresh();
  });
}

function editChecklist(o: Opts, c?: PmChecklist) {
  const name = h('input', { value: c?.name ?? '', required: true }) as HTMLInputElement;
  const nameTh = h('input', { value: c?.name_th ?? '' }) as HTMLInputElement;
  const rows = h('div', { class: 'items' });
  const kinds: [PmItem['kind'], Key][] = [['check', 'kCheck'], ['number', 'kNumber'], ['text', 'kText'], ['choice', 'kChoice']];
  type RowEls = { label: HTMLInputElement; label_th: HTMLInputElement; kind: HTMLSelectElement; unit: HTMLInputElement; options: HTMLInputElement; required: HTMLInputElement; key?: string };
  const all: RowEls[] = [];
  const addRow = (it?: PmItem) => {
    const r: RowEls = {
      label: h('input', { value: it?.label ?? '', placeholder: t('itemLabel'), required: true }) as HTMLInputElement,
      label_th: h('input', { value: it?.label_th ?? '', placeholder: t('nameTh') }) as HTMLInputElement,
      kind: h('select', null, kinds.map(([k, l]) => opt(k, t(l), k === (it?.kind ?? 'check')))) as HTMLSelectElement,
      unit: h('input', { value: it?.unit ?? '', placeholder: t('unitOfMeasure') }) as HTMLInputElement,
      options: h('input', { value: (it?.options ?? []).join(', '), placeholder: t('options') }) as HTMLInputElement,
      required: h('input', { type: 'checkbox', checked: it ? it.required !== false : true }) as HTMLInputElement,
      key: it?.key,
    };
    all.push(r);
    const row = h('div', { class: 'itemrow' }, r.label, r.label_th, r.kind, r.unit, r.options, h('label', { class: 'chkline' }, r.required, ' ', t('required')),
      h('button', { type: 'button', class: 'btn sm ghost', onclick: () => { row.remove(); all.splice(all.indexOf(r), 1); } }, '✕'));
    rows.appendChild(row);
  };
  (c?.items ?? []).forEach(addRow);
  if (!c) addRow();
  const { close } = sheet(c ? `${t('edit')} · ${c.name}` : `${t('add')} · ${p('checklists')}`, [
    h('div', { class: 'fg' }, field(t('name'), name), field(t('nameTh'), nameTh)),
    h('div', { class: 'dsec' }, t('items')), rows,
    h('button', { type: 'button', class: 'btn sm', onclick: () => addRow() }, '+ ' + t('addItem')),
  ], [h('button', { type: 'submit', class: 'btn p' }, t('save'))], async () => {
    if (!(await o.mfa())) return;
    const items: PmItem[] = all.map((r, i) => {
      const kind = r.kind.value as PmItem['kind'];
      const it: PmItem = { key: r.key ?? `i${Date.now().toString(36)}${i}`, label: r.label.value.trim(), kind, required: r.required.checked };
      if (r.label_th.value.trim()) it.label_th = r.label_th.value.trim();
      if (kind === 'number' && r.unit.value.trim()) it.unit = r.unit.value.trim();
      if (kind === 'choice') it.options = r.options.value.split(',').map((v) => v.trim()).filter(Boolean);
      return it;
    });
    const res = await call('admin_save_checklist', { p: { id: c?.id ?? '', name: name.value.trim(), name_th: nameTh.value.trim(), items, active: true, team: o.team } });
    if (res === null) return;
    close(); toast(t('saved')); await o.refresh();
  });
}
