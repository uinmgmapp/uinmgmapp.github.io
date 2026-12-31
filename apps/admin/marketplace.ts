// Admin > Marketplace (2026-12-29 user "Build it this way"): every app, platform and portal the company can add.
// "Start free trial" turns an app on at once for 30 days (once per app). "Buy" sends a request; uinmgm turns the paid plan on in
// App Backend once payment is in. Prices come from App Backend's price list (Admin > App licences shows what is on).
import { sb, errText } from '../../packages/shared/supabase';
import { ensureMfa } from '../../packages/shared/auth';
import { h, toast, fmtDate, fmtDateTime } from '../../packages/shared/ui';
import { lang } from '../../packages/shared/i18n';
import { card, field, sheet } from '../../packages/shared/shell';
import { APPS, appName, lk, featuresOff, type PlanInfo } from './licences';

type Lic = { app: string; plan: string; ends_on: string | null; state: 'active' | 'ending' | 'expired' | 'future' | 'off' | 'none' };
type Price = { app: string; plan: string; base_fee: number; seat_fee: number };
type Req = { id: string; app: string; plan: string; seats: number | null; note: string | null; status: 'pending' | 'approved' | 'declined' | 'cancelled';
  requested_at: string; by: string | null; decided_at: string | null; decided_note: string | null };
type Info = { catalog: Lic[]; prices: Price[]; trials: Record<string, string>; requests: Req[]; trial_days: number };

const T = {
  en: {
    title: 'Marketplace', help: 'Add apps to your workplace. A free trial turns an app on straight away for 30 days, once per app. Buying sends a request to uinmgm, who turn the paid plan on once payment is in. Prices are per month, before 7% VAT.',
    core: 'Included', coreText: 'Workplace, Admin, the field app, the Employee portal, Report an incident and Profile are always on.',
    base: 'base', seat: 'per seat', on: 'On', trialOn: 'Free trial until', endsOn: 'until', expired: 'Expired', off: 'Not added', turnedOff: 'Turned off',
    trial: 'Start free trial', trialUsed: 'Free trial used', buy: 'Buy', waiting: 'Buy request waiting', cancel: 'Cancel request', soon: 'Coming soon',
    trialQ: 'Start a 30-day free trial of {a}? Staff with access see it straight away. It switches off by itself after 30 days unless you buy it.',
    trialDone: 'Free trial started.', buyT: 'Buy {a}', plan: 'Plan', seats: 'Seats', seatsHelp: 'How many people will use it. Leave empty if you aren\'t sure yet.',
    note: 'Note for uinmgm (optional)', estimate: 'Estimate per month', vat: 'plus 7% VAT', send: 'Send request', sent: 'Request sent. uinmgm will turn the plan on once payment is in.',
    cancelled: 'Request cancelled.', requests: 'Recent requests', none: 'No requests yet.', st_pending: 'Waiting', st_approved: 'Turned on', st_declined: 'Declined', st_cancelled: 'Cancelled',
    standard: 'Standard', enterprise: 'Enterprise', unlimited: 'not set',
    free: 'Use Free plan', freeLine: 'Free: up to {n} people', freeQ: 'Turn on {a} with the Free plan? Up to {n} people can use it, without: {f}. You can buy a paid plan later.', freeDone: 'Free plan turned on.',
  },
  th: {
    title: 'มาร์เก็ตเพลส', help: 'เพิ่มแอปให้ที่ทำงานของคุณ ทดลองใช้ฟรีจะเปิดแอปทันที 30 วัน ได้ครั้งเดียวต่อแอป การซื้อจะส่งคำขอถึง uinmgm ซึ่งจะเปิดแพ็กเกจเมื่อได้รับชำระเงิน ราคาเป็นรายเดือน ยังไม่รวม VAT 7%',
    core: 'รวมอยู่แล้ว', coreText: 'Workplace ผู้ดูแลระบบ แอปภาคสนาม พอร์ทัลพนักงาน แจ้งเหตุการณ์ และโปรไฟล์ เปิดใช้งานเสมอ',
    base: 'ค่าพื้นฐาน', seat: 'ต่อผู้ใช้', on: 'เปิดอยู่', trialOn: 'ทดลองใช้ฟรีถึง', endsOn: 'ถึง', expired: 'หมดอายุ', off: 'ยังไม่ได้เพิ่ม', turnedOff: 'ปิดอยู่',
    trial: 'ทดลองใช้ฟรี', trialUsed: 'ใช้สิทธิ์ทดลองแล้ว', buy: 'ซื้อ', waiting: 'คำขอซื้อรอดำเนินการ', cancel: 'ยกเลิกคำขอ', soon: 'เร็วๆ นี้',
    trialQ: 'เริ่มทดลองใช้ {a} ฟรี 30 วัน? ผู้ที่มีสิทธิ์จะเห็นทันที และจะปิดเองเมื่อครบ 30 วันถ้าไม่ได้ซื้อ',
    trialDone: 'เริ่มทดลองใช้แล้ว', buyT: 'ซื้อ {a}', plan: 'แพ็กเกจ', seats: 'จำนวนผู้ใช้', seatsHelp: 'จำนวนคนที่จะใช้ เว้นว่างได้ถ้ายังไม่แน่ใจ',
    note: 'หมายเหตุถึง uinmgm (ไม่บังคับ)', estimate: 'ประมาณการต่อเดือน', vat: 'บวก VAT 7%', send: 'ส่งคำขอ', sent: 'ส่งคำขอแล้ว uinmgm จะเปิดแพ็กเกจเมื่อได้รับชำระเงิน',
    cancelled: 'ยกเลิกคำขอแล้ว', requests: 'คำขอล่าสุด', none: 'ยังไม่มีคำขอ', st_pending: 'รอดำเนินการ', st_approved: 'เปิดแล้ว', st_declined: 'ปฏิเสธ', st_cancelled: 'ยกเลิก',
    standard: 'มาตรฐาน', enterprise: 'องค์กร', unlimited: 'ยังไม่ระบุ',
    free: 'ใช้แพ็กเกจฟรี', freeLine: 'ฟรี: ใช้ได้ไม่เกิน {n} คน', freeQ: 'เปิด {a} ด้วยแพ็กเกจฟรี? ใช้ได้ไม่เกิน {n} คน และไม่มี: {f} ซื้อแพ็กเกจแบบชำระเงินได้ภายหลัง', freeDone: 'เปิดแพ็กเกจฟรีแล้ว',
  },
} as const;
type K = keyof typeof T.en;
const mx = (k: K) => T[lang][k];
const SOON = ['counter', 'mailroom', 'delivery'];
const money = (n: number) => Number(n).toLocaleString(lang === 'th' ? 'th-TH' : 'en-US', { maximumFractionDigits: 2 });
const d = (iso: string | null) => (iso ? fmtDate(iso, lang) : '');

export const marketTitle = () => mx('title');

export function marketView(root: HTMLElement, again: () => void): Node[] {
  const box = h('div', null, h('div', { class: 'empty' }, h('span', { class: 'spin sm', role: 'status', 'aria-label': '…' })));
  void Promise.all([sb.rpc('mk_info'), sb.rpc('plan_features')]).then(([i, pf]) => {
    if (i.error) { box.replaceChildren(h('div', { class: 'banner bad' }, errText(i.error))); return; }
    const pi = (pf.data ?? { free_seats: 3, features: [] }) as PlanInfo;
    const info = i.data as Info; const lics = info.catalog;
    const priceOf = (app: string, plan: string) => info.prices.find((p) => p.app === app && p.plan === plan);
    const pending = (app: string) => info.requests.find((r) => r.app === app && r.status === 'pending');
    const order = [...lics].sort((a, b) => Number(SOON.includes(a.app)) - Number(SOON.includes(b.app)) || appName(a.app).localeCompare(appName(b.app)));
    const tile = (lc: Lic) => {
      const on = ['active', 'ending', 'future'].includes(lc.state);
      const req = pending(lc.app);
      const soon = SOON.includes(lc.app);
      const state = on ? h('span', { class: `pill ${lc.state === 'ending' ? 'amb' : 'grn'}` }, lc.plan === 'trial' ? `${mx('trialOn')} ${d(lc.ends_on)}` : `${mx('on')} · ${lk('p_' + lc.plan)}${lc.ends_on ? ` ${mx('endsOn')} ${d(lc.ends_on)}` : ''}`)
        : lc.state === 'expired' ? h('span', { class: 'pill red' }, mx('expired')) : soon ? h('span', { class: 'pill' }, mx('soon')) : h('span', { class: 'pill' }, lc.state === 'off' ? mx('turnedOff') : mx('off'));
      const prices = h('div', { class: 'mkprices' }, soon ? null : h('div', { class: 'sm' }, mx('freeLine').replace('{n}', String(pi.free_seats))), (['standard', 'enterprise'] as const).map((p) => {
        const pr = priceOf(lc.app, p);
        return pr ? h('div', null, h('b', null, mx(p)), ' ', h('span', { class: 'sm' }, `${money(pr.base_fee)} ${mx('base')} + ${money(pr.seat_fee)} ${mx('seat')}`)) : null;
      }));
      const acts: Node[] = [];
      if (!soon) {
        if (req) acts.push(h('span', { class: 'pill amb' }, mx('waiting')), h('button', { class: 'btn sm ghost', type: 'button', onclick: () => cancelReq(root, req, again) }, mx('cancel')));
        else {
          if (!on) acts.push(h('button', { class: 'btn sm', type: 'button', onclick: () => startFree(root, lc.app, pi, again) }, mx('free')));
          if (!on && !info.trials[lc.app]) acts.push(h('button', { class: 'btn sm', type: 'button', onclick: () => startTrial(root, lc.app, again) }, mx('trial')));
          if (!on && info.trials[lc.app]) acts.push(h('span', { class: 'xs mut' }, mx('trialUsed')));
          if (!on || lc.plan === 'trial' || lc.plan === 'free') acts.push(h('button', { class: 'btn sm p', type: 'button', onclick: () => buy(root, lc.app, priceOf, again) }, mx('buy')));
        }
      }
      return h('div', { class: 'mktile' + (soon ? ' soon' : '') },
        h('div', { class: 'mkhd' }, h('b', null, appName(lc.app)), state),
        h('div', { class: 'xs mut' }, (lang === 'th' ? APPS[lc.app]?.self.th : APPS[lc.app]?.self.en) ?? ''),
        prices, h('div', { class: 'row' }, acts));
    };
    const reqRows = info.requests.slice(0, 20);
    box.replaceChildren(
      h('div', { class: 'mkgrid' }, order.map(tile)),
      card(mx('requests'), reqRows.length ? h('div', { class: 'tw' }, h('table', { class: 't' }, h('tbody', null, reqRows.map((r) => h('tr', null,
        h('td', null, h('b', null, appName(r.app)), h('div', { class: 'xs mut' }, `${mx(r.plan as K)} · ${r.seats ?? mx('unlimited')} ${mx('seats').toLowerCase()}`)),
        h('td', { class: 'sm' }, fmtDateTime(r.requested_at, lang), r.by ? h('div', { class: 'xs mut' }, r.by) : null),
        h('td', null, h('span', { class: `pill ${r.status === 'approved' ? 'grn' : r.status === 'pending' ? 'amb' : ''}` }, mx(('st_' + r.status) as K)),
          r.decided_note ? h('div', { class: 'xs mut' }, r.decided_note) : null)))))) : h('div', { class: 'empty' }, mx('none')), { flush: true }));
  });
  return [h('div', { class: 'mut sm' }, mx('help')), card(mx('core'), h('div', { class: 'sm' }, mx('coreText'))), box];
}

function startTrial(root: HTMLElement, app: string, again: () => void) {
  const { close } = sheet(appName(app), [h('div', { class: 'banner' }, mx('trialQ').replace('{a}', appName(app)))],
    [h('button', { type: 'submit', class: 'btn p' }, mx('trial'))], async () => {
      if (!(await ensureMfa(root, again))) return;
      const { error } = await sb.rpc('mk_trial', { p_app: app });
      if (error) { toast(errText(error), 'err'); return; }
      close(); toast(mx('trialDone')); again();
    });
}

function startFree(root: HTMLElement, app: string, pi: PlanInfo, again: () => void) {
  const q = mx('freeQ').replace('{a}', appName(app)).replace('{n}', String(pi.free_seats)).replace('{f}', featuresOff(pi, app).join(', ') || '—');
  const { close } = sheet(appName(app), [h('div', { class: 'banner' }, q)], [h('button', { type: 'submit', class: 'btn p' }, mx('free'))], async () => {
    if (!(await ensureMfa(root, again))) return;
    const { error } = await sb.rpc('mk_free', { p_app: app });
    if (error) { toast(errText(error), 'err'); return; }
    close(); toast(mx('freeDone')); again();
  });
}

/** Buy from App licences > Manage plan: loads the prices first. */
export async function buyApp(root: HTMLElement, app: string, again: () => void) {
  const { data } = await sb.rpc('mk_info');
  const prices = ((data as Info | null)?.prices ?? []);
  buy(root, app, (a, p) => prices.find((x) => x.app === a && x.plan === p), again);
}

function buy(root: HTMLElement, app: string, priceOf: (a: string, p: string) => Price | undefined, again: () => void) {
  const plan = h('select', null, h('option', { value: 'standard' }, mx('standard')), h('option', { value: 'enterprise' }, mx('enterprise'))) as HTMLSelectElement;
  const seats = h('input', { type: 'number', min: '1', inputmode: 'numeric' }) as HTMLInputElement;
  const note = h('textarea', { rows: 2 }) as HTMLTextAreaElement;
  const est = h('div', { class: 'sm' });
  const calc = () => {
    const p = priceOf(app, plan.value);
    const n = Number(seats.value) || 0;
    est.textContent = p ? `${mx('estimate')}: ${money(p.base_fee + n * p.seat_fee)} THB (${mx('vat')})` : '';
  };
  plan.addEventListener('change', calc); seats.addEventListener('input', calc); calc();
  const { close } = sheet(mx('buyT').replace('{a}', appName(app)), [h('div', { class: 'fg' }, field(mx('plan'), plan), field(mx('seats'), seats, { help: mx('seatsHelp') }),
    field(mx('note'), note, { full: true })), est],
    [h('button', { type: 'submit', class: 'btn p' }, mx('send'))], async () => {
      if (!(await ensureMfa(root, again))) return;
      const { error } = await sb.rpc('mk_request', { p_app: app, p_plan: plan.value, p_seats: seats.value ? Number(seats.value) : null, p_note: note.value });
      if (error) { toast(errText(error), 'err'); return; }
      close(); toast(mx('sent')); again();
    });
}

function cancelReq(root: HTMLElement, r: Req, again: () => void) {
  void (async () => {
    if (!(await ensureMfa(root, again))) return;
    const { error } = await sb.rpc('mk_cancel', { p_id: r.id });
    if (error) { toast(errText(error), 'err'); return; }
    toast(mx('cancelled')); again();
  })();
}
