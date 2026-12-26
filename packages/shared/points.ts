// Points: what a person earns from confirmed work (training, checked jobs, patrols, documents read, thanks from a supervisor)
// and the rewards HR offers for them. Used by the field app (Self > Points, coin on Today) and the Employee portal (#points).
// Each person sees only their own points. No leaderboard.
import { sb, errText } from './supabase';
import { card, field, sheet } from './shell';
import { icon } from './icons';
import { h, toast, fmtDate } from './ui';
import { t, lang } from './i18n';

export type PtsMe = {
  on: boolean; balance: number; expiring: number; expiry_months: number;
  rules: Record<string, number>;
  history: { id: string; kind: string; delta: number; source: string; note: string | null; at: string; expires_on: string | null; by: string | null }[];
  rewards: { id: string; name: string; name_th: string | null; description: string | null; kind: 'item' | 'leave'; points: number; leave_type: string | null; leave_days: number | null; left: number | null }[];
  requests: { id: string; reward_name: string; points: number; status: string; at: string; decision_note: string | null }[];
  recognise?: { left: number; max: number; team: { id: string; name: string }[] } | null;
};

const SOURCES = ['training', 'licence', 'job', 'patrol', 'doc_read'] as const;
const srcLabel = (s: string) => t(`ptSrc_${s}` as never) || s;
const stTone: Record<string, string> = { pending: 'amb', approved: 'grn', rejected: 'red', cancelled: '' };

let last: { at: number; p: PtsMe } | null = null;
/** My points. Kept for a minute so Today does not ask again on every redraw; the Points page always asks fresh. */
export async function loadPoints(fresh = false): Promise<PtsMe | null> {
  if (!fresh && last && Date.now() - last.at < 60_000) return last.p;
  const { data, error } = await sb.rpc('pts_me');
  if (error || !data) return last?.p ?? null;
  last = { at: Date.now(), p: data as PtsMe };
  return last.p;
}

/** The coin with the balance, for Today (field app) and Home (Workplace). Empty when points are off. */
export function coinBadge(p: PtsMe | null, open: (() => void) | string): HTMLElement | null {
  if (!p || !p.on) return null;
  const kids = [icon('coin'), h('span', { class: 'n' }, p.balance.toLocaleString())];
  return typeof open === 'string'
    ? h('a', { class: 'coinbtn', href: open, 'aria-label': `${t('ptTitle')}: ${p.balance}` }, ...kids)
    : h('button', { class: 'coinbtn', type: 'button', onclick: open, 'aria-label': `${t('ptTitle')}: ${p.balance}` }, ...kids);
}

/** The whole Points page: balance, rewards, my requests, thanking my team, history. */
export async function pointsView(again: () => void): Promise<Node[]> {
  const p = await loadPoints(true);
  if (!p) return [h('div', { class: 'banner bad' }, t('ptLoadFail'))];
  if (!p.on) return [h('div', { class: 'banner info' }, t('ptOff'))];

  const bal = card(null, h('div', { class: 'ptsbal' },
    h('div', { class: 'ptscoin' }, icon('coin')),
    h('div', { class: 'grow' },
      h('div', { class: 'v' }, p.balance.toLocaleString()), h('div', { class: 'l' }, t('ptBalance')),
      p.expiring > 0 ? h('div', { class: 's amb' }, `${p.expiring} ${t('ptExpiringSoon')}`) : null)));

  const how = card(t('ptHow'), [
    h('ul', { class: 'list ptsrules' }, SOURCES.filter((s) => (p.rules?.[s] ?? 0) > 0).map((s) =>
      h('li', null, h('div', { class: 'grow' }, srcLabel(s)), h('span', { class: 'pill acc' }, `+${p.rules[s]}`))),
      p.recognise !== undefined ? h('li', null, h('div', { class: 'grow' }, srcLabel('recognition')), h('span', { class: 'pill' }, '+')) : null),
    h('div', { class: 'xs mut ptsnote' }, t('ptExpiryNote').replace('{m}', String(p.expiry_months ?? 12))),
  ], { flush: true });

  const redeem = (r: PtsMe['rewards'][number]) => {
    const note = h('textarea', { rows: 2, maxlength: 300 }) as HTMLTextAreaElement;
    const go = h('button', { type: 'submit', class: 'btn p' }, t('ptGet'));
    const what = r.kind === 'leave' ? `${r.leave_days} ${t('ptDayLeave')}` : (r.description ?? '');
    const s = sheet(t('ptAskReward'), [
      h('div', { class: 'ptsask' }, h('div', { class: 'b' }, lang === 'th' && r.name_th ? r.name_th : r.name), what ? h('div', { class: 'sm mut' }, what) : null,
        h('div', { class: 'sm' }, `${r.points} ${t('ptPts')} · ${t('ptAfter')} ${p.balance - r.points}`)),
      field(t('ptAskNote'), note, { full: true }),
      h('div', { class: 'xs mut' }, t('ptHeldNote')),
    ], [go], async () => {
      go.disabled = true;
      const { error } = await sb.rpc('pts_redeem', { p_reward: r.id, p_note: note.value });
      go.disabled = false;
      if (error) { toast(errText(error), 'err'); return; }
      s.close(); toast(t('ptRequested')); again();
    });
  };

  const rewards = card(t('ptRewards'), p.rewards.length ? h('div', { class: 'rwgrid' }, p.rewards.map((r) => {
    const out = r.left !== null && r.left <= 0, short = p.balance < r.points;
    return h('div', { class: `rw${out || short ? ' dim' : ''}` },
      h('div', { class: 'rwi' }, icon(r.kind === 'leave' ? 'calendar' : 'gift')),
      h('div', { class: 'rwn' }, lang === 'th' && r.name_th ? r.name_th : r.name),
      h('div', { class: 'xs mut' }, r.kind === 'leave' ? `${r.leave_days} ${t('ptDayLeave')}` : (r.description ?? '')),
      h('div', { class: 'rwp' }, icon('coin'), String(r.points)),
      r.left !== null ? h('div', { class: 'xs mut' }, out ? t('ptRunOut') : `${r.left} ${t('ptLeft')}`) : null,
      h('button', { class: 'btn sm p', disabled: out || short || undefined, onclick: () => redeem(r) }, short && !out ? t('ptNotEnough') : t('ptGet')));
  })) : h('div', { class: 'empty' }, t('ptNoRewards')));

  const cancel = async (id: string) => {
    if (!confirm(t('ptCancelAsk'))) return;
    const { error } = await sb.rpc('pts_cancel', { p_id: id });
    if (error) { toast(errText(error), 'err'); return; }
    toast(t('ptCancelled')); again();
  };
  const reqs = p.requests.length ? card(t('ptRequests'), h('ul', { class: 'list' }, p.requests.map((x) => h('li', null,
    h('div', { class: 'grow' }, h('div', null, x.reward_name), h('div', { class: 'xs mut' }, `${fmtDate(x.at, lang)} · ${x.points} ${t('ptPts')}`),
      x.decision_note ? h('div', { class: 'xs mut' }, x.decision_note) : null),
    h('span', { class: `pill ${stTone[x.status] ?? ''}` }, t(`ptSt_${x.status}` as never)),
    x.status === 'pending' ? h('button', { class: 'btn sm ghost', onclick: () => cancel(x.id) }, t('ptCancel')) : null))), { flush: true }) : null;

  const thank = () => {
    const rc = p.recognise!;
    const who = h('select', { required: true }, h('option', { value: '' }, '—'), ...rc.team.map((m) => h('option', { value: m.id }, m.name))) as HTMLSelectElement;
    const n = h('input', { type: 'number', min: 1, max: Math.min(rc.max, rc.left), value: Math.min(10, rc.max, rc.left), required: true }) as HTMLInputElement;
    const why = h('textarea', { rows: 2, maxlength: 300, required: true }) as HTMLTextAreaElement;
    const go = h('button', { type: 'submit', class: 'btn p' }, t('ptSend'));
    const s = sheet(t('ptThank'), [field(t('ptPerson'), who), field(t('ptPts'), n), field(t('ptReason'), why, { full: true }),
      h('div', { class: 'xs mut' }, `${rc.left} ${t('ptThankSub')}`)], [go], async () => {
      go.disabled = true;
      const { error } = await sb.rpc('pts_recognise', { p_emp: who.value, p_points: Number(n.value), p_reason: why.value });
      go.disabled = false;
      if (error) { toast(errText(error), 'err'); return; }
      s.close(); toast(t('ptThanked')); again();
    });
  };
  const rec = p.recognise ? card(t('ptThank'), h('div', { class: 'row ptsthank' },
    h('div', { class: 'grow sm' }, `${p.recognise.left} ${t('ptThankSub')}`),
    h('button', { class: 'btn sm', disabled: p.recognise.left < 1 || !p.recognise.team.length || undefined, onclick: thank }, icon('star'), ' ', t('ptSend')))) : null;

  const hist = card(t('ptHistory'), p.history.length ? h('ul', { class: 'list' }, p.history.map((x) => h('li', null,
    h('div', { class: 'grow' }, h('div', { class: 'sm' }, srcLabel(x.source)),
      h('div', { class: 'xs mut' }, [x.note, x.source === 'recognition' && x.by ? x.by : null, fmtDate(x.at, lang),
        x.delta > 0 && x.expires_on ? `${t('ptExpires')} ${fmtDate(x.expires_on, lang)}` : null].filter(Boolean).join(' · '))),
    h('span', { class: `ptsd ${x.delta > 0 ? 'up' : 'down'}` }, `${x.delta > 0 ? '+' : ''}${x.delta}`)))) : h('div', { class: 'empty' }, t('ptNoHistory')), { flush: true });

  return [bal, rewards, reqs, rec, how, hist].filter(Boolean) as Node[];
}
