// Alerts and notifications behind the bell in the top bar, on every Workplace page and platform.
// Each line counts something waiting for the signed-in person, only for apps the company has turned on.
import { sb, whoami, type Whoami } from './supabase';
import { lang } from './i18n';

const T = {
  en: {
    title: 'Alerts and notifications', none: 'Nothing waiting.', open: 'Open',
    handover: 'Assets handed to you to accept', jobs: 'Jobs due today or late', leave: 'Team leave waiting for you',
    pcDecide: 'Purchase requests waiting for you', pcReady: 'Purchases ready for you to confirm', docDecide: 'Documents to check or approve',
    docRead: 'Documents to read and confirm', ticket: 'New replies from uinmgm support',
  },
  th: {
    title: 'การแจ้งเตือน', none: 'ไม่มีรายการรอ', open: 'เปิด',
    handover: 'ทรัพย์สินที่ส่งมอบให้คุณรอรับ', jobs: 'งานที่ครบกำหนดวันนี้หรือเลยกำหนด', leave: 'ใบลาของทีมที่รอคุณ',
    pcDecide: 'ใบขอซื้อที่รอคุณ', pcReady: 'ของที่ขอซื้อรอคุณยืนยันรับ', docDecide: 'เอกสารรอตรวจหรืออนุมัติ',
    docRead: 'เอกสารรออ่านและยืนยัน', ticket: 'คำตอบใหม่จากทีมงาน uinmgm',
  },
};
type K = keyof typeof T.en;
export const nx = (k: K) => (lang === 'th' ? T.th : T.en)[k];
export type Notice = { key: K; n: number; href: string };

let mePromise: Promise<Whoami> | null = null;
const on = (me: Whoami, key: string) => !me.apps || me.apps.includes(key);

export async function loadNotices(): Promise<Notice[]> {
  mePromise ??= whoami();
  const me = await mePromise;
  const id = me.employee?.id;
  if (!id) return [];
  const today = new Date(Date.now() + 7 * 3600e3).toISOString().slice(0, 10);
  const count = (r: { count?: number | null } | null) => r?.count ?? 0;
  const head = { count: 'exact' as const, head: true };
  const [ho, jobs, leave, pcD, pcR, dc, tk] = await Promise.all([
    on(me, 'assets') ? sb.from('asset_handovers').select('id', head).eq('to_id', id).eq('status', 'pending') : null,
    on(me, 'facility') || on(me, 'it') ? sb.from('work_orders').select('id', head).eq('assignee_id', id).in('status', ['open', 'in_progress', 'on_hold']).lte('due_on', today) : null,
    on(me, 'hr') ? sb.from('leave_requests').select('id', head).eq('status', 'pending').neq('employee_id', id) : null,
    on(me, 'procurement') ? sb.from('pc_requisitions').select('id', head).eq('can_decide', true).neq('employee_id', id) : null,
    on(me, 'procurement') ? sb.from('pc_requisitions').select('id', head).eq('employee_id', id).gt('handover_n', 0) : null,
    on(me, 'documents') ? sb.rpc('dc_me') : null,
    sb.rpc('my_tickets'),
  ].map((p) => (p ? Promise.resolve(p).then((r) => r, () => null) : Promise.resolve(null))));
  const d = ((dc as { data?: Record<string, number> } | null)?.data ?? null);
  const tickets = (((tk as { data?: { unread: boolean; mine: boolean }[] } | null)?.data) ?? []).filter((x) => x.unread && x.mine).length;
  const list: Notice[] = [
    { key: 'handover', n: count(ho as never), href: '/selfservice/#myassets' },
    { key: 'jobs', n: count(jobs as never), href: '/#work' },
    { key: 'leave', n: count(leave as never), href: '/#team' },
    { key: 'pcDecide', n: count(pcD as never), href: '/#team' },
    { key: 'pcReady', n: count(pcR as never), href: '/selfservice/#purchase' },
    { key: 'docDecide', n: d ? Number(d.to_check) + Number(d.to_approve) : 0, href: '/documents/#approvals' },
    { key: 'docRead', n: d ? Number(d.to_ack) : 0, href: '/selfservice/#docs' },
    { key: 'ticket', n: tickets, href: '/#more/info' },
  ];
  return list.filter((x) => x.n > 0);
}
