// Workplace > More > Help and support: send a ticket to uinmgm and follow the replies.
import { sb, errText } from '../../packages/shared/supabase';
import { h, toast, fmtDateTime } from '../../packages/shared/ui';
import { lang } from '../../packages/shared/i18n';
import { card, sheet, field } from '../../packages/shared/shell';

const T = {
  en: {
    title: 'Help and support', intro: 'Something not working, or a question about the workplace? Send a ticket to uinmgm. Replies show here.',
    send: 'Send a ticket', none: 'No tickets yet.', subject: 'Title', subjectPh: 'For example: Floor plan page stays blank', what: 'What happened',
    whatPh: 'What you did, what you expected, and what you saw instead.', kind: 'Type', app: 'Where', urgency: 'How urgent',
    k_problem: 'Something isn\'t working', k_question: 'A question', k_request: 'A request',
    u_low: 'Low', u_normal: 'Normal', u_high: 'High, my work is held up', u_urgent: 'Urgent, nobody can work',
    s_open: 'Sent', s_in_progress: 'uinmgm is working on it', s_waiting: 'uinmgm replied', s_resolved: 'Resolved', s_closed: 'Closed',
    reply: 'Reply', replyPh: 'Add to this ticket', sent: 'Ticket sent', replied: 'Reply sent', you: 'You', support: 'uinmgm support', newReply: 'New reply',
    closed: 'This ticket is closed. Send a new ticket if you need more help.', from: 'From', sendBtn: 'Send', other: 'Other',
  },
  th: {
    title: 'ความช่วยเหลือ', intro: 'ระบบใช้งานไม่ได้ หรือมีคำถามเกี่ยวกับ Workplace? ส่งทิกเก็ตถึง uinmgm แล้วดูคำตอบได้ที่นี่',
    send: 'ส่งทิกเก็ต', none: 'ยังไม่มีทิกเก็ต', subject: 'หัวข้อ', subjectPh: 'เช่น หน้าแผนผังชั้นไม่แสดงผล', what: 'เกิดอะไรขึ้น',
    whatPh: 'คุณทำอะไร คาดว่าจะเห็นอะไร และเห็นอะไรแทน', kind: 'ประเภท', app: 'ที่ไหน', urgency: 'ความเร่งด่วน',
    k_problem: 'มีบางอย่างใช้งานไม่ได้', k_question: 'คำถาม', k_request: 'คำขอ',
    u_low: 'ต่ำ', u_normal: 'ปกติ', u_high: 'สูง งานของฉันติดอยู่', u_urgent: 'ด่วนมาก ไม่มีใครทำงานได้',
    s_open: 'ส่งแล้ว', s_in_progress: 'uinmgm กำลังดำเนินการ', s_waiting: 'uinmgm ตอบแล้ว', s_resolved: 'แก้ไขแล้ว', s_closed: 'ปิดแล้ว',
    reply: 'ตอบกลับ', replyPh: 'เพิ่มข้อความในทิกเก็ตนี้', sent: 'ส่งทิกเก็ตแล้ว', replied: 'ส่งคำตอบแล้ว', you: 'คุณ', support: 'ทีมงาน uinmgm', newReply: 'มีคำตอบใหม่',
    closed: 'ทิกเก็ตนี้ปิดแล้ว ส่งทิกเก็ตใหม่ได้หากต้องการความช่วยเหลือเพิ่ม', from: 'จาก', sendBtn: 'ส่ง', other: 'อื่น ๆ',
  },
};
type K = keyof typeof T.en;
const x = (k: K) => (lang === 'th' ? T.th : T.en)[k];
const PILL: Record<string, string> = { open: 'amb', in_progress: 'blu', waiting: 'grn', resolved: 'grn', closed: '' };
const APPS = ['Workplace', 'Admin', 'Field app', 'HR', 'Employee', 'Assets', 'IT', 'Facility', 'Business Development', 'Training', 'Project Management', 'Procurement', 'Suppliers', 'Document Center', 'eGRC'];

type Msg = { from_staff: boolean; author: string | null; body: string; at: string };
type Ticket = { id: string; no: string; subject: string; kind: string; urgency: string; status: string; app: string | null; raised_by_name: string | null;
  updated_at: string; created_at: string; unread: boolean; mine: boolean; messages: Msg[] };

export async function supportCard(onChange: () => void): Promise<Node> {
  const { data, error } = await sb.rpc('my_tickets');
  const list = (error ? [] : (data ?? [])) as Ticket[];
  return card(x('title'), [
    h('p', { class: 'sm mut' }, x('intro')),
    list.length ? h('ul', { class: 'list' }, list.slice(0, 20).map((tk) => h('li', { class: 'clk', onclick: () => ticketSheet(tk, onChange) },
      h('div', { class: 'grow' }, h('div', null, tk.subject, ' ', tk.unread ? h('span', { class: 'pill grn' }, x('newReply')) : ''),
        h('div', { class: 'xs mut' }, `${tk.no} · ${fmtDateTime(tk.updated_at, lang)}${tk.mine ? '' : ` · ${x('from')} ${tk.raised_by_name ?? ''}`}`)),
      h('span', { class: 'pill ' + (PILL[tk.status] ?? '') }, x(('s_' + tk.status) as K))))) : h('div', { class: 'mut sm' }, error ? errText(error) : x('none')),
    h('div', { class: 'row' }, h('button', { class: 'btn p sm', onclick: () => newTicket(onChange) }, x('send'))),
  ]);
}

function newTicket(onChange: () => void) {
  const subject = h('input', { placeholder: x('subjectPh'), maxlength: 200, required: true }) as HTMLInputElement;
  const body = h('textarea', { rows: 5, placeholder: x('whatPh'), required: true }) as HTMLTextAreaElement;
  const kind = h('select', null, ['problem', 'question', 'request'].map((k) => h('option', { value: k }, x(('k_' + k) as K)))) as HTMLSelectElement;
  const urgency = h('select', null, ['low', 'normal', 'high', 'urgent'].map((k) => h('option', { value: k, selected: k === 'normal' || undefined }, x(('u_' + k) as K)))) as HTMLSelectElement;
  const app = h('select', null, h('option', { value: '' }, x('other')), APPS.map((a) => h('option', { value: a }, a))) as HTMLSelectElement;
  const d = sheet(x('send'), [field(x('subject'), subject), field(x('what'), body), field(x('kind'), kind), field(x('app'), app), field(x('urgency'), urgency)],
    [h('button', { type: 'submit', class: 'btn p' }, x('sendBtn'))], async () => {
      const { data, error } = await sb.rpc('ticket_submit', { p_subject: subject.value, p_body: body.value, p_kind: kind.value, p_urgency: urgency.value, p_app: app.value });
      if (error) { toast(errText(error), 'err'); return; }
      d.close();
      toast(`${x('sent')} (${(data as { no: string }).no})`);
      onChange();
    });
  subject.focus();
}

function ticketSheet(tk: Ticket, onChange: () => void) {
  if (tk.unread && tk.mine) void sb.rpc('ticket_seen', { p_ticket: tk.id });
  const reply = h('textarea', { rows: 3, placeholder: x('replyPh') }) as HTMLTextAreaElement;
  const thread = h('div', { class: 'tthread' }, tk.messages.map((m) => h('div', { class: 'tmsg' + (m.from_staff ? '' : ' us') },
    h('div', { class: 'xs mut' }, `${m.from_staff ? x('support') : (tk.mine ? x('you') : (m.author ?? ''))} · ${fmtDateTime(m.at, lang)}`),
    h('div', { class: 'tbody' }, m.body))));
  const closed = tk.status === 'closed';
  const d = sheet(`${tk.no} ${tk.subject}`, [
    h('div', { class: 'row' }, h('span', { class: 'pill ' + (PILL[tk.status] ?? '') }, x(('s_' + tk.status) as K)), tk.app ? h('span', { class: 'xs mut' }, tk.app) : ''),
    thread,
    closed ? h('p', { class: 'sm mut' }, x('closed')) : field(x('reply'), reply),
  ], closed ? [] : [h('button', { type: 'submit', class: 'btn p' }, x('sendBtn'))], async () => {
    if (closed) return;
    const { error } = await sb.rpc('ticket_reply', { p_ticket: tk.id, p_body: reply.value });
    if (error) { toast(errText(error), 'err'); return; }
    d.close(); toast(x('replied')); onChange();
  });
  thread.scrollTop = thread.scrollHeight;
  if (tk.unread) onChange();
}
