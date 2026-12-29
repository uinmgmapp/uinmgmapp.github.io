// Purchase Requisition, the Self App part of Procurement: ask for something to be bought, follow its approval,
// approve other people's requisitions, and confirm goods when they arrive. Used by the Procurement site and,
// copied unchanged, by the field app (apps/field/pr.ts in the portal repository), so it imports only shared code.
import { sb, errText } from '../../packages/shared/supabase';
import { h, toast, fmtDate, fmtDateTime } from '../../packages/shared/ui';
import { lang } from '../../packages/shared/i18n';
import { card, field, sheet } from '../../packages/shared/shell';

const T = {
  en: {
    newReq: 'New purchase requisition', myReqs: 'My purchase requisitions', none: 'No requisitions yet.', reason: 'Why it is needed', neededBy: 'Needed by', deliverTo: 'Deliver to',
    supplierHint: 'Supplier you suggest (optional)', files: 'Quote or photo (optional, PDF or picture)', items: 'Items', addItem: '+ Item', description: 'What to buy', category: 'Category',
    stockItem: 'Stock item', pickStock: 'Pick the stock item', isAsset: 'Equipment to register as an asset', qty: 'Quantity', unit: 'Unit', price: 'Rough price each', total: 'Rough total',
    send: 'Send to approval', sent: 'Sent. Your supervisor approves first.', cancel: 'Cancel requisition', cancelQ: 'Cancel this requisition?', why: 'Why', back: 'Back',
    approvals: 'Approvals', waitingOn: 'Waiting for', toApprove: 'Waiting for your approval', teamPc: 'Purchase requests to approve', selfApproved: 'Self-approved', costCenter: 'Cost center (unit that pays)', addUnit: '+ Unit', share: 'Share %', sharesTotal: 'Shares add up to', must100: 'Cost center shares must add up to 100%.', pickUnit: 'Pick a unit for each cost center.', project: 'Related project', noProject: 'None (not for a project)', approve: 'Approve', reject: 'Turn down', rejectWhy: 'Why it is turned down',
    approved: 'Approved.', rejected: 'Turned down.', notAssigned: 'not assigned yet (Procurement admin decides)', by: 'by', goods: 'Ready for you', goodsHelp: 'The team has received these items. Open the request and confirm once they are in your hands.', recordGr: 'Record goods received', handed: 'handed to you', readyNow: 'ready for you', waitReg: 'being registered', handoverHelp: 'Confirm only what you have in your hands now. The rest can follow later.', handNow: 'Handed to you now',
    confirm: 'Confirm received', arrivedOn: 'Arrived on', received: 'received', ordered: 'Ordered', onOrder: 'on order', recorded: 'Recorded. Thank you.', nothingArrived: 'Enter how many arrived.',
    needSignal: 'This page needs a signal. Try again when you are online.', requester: 'Requested by', lineOf: 'of',
    s_pending: 'Waiting for approval', s_approved: 'Approved, ready to order', s_rejected: 'Turned down', s_cancelled: 'Cancelled', s_ordered: 'Ordered', s_received: 'Received',
    a_waiting: 'Not yet', a_pending: 'Now', a_approved: 'Approved', a_rejected: 'Turned down', a_skipped: 'Skipped',
  },
  th: {
    newReq: 'สร้างใบขอซื้อ', myReqs: 'ใบขอซื้อของฉัน', none: 'ยังไม่มีใบขอซื้อ', reason: 'เหตุผลที่ต้องใช้', neededBy: 'ต้องการภายใน', deliverTo: 'ส่งที่',
    supplierHint: 'ผู้ขายที่แนะนำ (ไม่บังคับ)', files: 'ใบเสนอราคาหรือรูป (ไม่บังคับ PDF หรือรูปภาพ)', items: 'รายการ', addItem: '+ รายการ', description: 'สิ่งที่ต้องการซื้อ', category: 'หมวด',
    stockItem: 'รายการในสต็อก', pickStock: 'เลือกรายการในสต็อก', isAsset: 'เป็นอุปกรณ์ที่ต้องลงทะเบียนทรัพย์สิน', qty: 'จำนวน', unit: 'หน่วย', price: 'ราคาประมาณต่อหน่วย', total: 'รวมประมาณ',
    send: 'ส่งขออนุมัติ', sent: 'ส่งแล้ว หัวหน้างานของคุณอนุมัติก่อน', cancel: 'ยกเลิกใบขอซื้อ', cancelQ: 'ยกเลิกใบขอซื้อนี้?', why: 'เหตุผล', back: 'กลับ',
    approvals: 'การอนุมัติ', waitingOn: 'รอ', toApprove: 'รอคุณอนุมัติ', teamPc: 'ใบขอซื้อที่รอคุณอนุมัติ', selfApproved: 'อนุมัติเอง', costCenter: 'ศูนย์ต้นทุน (หน่วยงานที่รับค่าใช้จ่าย)', addUnit: '+ หน่วยงาน', share: 'สัดส่วน %', sharesTotal: 'รวมสัดส่วน', must100: 'สัดส่วนศูนย์ต้นทุนต้องรวมได้ 100%', pickUnit: 'เลือกหน่วยงานของทุกศูนย์ต้นทุน', project: 'โครงการที่เกี่ยวข้อง', noProject: 'ไม่มี (ไม่ใช่งานโครงการ)', approve: 'อนุมัติ', reject: 'ไม่อนุมัติ', rejectWhy: 'เหตุผลที่ไม่อนุมัติ',
    approved: 'อนุมัติแล้ว', rejected: 'ไม่อนุมัติแล้ว', notAssigned: 'ยังไม่กำหนด (ผู้ดูแลระบบจัดซื้อเป็นผู้ตัดสิน)', by: 'โดย', goods: 'พร้อมส่งมอบให้คุณ', goodsHelp: 'ทีมรับสินค้าเหล่านี้แล้ว เปิดใบขอซื้อแล้วยืนยันเมื่อของอยู่กับคุณ', recordGr: 'บันทึกการรับสินค้า', handed: 'ส่งมอบให้คุณแล้ว', readyNow: 'พร้อมส่งมอบ', waitReg: 'กำลังลงทะเบียน', handoverHelp: 'ยืนยันเฉพาะของที่อยู่กับคุณตอนนี้ ที่เหลือส่งมอบภายหลังได้', handNow: 'ส่งมอบให้คุณตอนนี้',
    confirm: 'ยืนยันการรับ', arrivedOn: 'ได้รับเมื่อ', received: 'ได้รับแล้ว', ordered: 'สั่งซื้อแล้ว', onOrder: 'อยู่ในใบสั่งซื้อ', recorded: 'บันทึกแล้ว ขอบคุณ', nothingArrived: 'กรอกจำนวนที่ได้รับ',
    needSignal: 'หน้านี้ต้องใช้สัญญาณ ลองอีกครั้งเมื่อออนไลน์', requester: 'ผู้ขอ', lineOf: 'จาก',
    s_pending: 'รออนุมัติ', s_approved: 'อนุมัติแล้ว รอสั่งซื้อ', s_rejected: 'ไม่อนุมัติ', s_cancelled: 'ยกเลิก', s_ordered: 'สั่งซื้อแล้ว', s_received: 'ได้รับแล้ว',
    a_waiting: 'ยังไม่ถึง', a_pending: 'ตอนนี้', a_approved: 'อนุมัติ', a_rejected: 'ไม่อนุมัติ', a_skipped: 'ข้าม',
  },
} as const;
type K = keyof typeof T.en;
export const px = (k: K) => T[lang][k];
const pk = (k: string) => (T[lang] as Record<string, string>)[k] ?? k;

export type Cat = { key: string; en: string; th: string };
export type Req = { id: string; ref: string; employee_id: string; employee_name: string; unit_name: string | null; site_id: string | null; site_name: string | null; needed_by: string | null;
  reason: string; supplier_hint: string | null; files: string[]; total: number; status: string; note: string | null; created_at: string; lines_n: number; waiting_on: string | null; can_decide: boolean;
  project?: { id: string; code: string | null; name: string } | null; handover_n?: number; cost_centers?: { unit_id: string; code: string | null; name: string; name_th: string | null; pct: number }[] };
/** steps decided by a named person (or their acting/delegate); the rest are team checks */
export const NAMED = ['supervisor', 'ladder', 'it_mgr', 'accounting', 'md'];
export type Line = { id: string; req_id: string; line_no: number; description: string; category: string; stock_item_id: string | null; stock_code: string | null; is_asset: boolean;
  qty: number; unit: string; est_price: number; order_id: string | null; order_ref: string | null; order_status: string | null;
  received_qty?: number; ready_qty?: number; handed_qty?: number };
export type Approval = { id: string; req_id: string; step: number; kind: string; approver_id: string | null; backup_id: string | null; label: string; label_th: string | null; approver_name: string | null; backup_name: string | null;
  status: string; decided_by_name: string | null; decided_at: string | null; note: string | null; can_decide: boolean; self_approved?: boolean };
export type OLine = { id: string; description: string; qty: number; unit: string; received_qty: number; req_ref?: string | null; requester_name?: string | null };
export type Order = { id: string; ref: string | null; supplier_name: string | null; status?: string; deliver_by?: string | null };
type Site = { id: string; code: string; name: string };
type Item = { id: string; code: string; name: string; name_th: string | null; variant: string | null; unit: string };
type Unit = { id: string; code: string | null; name: string; name_th: string | null };

const num = (v: number) => Number(v).toLocaleString(lang === 'th' ? 'th-TH' : 'en-GB', { maximumFractionDigits: 2 });
const d = (iso: string | null | undefined) => (iso ? fmtDate(iso.slice(0, 10), lang) : '');
const opt = (v: string, label: string, sel = false) => h('option', { value: v, selected: sel || undefined }, label);
const tone = (s: string) => (['approved', 'ordered', 'received'].includes(s) ? 'grn' : s === 'pending' ? 'amb' : s === 'rejected' ? 'red' : '');
export const reqPill = (s: string) => h('span', { class: `pill ${tone(s)}` }, pk('s_' + s));
const today = () => new Date(Date.now() + 7 * 3600e3).toISOString().slice(0, 10);

async function rpc<T = unknown>(fn: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await sb.rpc(fn, args);
  if (error) { toast(errText(error), 'err'); throw error; }
  return data as T;
}

/** Everything the Self App shows for the signed-in person, plus what waits for their decision. Null when there is no signal.
 *  toApprove: steps where they are the named approver (supervisor or approval ladder), shown in Team.
 *  checks: steps they decide by role (IT/GA check, steps with no approver set), shown in Procurement. */
export type Mine = { reqs: Req[]; lines: Line[]; approvals: Approval[]; toApprove: Req[]; checks: Req[]; ready: Req[]; cats: Cat[] };
export async function loadMine(myId: string): Promise<Mine | null> {
  try {
    const [rq, st, ap] = await Promise.all([
      sb.from('pc_requisitions').select('*').or(`employee_id.eq.${myId},can_decide.eq.true`).order('created_at', { ascending: false }).limit(200),
      sb.rpc('pc_settings'),
      sb.from('pc_approvals').select('*').order('step'),
    ]);
    if (rq.error || st.error) return null;
    const all = rq.data as Req[];
    const reqs = all.filter((r) => r.employee_id === myId);
    const ids = all.map((r) => r.id);
    const ln = ids.length ? await sb.from('pc_req_lines').select('*').in('req_id', ids).order('line_no') : { data: [], error: null };
    const aps = ((ap.data ?? []) as Approval[]).filter((a) => ids.includes(a.req_id));
    const named = (r: Req) => aps.some((a) => a.req_id === r.id && a.can_decide && NAMED.includes(a.kind) && myId !== r.employee_id && (a.approver_id === myId || a.backup_id === myId));
    const decide = all.filter((r) => r.can_decide && r.employee_id !== myId);
    return { reqs, lines: (ln.data ?? []) as Line[], approvals: aps, toApprove: decide.filter(named), checks: decide.filter((r) => !named(r)),
      ready: reqs.filter((r) => Number(r.handover_n) > 0), cats: ((st.data as { categories?: Cat[] }).categories ?? []) };
  } catch { return null; }
}

const catName = (cats: Cat[], k: string) => { const c = cats.find((x) => x.key === k); return c ? (lang === 'th' ? c.th : c.en) : k; };

/** The Self page body: goods to confirm and my requisitions. open(r) shows one requisition. Approvals are in Team (teamPcCard). */
export function mineView(m: Mine | null, o: { open: (r: Req) => void; again: () => void; newReq: () => void }): Node[] {
  if (!m) return [h('div', { class: 'empty' }, px('needSignal'))];
  const reqLi = (r: Req, who = false) => h('li', { class: 'r', onclick: () => o.open(r) },
    h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, r.ref), ' ', who ? r.employee_name : r.reason.slice(0, 60)),
      h('div', { class: 'xs mut' }, [num(r.total), `${r.lines_n} ${px('items')}`, d(r.created_at), r.status === 'pending' && r.waiting_on ? `${px('waitingOn')} ${r.waiting_on}` : null].filter(Boolean).join(' · '))),
    reqPill(r.status));
  return [
    h('div', { class: 'row' }, h('button', { class: 'btn p', onclick: o.newReq }, '+ ' + px('newReq'))),
    m.ready.length ? card(`${px('goods')} (${m.ready.length})`, [h('div', { class: 'mut sm' }, px('goodsHelp')),
      h('ul', { class: 'list' }, m.ready.map((r) => reqLi(r)))] as Node[], { flush: true }) : null,
    card(`${px('myReqs')} (${m.reqs.length})`, m.reqs.length ? h('ul', { class: 'list' }, m.reqs.map((r) => reqLi(r))) : h('div', { class: 'empty' }, px('none')), { flush: true }),
  ].filter(Boolean) as Node[];
}

/** Team: purchase requests where the viewer is the named approver. Null when there are none. */
export function teamPcCard(m: Mine | null, open: (r: Req) => void): Node | null {
  if (!m?.toApprove.length) return null;
  return card(`${px('teamPc')} (${m.toApprove.length})`, h('ul', { class: 'list' }, m.toApprove.map((r) => h('li', { class: 'r', onclick: () => open(r) },
    h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, r.ref), ' ', r.employee_name),
      h('div', { class: 'xs mut' }, [num(r.total), `${r.lines_n} ${px('items')}`, r.reason.slice(0, 60)].filter(Boolean).join(' · '))),
    reqPill(r.status)))), { flush: true });
}

/** One requisition: items, approvals in order, and what the viewer can do. */
export function reqView(r: Req, m: Mine, o: { back: () => void; again: () => void; myId: string; ensureMfa: () => Promise<boolean> }): Node[] {
  const lines = m.lines.filter((l) => l.req_id === r.id), aps = m.approvals.filter((a) => a.req_id === r.id);
  const mineNow = aps.find((a) => a.can_decide);
  const decide = (a: Approval, ok: boolean) => {
    const note = h('textarea', { rows: 2, required: !ok || undefined }) as HTMLTextAreaElement;
    const { close } = sheet(`${ok ? px('approve') : px('reject')} · ${r.ref}`, [field(ok ? px('why') : px('rejectWhy'), note, { full: true })],
      [h('button', { type: 'submit', class: ok ? 'btn p' : 'btn d' }, ok ? px('approve') : px('reject'))], async () => {
        if (!(await o.ensureMfa())) return;
        try { await rpc('pc_decide', { p_approval: a.id, p_approve: ok, p_note: note.value }); close(); toast(ok ? px('approved') : px('rejected')); o.again(); } catch { /* shown */ }
      });
  };
  const files = r.files.length ? h('div', { class: 'row' }, r.files.map((f, i) => h('button', { class: 'btn sm', onclick: () => openFile(f) }, `📎 ${i + 1}`))) : null;
  return [
    h('button', { class: 'backbtn', onclick: o.back }, '← ' + px('back')),
    card(`${r.ref} · ${num(r.total)}`, [
      h('div', { class: 'row' }, reqPill(r.status), r.status === 'pending' && r.waiting_on ? h('span', { class: 'mut sm' }, `${px('waitingOn')} ${r.waiting_on}`) : null),
      h('div', { class: 'fg' },
        h('div', { class: 'fl' }, h('label', null, px('requester')), h('div', null, [r.employee_name, r.unit_name].filter(Boolean).join(' · '))),
        h('div', { class: 'fl' }, h('label', null, px('reason')), h('div', { class: 'pre' }, r.reason)),
        h('div', { class: 'fl' }, h('label', null, px('neededBy')), h('div', null, d(r.needed_by) || '—')),
        h('div', { class: 'fl' }, h('label', null, px('deliverTo')), h('div', null, r.site_name ?? '—')),
        h('div', { class: 'fl' }, h('label', null, px('costCenter')), h('div', null, (r.cost_centers ?? []).map((c) => `${lang === 'th' && c.name_th ? c.name_th : c.name} ${Number(c.pct)}%`).join(', ') || '—')),
        h('div', { class: 'fl' }, h('label', null, px('project')), h('div', null, r.project ? [r.project.code, r.project.name].filter(Boolean).join(' · ') : px('noProject'))),
        r.supplier_hint ? h('div', { class: 'fl' }, h('label', null, px('supplierHint')), h('div', null, r.supplier_hint)) : null,
        r.note ? h('div', { class: 'fl' }, h('label', null, px('why')), h('div', null, r.note)) : null),
      files,
    ] as Node[]),
    card(px('items'), h('ul', { class: 'list' }, lines.map((l) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, `${l.line_no}. ${l.description}`),
        h('div', { class: 'xs mut' }, [catName(m.cats, l.category), l.stock_code, `${num(l.qty)} ${l.unit} × ${num(l.est_price)}`, l.order_ref ? `${px('onOrder')} ${l.order_ref}` : null].filter(Boolean).join(' · ')),
        Number(l.received_qty) > 0 ? h('div', { class: 'xs' }, [`${num(Number(l.received_qty))} ${px('received')}`,
          Number(l.received_qty) > Number(l.ready_qty) ? `${num(Number(l.received_qty) - Number(l.ready_qty))} ${px('waitReg')}` : null,
          Number(l.ready_qty) > Number(l.handed_qty) ? `${num(Number(l.ready_qty) - Number(l.handed_qty))} ${px('readyNow')}` : null,
          Number(l.handed_qty) > 0 ? `${num(Number(l.handed_qty))} ${px('handed')}` : null].filter(Boolean).join(' · ')) : null),
      h('span', { class: 'mut sm' }, num(l.qty * l.est_price))))), { flush: true }),
    card(px('approvals'), h('ul', { class: 'list' }, aps.map((a) => h('li', null,
      h('div', { class: 'grow' }, h('div', null, lang === 'th' && a.label_th ? a.label_th : a.label, a.self_approved ? h('span', { class: 'pill amb', style: 'margin-left:6px' }, px('selfApproved')) : null),
        h('div', { class: 'xs mut' }, a.decided_by_name ? `${px('by')} ${a.decided_by_name} · ${fmtDateTime(a.decided_at!, lang)}${a.note ? ' · ' + a.note : ''}`
          : NAMED.includes(a.kind) ? (a.approver_name ? [a.approver_name, a.backup_name].filter(Boolean).join(' / ') : px('notAssigned')) : '')),
      h('span', { class: `pill ${a.status === 'approved' ? 'grn' : a.status === 'pending' ? 'amb' : a.status === 'rejected' ? 'red' : ''}` }, pk('a_' + a.status))))), { flush: true }),
    mineNow ? h('div', { class: 'row' }, h('button', { class: 'btn p', onclick: () => decide(mineNow, true) }, px('approve')), h('button', { class: 'btn d', onclick: () => decide(mineNow, false) }, px('reject'))) : null,
    r.employee_id === o.myId && ['approved', 'ordered'].includes(r.status) && lines.some((l) => Number(l.ready_qty) > Number(l.handed_qty))
      ? h('div', { class: 'row' }, h('button', { class: 'btn p', onclick: () => handoverSheet(r, lines, o.again) }, px('confirm'))) : null,
    r.employee_id === o.myId && ['pending', 'approved'].includes(r.status) && !lines.some((l) => l.order_id) ? h('div', { class: 'row' },
      h('button', { class: 'btn ghost d', onclick: async () => { if (!confirm(px('cancelQ'))) return; try { await rpc('pc_requisition_cancel', { p_id: r.id, p_note: null }); o.again(); } catch { /* shown */ } } }, px('cancel'))) : null,
  ].filter(Boolean) as Node[];
}

async function openFile(path: string) {
  const w = window.open('', '_blank');
  const { data, error } = await sb.storage.from('pc-files').createSignedUrl(path, 600);
  if (error || !data) { w?.close(); toast(errText(error), 'err'); return; }
  if (w) { w.opener = null; w.location.href = data.signedUrl; } else window.location.href = data.signedUrl;
}

/** New requisition form. home is the person's home site; done() runs after it is sent. */
export async function newReqSheet(cats: Cat[], home: string | null, done: () => void) {
  const [st, it, fl] = await Promise.all([sb.from('sites').select('id, code, name').eq('active', true).order('code'), sb.from('stock_items').select('id, code, name, name_th, variant, unit').eq('active', true).order('name'),
    sb.rpc('pc_form_lists')]);
  const sites = (st.data ?? []) as Site[], items = (it.data ?? []) as Item[];
  const lists = (fl.data ?? { my_unit: null, units: [], projects: [] }) as { my_unit: string | null; units: Unit[]; projects: { id: string; code: string | null; name: string }[] };
  // cost centers: one or more units with % shares that add up to 100 (default: my own unit, 100%)
  const ccBox = h('div', { class: 'prl' });
  const ccTotal = h('b', null, '100%');
  const ccSum = () => [...ccBox.querySelectorAll<HTMLInputElement>('.ccp')].reduce((n, x) => n + (Number(x.value) || 0), 0);
  const ccRecalc = () => { const t = Math.round(ccSum() * 100) / 100; ccTotal.textContent = `${t}%`; ccTotal.style.color = t === 100 ? '' : 'var(--red)'; };
  const addCc = (unit: string | null, pct: number) => {
    const u = h('select', null, opt('', '—'), lists.units.map((x) => opt(x.id, `${x.code ? x.code + ' · ' : ''}${lang === 'th' && x.name_th ? x.name_th : x.name}`, x.id === unit))) as HTMLSelectElement;
    const pc = h('input', { class: 'ccp', type: 'number', min: '0.01', max: '100', step: '0.01', inputmode: 'decimal', value: pct ? String(pct) : '' }) as HTMLInputElement;
    pc.addEventListener('input', ccRecalc);
    const row = h('div', { class: 'prrow cc' }, field(px('costCenter'), u), field(px('share'), pc),
      h('button', { type: 'button', class: 'btn sm ghost', onclick: () => { if (ccBox.children.length > 1) { row.remove(); ccRecalc(); } } }, '×'));
    (row as HTMLElement & { get?: () => unknown }).get = () => ({ unit_id: u.value, pct: Number(pc.value) || 0 });
    ccBox.appendChild(row); ccRecalc();
  };
  addCc(lists.my_unit, 100);
  const proj = h('select', null, opt('', px('noProject')), lists.projects.map((x) => opt(x.id, [x.code, x.name].filter(Boolean).join(' · ')))) as HTMLSelectElement;
  const id = crypto.randomUUID();
  const reason = h('textarea', { rows: 2, required: true }) as HTMLTextAreaElement;
  const need = h('input', { type: 'date', min: today() }) as HTMLInputElement;
  const site = h('select', null, opt('', '—'), sites.map((s) => opt(s.id, `${s.code} · ${s.name}`, s.id === home))) as HTMLSelectElement;
  const hint = h('input') as HTMLInputElement;
  const file = h('input', { type: 'file', accept: 'application/pdf,image/png,image/jpeg', multiple: true }) as HTMLInputElement;
  const box = h('div', { class: 'prl' });
  const totalEl = h('b', null, '0');
  const recalc = () => { let t = 0; box.querySelectorAll('.prline').forEach((x) => { const q = Number((x.querySelector('.q') as HTMLInputElement).value) || 0; const p = Number((x.querySelector('.p') as HTMLInputElement).value) || 0; t += q * p; }); totalEl.textContent = num(t); };
  const addLine = () => {
    const desc = h('input', { required: true, placeholder: px('description') }) as HTMLInputElement;
    const cat = h('select', null, cats.map((c) => opt(c.key, lang === 'th' ? c.th : c.en, c.key === 'other'))) as HTMLSelectElement;
    const stock = h('select', { hidden: true }, opt('', px('pickStock')), items.map((i) => opt(i.id, `${i.code} · ${lang === 'th' && i.name_th ? i.name_th : i.name}${i.variant ? ' (' + i.variant + ')' : ''}`))) as HTMLSelectElement;
    const asset = h('input', { type: 'checkbox' }) as HTMLInputElement;
    const assetL = h('label', { class: 'chk', hidden: true }, asset, ' ', px('isAsset'));
    const qty = h('input', { class: 'q', type: 'number', min: '0.01', step: '0.01', value: '1', required: true, inputmode: 'decimal' }) as HTMLInputElement;
    const unit = h('input', { value: 'pcs', size: 6 }) as HTMLInputElement;
    const price = h('input', { class: 'p', type: 'number', min: '0', step: '0.01', inputmode: 'decimal', placeholder: px('price') }) as HTMLInputElement;
    cat.addEventListener('change', () => { stock.hidden = cat.value !== 'stock'; assetL.hidden = !['it', 'facility'].includes(cat.value); asset.checked = !assetL.hidden; });
    stock.addEventListener('change', () => { const i = items.find((x) => x.id === stock.value); if (i) { if (!desc.value) desc.value = i.name; unit.value = i.unit; } });
    qty.addEventListener('input', recalc); price.addEventListener('input', recalc);
    const line = h('div', { class: 'prline' }, desc, h('div', { class: 'prrow' }, cat, stock), assetL,
      h('div', { class: 'prrow' }, field(px('qty'), qty), field(px('unit'), unit), field(px('price'), price),
        h('button', { type: 'button', class: 'btn sm ghost', onclick: () => { line.remove(); recalc(); } }, '×')));
    line.dataset.k = '1';
    (line as HTMLElement & { get?: () => unknown }).get = () => ({ description: desc.value, category: cat.value, stock_item_id: stock.value || null, is_asset: asset.checked,
      qty: Number(qty.value), unit: unit.value, est_price: Number(price.value) || 0 });
    box.appendChild(line);
  };
  addLine();
  const { close } = sheet(px('newReq'), [
    field(px('reason'), reason, { full: true }),
    h('div', { class: 'fg' }, field(px('neededBy'), need), field(px('deliverTo'), site), field(px('supplierHint'), hint, { full: true }), field(px('project'), proj, { full: true })),
    h('div', { class: 'dsec' }, px('costCenter')), ccBox,
    h('div', { class: 'row' }, h('button', { type: 'button', class: 'btn sm', onclick: () => addCc(null, Math.max(0, Math.round((100 - ccSum()) * 100) / 100)) }, px('addUnit')),
      h('span', { class: 'mut sm' }, px('sharesTotal') + ' '), ccTotal),
    h('div', { class: 'dsec' }, px('items')), box, h('button', { type: 'button', class: 'btn sm', onclick: addLine }, px('addItem')),
    h('div', { class: 'row' }, h('span', { class: 'mut' }, px('total') + ': '), totalEl),
    field(px('files'), file, { full: true }),
  ] as Node[], [h('button', { type: 'submit', class: 'btn p' }, px('send'))], async () => {
    const lines = [...box.querySelectorAll('.prline')].map((x) => (x as HTMLElement & { get: () => { category: string; stock_item_id: string | null } }).get());
    if (lines.some((l) => l.category === 'stock' && !l.stock_item_id)) { toast(px('pickStock'), 'err'); return; }
    const ccs = [...ccBox.children].map((x) => (x as HTMLElement & { get: () => { unit_id: string; pct: number } }).get());
    if (ccs.some((c) => !c.unit_id)) { toast(px('pickUnit'), 'err'); return; }
    if (Math.round(ccSum() * 100) !== 10000) { toast(px('must100'), 'err'); return; }
    const paths: string[] = [];
    for (const f of [...(file.files ?? [])].slice(0, 5)) {
      const path = `req/${id}/${crypto.randomUUID()}.${f.type === 'application/pdf' ? 'pdf' : f.type === 'image/png' ? 'png' : 'jpg'}`;
      const up = await sb.storage.from('pc-files').upload(path, f, { contentType: f.type, upsert: false });
      if (up.error) { toast(errText(up.error), 'err'); return; }
      paths.push(path);
    }
    try {
      await rpc('pc_requisition_submit', { p: { id, reason: reason.value, needed_by: need.value || null, site_id: site.value || null, supplier_hint: hint.value, files: paths, lines, cost_centers: ccs, project_id: proj.value || null } });
      close(); toast(px('sent')); done();
    } catch { /* shown */ }
  });
}

/** The requester confirms on the PR what has been handed to them. */
function handoverSheet(r: Req, lines: Line[], done: () => void) {
  const give = lines.filter((l) => Number(l.ready_qty) > Number(l.handed_qty));
  const note = h('textarea', { rows: 2 }) as HTMLTextAreaElement;
  const { close } = sheet(`${px('confirm')} · ${r.ref}`, [
    h('div', { class: 'mut sm' }, px('handoverHelp')),
    h('ul', { class: 'list' }, give.map((l) => h('li', null, h('div', { class: 'grow' }, l.description), h('b', null, `${num(Number(l.ready_qty) - Number(l.handed_qty))} ${l.unit}`)))),
    field(px('why'), note, { full: true }),
  ] as Node[], [h('button', { type: 'submit', class: 'btn p' }, px('confirm'))], async () => {
    try { await rpc('pc_handover_confirm', { p_req: r.id, p_note: note.value }); close(); toast(px('recorded')); done(); } catch { /* shown */ }
  });
}

/** Accounting, IT or GA record goods that arrived on one order. */
export function receiveSheet(o: Order, lines: OLine[], done: () => void, ensureMfa?: () => Promise<boolean>) {
  const on = h('input', { type: 'date', value: today(), max: today(), required: true }) as HTMLInputElement;
  const note = h('textarea', { rows: 2 }) as HTMLTextAreaElement;
  const qs = lines.map((l) => ({ l, inp: h('input', { type: 'number', min: '0', step: '0.01', max: String(Number(l.qty) - Number(l.received_qty)), value: String(Number(l.qty) - Number(l.received_qty)), inputmode: 'decimal' }) as HTMLInputElement }));
  const { close } = sheet(`${px('recordGr')} · ${o.ref ?? ''}`, [
    h('div', { class: 'mut sm' }, o.supplier_name ?? ''),
    ...qs.map(({ l, inp }) => field(`${l.description}${l.req_ref ? ` · ${l.req_ref}${l.requester_name ? ' ' + l.requester_name : ''}` : ''} (${num(l.received_qty)} ${px('received')} ${px('lineOf')} ${num(l.qty)} ${l.unit})`, inp, { full: true })),
    h('div', { class: 'fg' }, field(px('arrivedOn'), on), field(px('why'), note, { full: true })),
  ] as Node[], [h('button', { type: 'submit', class: 'btn p' }, px('recordGr'))], async () => {
    if (ensureMfa && !(await ensureMfa())) return;
    const p = qs.map(({ l, inp }) => ({ id: l.id, qty: Number(inp.value) || 0 })).filter((x) => x.qty > 0);
    if (!p.length) { toast(px('nothingArrived'), 'err'); return; }
    try { await rpc('pc_receive', { p_order: o.id, p_lines: p, p_on: on.value, p_note: note.value }); close(); toast(px('recorded')); done(); } catch { /* shown */ }
  });
}
