// Admin > Billing: what the company owes for its app licences (mock SaaS, no payment provider).
// The statement adds up every licence that is on in the period: base fee + seat fee x seats, by plan. Invoices are made from it,
// and "Mark paid" only records a reference.
import { sb, errText } from '../../packages/shared/supabase';
import { ensureMfa } from '../../packages/shared/auth';
import { h, toast, fmtDate } from '../../packages/shared/ui';
import { lang } from '../../packages/shared/i18n';
import { card, field, sheet } from '../../packages/shared/shell';
import { appName, lk } from './licences';

type Line = { app: string; plan: string; licence_key: string; seats: number; seats_set: boolean; base_fee: number; seat_fee: number; months: number; amount: number; from: string; to: string };
type Statement = { period_start: string; period_end: string; cycle: 'monthly' | 'yearly'; currency: string; lines: Line[]; subtotal: number; discount: number; vat_rate: number; vat: number; total: number; bill_to: string | null };
type Inv = Omit<Statement, 'lines'> & { id: string; no: string; status: 'unpaid' | 'paid' | 'void'; due_on: string; paid_on: string | null; paid_ref: string | null; void_reason: string | null;
  created_by_name: string | null; created_at: string; overdue?: boolean; lines?: Line[] };
type Price = { app: string; plan: string; base_fee: number; seat_fee: number };
type Settings = { currency: string; cycle: 'monthly' | 'yearly'; annual_discount: number; vat: number; bill_to: string | null };
type Billing = { settings: Settings; prices: Price[]; statement: Statement; invoice: Inv | null; invoices: Inv[] };

const T = {
  en: {
    title: 'Billing', help: 'A mock of what the company pays for its app licences. Nothing is charged: invoices are records, and marking one paid only saves the reference you give.',
    period: 'Billing period', thisPeriod: 'This period', unpaid: 'Unpaid', overdue: 'Overdue', apps: 'Apps billed', statement: 'Statement',
    app: 'App', plan: 'Plan', seats: 'Seats', seatsAuto: 'people with access', base: 'Base fee', perSeat: 'Per seat', months: 'Months', amount: 'Amount',
    subtotal: 'Subtotal', discount: 'Yearly discount', vat: 'VAT', total: 'Total', billTo: 'Bill to', noBillTo: 'Not set',
    makeInv: 'Make invoice', hasInv: 'Invoice {n} covers this period.', invoices: 'Invoices', noInv: 'No invoices yet.', no: 'Invoice', due: 'Due', status: 'Status',
    st_unpaid: 'Unpaid', st_paid: 'Paid', st_void: 'Voided', view: 'View', paid: 'Mark paid', ref: 'Payment reference', refHelp: 'For example a bank transfer reference.', paidOn: 'Paid on',
    void: 'Void', voidWhy: 'Why it is voided', voidHelp: 'A voided invoice stays on the list. You can then make a new one for the same period.',
    settings: 'Billing settings', prices: 'Price list', pricesHelp: 'Prices are per month. A yearly cycle bills 12 months at once, less the yearly discount. Trial is free unless you set a price.',
    edit: 'Edit', currency: 'Currency', cycle: 'Billing cycle', monthly: 'Monthly', yearly: 'Yearly', annual: 'Yearly discount (%)', vatRate: 'VAT (%)', billToHelp: 'Company name and address printed on invoices.',
    save: 'Save', saved: 'Saved.', made: 'Invoice made.', print: 'Print', prev: 'Earlier', next: 'Later', none: 'No licences are on in this period.',
    p_trial: 'Trial', p_standard: 'Standard', p_enterprise: 'Enterprise', madeBy: 'Made by', seatNote: 'Seats are the seats bought, or the people with access to the app when no seat limit is set.',
  },
  th: {
    title: 'การเรียกเก็บเงิน', help: 'จำลองค่าใช้จ่ายไลเซนส์แอปของบริษัท ไม่มีการตัดเงินจริง ใบแจ้งหนี้เป็นเพียงบันทึก และการทำเครื่องหมายว่าชำระแล้วจะบันทึกเฉพาะเลขอ้างอิงที่ระบุ',
    period: 'รอบการเรียกเก็บ', thisPeriod: 'รอบนี้', unpaid: 'ค้างชำระ', overdue: 'เกินกำหนด', apps: 'แอปที่เรียกเก็บ', statement: 'สรุปยอด',
    app: 'แอป', plan: 'แพ็กเกจ', seats: 'จำนวนผู้ใช้', seatsAuto: 'คนที่มีสิทธิ์', base: 'ค่าบริการพื้นฐาน', perSeat: 'ต่อผู้ใช้', months: 'เดือน', amount: 'จำนวนเงิน',
    subtotal: 'รวม', discount: 'ส่วนลดรายปี', vat: 'ภาษีมูลค่าเพิ่ม', total: 'ยอดสุทธิ', billTo: 'เรียกเก็บที่', noBillTo: 'ยังไม่ได้ระบุ',
    makeInv: 'สร้างใบแจ้งหนี้', hasInv: 'ใบแจ้งหนี้ {n} ครอบคลุมรอบนี้แล้ว', invoices: 'ใบแจ้งหนี้', noInv: 'ยังไม่มีใบแจ้งหนี้', no: 'ใบแจ้งหนี้', due: 'ครบกำหนด', status: 'สถานะ',
    st_unpaid: 'ค้างชำระ', st_paid: 'ชำระแล้ว', st_void: 'ยกเลิก', view: 'ดู', paid: 'บันทึกการชำระ', ref: 'เลขอ้างอิงการชำระ', refHelp: 'เช่น เลขอ้างอิงการโอนเงิน', paidOn: 'วันที่ชำระ',
    void: 'ยกเลิก', voidWhy: 'เหตุผลที่ยกเลิก', voidHelp: 'ใบแจ้งหนี้ที่ยกเลิกยังอยู่ในรายการ และสร้างใบใหม่สำหรับรอบเดียวกันได้',
    settings: 'ตั้งค่าการเรียกเก็บ', prices: 'ราคา', pricesHelp: 'ราคาเป็นรายเดือน รอบรายปีเรียกเก็บ 12 เดือนพร้อมกันหักส่วนลดรายปี แพ็กเกจทดลองใช้ไม่มีค่าใช้จ่ายเว้นแต่ตั้งราคา',
    edit: 'แก้ไข', currency: 'สกุลเงิน', cycle: 'รอบการเรียกเก็บ', monthly: 'รายเดือน', yearly: 'รายปี', annual: 'ส่วนลดรายปี (%)', vatRate: 'ภาษีมูลค่าเพิ่ม (%)', billToHelp: 'ชื่อและที่อยู่บริษัทที่แสดงในใบแจ้งหนี้',
    save: 'บันทึก', saved: 'บันทึกแล้ว', made: 'สร้างใบแจ้งหนี้แล้ว', print: 'พิมพ์', prev: 'ก่อนหน้า', next: 'ถัดไป', none: 'ไม่มีไลเซนส์ที่เปิดในรอบนี้',
    p_trial: 'ทดลองใช้', p_standard: 'มาตรฐาน', p_enterprise: 'องค์กร', madeBy: 'สร้างโดย', seatNote: 'จำนวนผู้ใช้คือจำนวนที่ซื้อ หรือจำนวนคนที่มีสิทธิ์ใช้แอปเมื่อไม่ได้กำหนดจำนวน',
  },
} as const;
type K = keyof typeof T.en;
const bx = (k: K) => T[lang][k];
const d = (iso: string | null) => (iso ? fmtDate(iso, lang) : '');
const opt = (v: string, label: string, sel = false) => h('option', { value: v, selected: sel || undefined }, label);
let day: string | null = null; // a day in the period being looked at (null: today)

export const billingTitle = () => bx('title');

export function billingView(root: HTMLElement, again: () => void): Node[] {
  const box = h('div', null, h('div', { class: 'empty' }, h('span', { class: 'spin sm', role: 'status', 'aria-label': '…' })));
  void sb.rpc('admin_billing', { p_day: day }).then(({ data, error }) => {
    if (error) { box.replaceChildren(h('div', { class: 'banner bad' }, errText(error))); return; }
    box.replaceChildren(...body(root, data as Billing, again));
  });
  return [h('div', { class: 'mut sm' }, bx('help')), box];
}

function body(root: HTMLElement, b: Billing, again: () => void): Node[] {
  const st = b.statement, cur = st.currency;
  const money = (n: number) => `${Number(n).toLocaleString(lang === 'th' ? 'th-TH' : 'en-GB', { minimumFractionDigits: 2, maximumFractionDigits: 2 })} ${cur}`;
  const open = b.invoices.filter((i) => i.status === 'unpaid');
  const shift = (dir: number) => {
    const s = new Date(st.period_start + 'T00:00:00Z');
    s.setUTCMonth(s.getUTCMonth() + dir * (st.cycle === 'yearly' ? 12 : 1));
    day = s.toISOString().slice(0, 10); again();
  };
  const totals = (x: Statement | Inv) => [
    h('tr', null, h('td', { colspan: 6, class: 'sm' }, bx('subtotal')), h('td', { class: 'mono' }, money(x.subtotal))),
    Number(x.discount) ? h('tr', null, h('td', { colspan: 6, class: 'sm' }, bx('discount')), h('td', { class: 'mono' }, '−' + money(x.discount))) : null,
    h('tr', null, h('td', { colspan: 6, class: 'sm' }, `${bx('vat')} ${Number(x.vat_rate)}%`), h('td', { class: 'mono' }, money(x.vat))),
    h('tr', null, h('td', { colspan: 6 }, h('b', null, bx('total'))), h('td', { class: 'mono' }, h('b', null, money(x.total)))),
  ];
  const linesTable = (x: Statement | Inv, ls: Line[]) => h('div', { class: 'tw' }, h('table', { class: 't' },
    h('thead', null, h('tr', null, ...(['app', 'plan', 'seats', 'base', 'perSeat', 'months', 'amount'] as K[]).map((k) => h('th', null, bx(k))))),
    h('tbody', null, ls.map((l) => h('tr', null,
      h('td', null, appName(l.app), h('div', { class: 'xs mut' }, l.licence_key)),
      h('td', null, lk('p_' + l.plan)),
      h('td', null, String(l.seats), l.seats_set ? null : h('div', { class: 'xs mut' }, bx('seatsAuto'))),
      h('td', { class: 'mono' }, money(l.base_fee)), h('td', { class: 'mono' }, money(l.seat_fee)), h('td', null, String(l.months)),
      h('td', { class: 'mono' }, money(l.amount)))), ...totals(x))));

  const periodLabel = `${d(st.period_start)} – ${d(st.period_end)}`;
  const inv = b.invoice;
  return [
    h('div', { class: 'kpis' },
      h('div', { class: 'kpi' }, h('div', { class: 'v' }, money(st.total)), h('div', { class: 'l' }, `${bx('thisPeriod')} · ${st.cycle === 'yearly' ? bx('yearly') : bx('monthly')}`)),
      h('div', { class: `kpi ${open.length ? 'amb' : ''}` }, h('div', { class: 'v' }, money(open.reduce((s, i) => s + Number(i.total), 0))), h('div', { class: 'l' }, `${bx('unpaid')} · ${open.length}`)),
      h('div', { class: `kpi ${open.some((i) => i.overdue) ? 'amb' : ''}` }, h('div', { class: 'v' }, String(open.filter((i) => i.overdue).length)), h('div', { class: 'l' }, bx('overdue'))),
      h('div', { class: 'kpi' }, h('div', { class: 'v' }, String(st.lines.length)), h('div', { class: 'l' }, bx('apps')))),
    card(`${bx('statement')} · ${periodLabel}`, [
      st.lines.length ? linesTable(st, st.lines) : h('div', { class: 'empty' }, bx('none')),
      h('div', { class: 'xs mut' }, `${bx('billTo')}: ${st.bill_to ?? bx('noBillTo')} · ${bx('seatNote')}`),
      ...(inv ? [h('div', { class: 'banner info' }, bx('hasInv').replace('{n}', inv.no))] : []),
    ], { acts: [
      h('button', { class: 'btn sm', onclick: () => shift(-1) }, '‹ ' + bx('prev')),
      h('button', { class: 'btn sm', onclick: () => shift(1) }, bx('next') + ' ›'),
      inv ? h('button', { class: 'btn sm', onclick: () => viewInvoice(root, inv.id, money, linesTable, again) }, bx('view'))
        : h('button', { class: 'btn sm p', disabled: !st.lines.length, onclick: async () => {
          if (!(await ensureMfa(root, again))) return;
          const { error } = await sb.rpc('admin_invoice_create', { p_day: st.period_start });
          if (error) { toast(errText(error), 'err'); return; }
          toast(bx('made')); again();
        } }, bx('makeInv')),
    ] }),
    card(bx('invoices'), b.invoices.length ? h('div', { class: 'tw' }, h('table', { class: 't' },
      h('thead', null, h('tr', null, h('th', null, bx('no')), h('th', null, bx('period')), h('th', null, bx('total')), h('th', null, bx('due')), h('th', null, bx('status')), h('th', null, ''))),
      h('tbody', null, b.invoices.map((i) => h('tr', null,
        h('td', null, h('b', null, i.no)), h('td', { class: 'sm' }, `${d(i.period_start)} – ${d(i.period_end)}`), h('td', { class: 'mono' }, money(i.total)),
        h('td', { class: 'sm' }, d(i.due_on)),
        h('td', null, h('span', { class: `pill ${i.status === 'paid' ? 'grn' : i.status === 'void' ? '' : i.overdue ? 'red' : 'amb'}` }, i.overdue ? bx('overdue') : bx(('st_' + i.status) as K)),
          i.paid_ref ? h('div', { class: 'xs mut' }, `${d(i.paid_on)} · ${i.paid_ref}`) : null, i.void_reason ? h('div', { class: 'xs mut' }, i.void_reason) : null),
        h('td', null, h('button', { class: 'btn sm', onclick: () => viewInvoice(root, i.id, money, linesTable, again) }, bx('view')))))))) : h('div', { class: 'empty' }, bx('noInv')), { flush: true }),
    card(bx('settings'), h('div', { class: 'sm' },
      `${bx('currency')}: ${b.settings.currency} · ${bx('cycle')}: ${b.settings.cycle === 'yearly' ? bx('yearly') : bx('monthly')} · ${bx('annual')}: ${Number(b.settings.annual_discount)} · ${bx('vatRate')}: ${Number(b.settings.vat)} · ${bx('billTo')}: ${b.settings.bill_to ?? bx('noBillTo')}`),
      { acts: [h('button', { class: 'btn sm', onclick: () => editSettings(root, b.settings, again) }, bx('edit'))] }),
    card(bx('prices'), [h('div', { class: 'xs mut' }, bx('pricesHelp')), pricesTable(b.prices, money)],
      { acts: [h('button', { class: 'btn sm', onclick: () => editPrices(root, b.prices, cur, again) }, bx('edit'))] }),
  ];
}

const PLANS = ['trial', 'standard', 'enterprise'];
function pricesTable(ps: Price[], money: (n: number) => string) {
  const apps = [...new Set(ps.map((p) => p.app))].sort((a, b) => appName(a).localeCompare(appName(b)));
  const get = (a: string, pl: string) => ps.find((p) => p.app === a && p.plan === pl);
  return h('div', { class: 'tw' }, h('table', { class: 't' },
    h('thead', null, h('tr', null, h('th', null, bx('app')), ...PLANS.map((pl) => h('th', null, lk('p_' + pl))))),
    h('tbody', null, apps.map((a) => h('tr', null, h('td', null, appName(a)), ...PLANS.map((pl) => {
      const p = get(a, pl);
      return h('td', { class: 'sm mono' }, p ? `${money(p.base_fee)} + ${money(p.seat_fee)}/${bx('perSeat').toLowerCase()}` : '');
    }))))));
}

function editPrices(root: HTMLElement, ps: Price[], cur: string, again: () => void) {
  const apps = [...new Set(ps.map((p) => p.app))].sort((a, b) => appName(a).localeCompare(appName(b)));
  const inputs: { p: Price; base: HTMLInputElement; seat: HTMLInputElement }[] = [];
  const num = (v: number) => h('input', { type: 'number', min: '0', step: '0.01', value: String(Number(v)), required: true }) as HTMLInputElement;
  const rows = apps.map((a) => h('tr', null, h('td', null, appName(a)), ...PLANS.map((pl) => {
    const p = ps.find((x) => x.app === a && x.plan === pl);
    if (!p) return h('td', null, '');
    const base = num(p.base_fee), seat = num(p.seat_fee);
    inputs.push({ p, base, seat });
    return h('td', null, h('div', { class: 'xs mut' }, bx('base')), base, h('div', { class: 'xs mut' }, bx('perSeat')), seat);
  })));
  const { close } = sheet(`${bx('prices')} (${cur} / ${bx('monthly').toLowerCase()})`, [h('div', { class: 'xs mut' }, bx('pricesHelp')),
    h('div', { class: 'tw' }, h('table', { class: 't' }, h('thead', null, h('tr', null, h('th', null, bx('app')), ...PLANS.map((pl) => h('th', null, lk('p_' + pl))))), h('tbody', null, rows)))],
    [h('button', { type: 'submit', class: 'btn p' }, bx('save'))], async () => {
      if (!(await ensureMfa(root, again))) return;
      const prices = inputs.filter((i) => Number(i.base.value) !== Number(i.p.base_fee) || Number(i.seat.value) !== Number(i.p.seat_fee))
        .map((i) => ({ app: i.p.app, plan: i.p.plan, base_fee: i.base.value, seat_fee: i.seat.value }));
      const { error } = await sb.rpc('admin_billing_save', { p: { prices } });
      if (error) { toast(errText(error), 'err'); return; }
      close(); toast(bx('saved')); again();
    });
}

function editSettings(root: HTMLElement, s: Settings, again: () => void) {
  const currency = h('input', { value: s.currency, maxlength: 3, required: true }) as HTMLInputElement;
  const cycle = h('select', null, opt('monthly', bx('monthly'), s.cycle === 'monthly'), opt('yearly', bx('yearly'), s.cycle === 'yearly')) as HTMLSelectElement;
  const annual = h('input', { type: 'number', min: '0', max: '100', step: '0.01', value: String(Number(s.annual_discount)) }) as HTMLInputElement;
  const vat = h('input', { type: 'number', min: '0', max: '100', step: '0.01', value: String(Number(s.vat)) }) as HTMLInputElement;
  const billTo = h('textarea', { rows: 3 }, s.bill_to ?? '') as HTMLTextAreaElement;
  const { close } = sheet(bx('settings'), [h('div', { class: 'fg' }, field(bx('currency'), currency), field(bx('cycle'), cycle), field(bx('annual'), annual), field(bx('vatRate'), vat),
    field(bx('billTo'), billTo, { full: true, help: bx('billToHelp') }))], [h('button', { type: 'submit', class: 'btn p' }, bx('save'))], async () => {
    if (!(await ensureMfa(root, again))) return;
    const { error } = await sb.rpc('admin_billing_save', { p: { settings: { currency: currency.value, cycle: cycle.value, annual_discount: annual.value, vat: vat.value, bill_to: billTo.value } } });
    if (error) { toast(errText(error), 'err'); return; }
    close(); toast(bx('saved')); day = null; again();
  });
}

async function viewInvoice(root: HTMLElement, id: string, money: (n: number) => string, linesTable: (x: Inv, ls: Line[]) => Node, again: () => void) {
  const { data, error } = await sb.rpc('admin_invoice', { p_id: id });
  if (error || !data) { toast(error ? errText(error) : '—', 'err'); return; }
  const i = data as Inv;
  const acts: Node[] = [];
  if (i.status === 'unpaid') acts.unshift(
    h('button', { type: 'button', class: 'btn p', onclick: () => { close(); markPaid(root, i, again); } }, bx('paid')),
    h('button', { type: 'button', class: 'btn d', onclick: () => { close(); voidInv(root, i, again); } }, bx('void')));
  const { close } = sheet(`${bx('no')} ${i.no}`, [
    h('div', { class: 'sm' }, `${bx('period')}: ${d(i.period_start)} – ${d(i.period_end)} · ${bx('due')}: ${d(i.due_on)} · ${bx('status')}: ${bx(('st_' + i.status) as K)}`),
    h('div', { class: 'sm' }, `${bx('billTo')}: ${i.bill_to ?? bx('noBillTo')}`),
    ...(i.paid_ref ? [h('div', { class: 'banner ok' }, `${bx('paidOn')} ${d(i.paid_on)} · ${bx('ref')}: ${i.paid_ref}`)] : []),
    ...(i.void_reason ? [h('div', { class: 'banner warn' }, `${bx('st_void')}: ${i.void_reason}`)] : []),
    linesTable(i, i.lines ?? []),
    h('div', { class: 'xs mut' }, `${bx('madeBy')} ${i.created_by_name ?? ''} · ${fmtDate(i.created_at, lang)}`),
  ], acts);
}

function markPaid(root: HTMLElement, i: Inv, again: () => void) {
  const ref = h('input', { required: true }) as HTMLInputElement;
  const on = h('input', { type: 'date', value: new Date(Date.now() + 7 * 3600e3).toISOString().slice(0, 10) }) as HTMLInputElement;
  const { close } = sheet(`${bx('paid')} · ${i.no}`, [h('div', { class: 'fg' }, field(bx('ref'), ref, { help: bx('refHelp') }), field(bx('paidOn'), on))],
    [h('button', { type: 'submit', class: 'btn p' }, bx('paid'))], async () => {
      if (!(await ensureMfa(root, again))) return;
      const { error } = await sb.rpc('admin_invoice_paid', { p_id: i.id, p_ref: ref.value, p_paid_on: on.value || null });
      if (error) { toast(errText(error), 'err'); return; }
      close(); toast(bx('saved')); again();
    });
}

function voidInv(root: HTMLElement, i: Inv, again: () => void) {
  const why = h('textarea', { rows: 2, required: true }) as HTMLTextAreaElement;
  const { close } = sheet(`${bx('void')} · ${i.no}`, [h('div', { class: 'banner warn' }, bx('voidHelp')), field(bx('voidWhy'), why, { full: true })],
    [h('button', { type: 'submit', class: 'btn d' }, bx('void'))], async () => {
      if (!(await ensureMfa(root, again))) return;
      const { error } = await sb.rpc('admin_invoice_void', { p_id: i.id, p_reason: why.value });
      if (error) { toast(errText(error), 'err'); return; }
      close(); toast(bx('saved')); again();
    });
}
