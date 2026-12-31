// Basic supplier list for apps that keep suppliers while the Suppliers app is off (owner rule):
// Procurement first, then Assets. Saves go through srm_supplier_basic_save, which checks the owner and the right again.
import { sb, errText, keptIn, type OwnerKey } from './supabase';
import { ensureMfa } from './auth';
import { h, mount, toast } from './ui';
import { lang } from './i18n';
import { card, field, sheet } from './shell';

export type BasicSupplier = { id: string; code: string; name: string; name_th: string | null; reg_no: string | null; address: string | null;
  email: string | null; phone: string | null; payment_terms: string | null; note: string | null; status: string | null };

/** owner = app that keeps suppliers now; app = this app; canEdit = this person holds this app's supplier right. */
export function suppliersBasicView(o: { owners: Record<OwnerKey, string>; app: 'procurement' | 'assets'; canEdit: boolean; root: HTMLElement }): Node {
  const th = lang === 'th';
  const box = h('div', null, h('div', { class: 'empty' }, h('span', { class: 'spin sm' })));
  const mine = o.owners.suppliers === o.app && o.canEdit;
  let q = '';
  const draw = async () => {
    const { data, error } = await sb.rpc('srm_supplier_list');
    if (error) { mount(box, h('div', { class: 'banner bad' }, errText(error))); return; }
    const all = (data ?? []) as BasicSupplier[];
    const ql = q.toLowerCase();
    const list = all.filter((s) => !ql || [s.code, s.name, s.name_th, s.email, s.reg_no].some((v) => v && v.toLowerCase().includes(ql)));
    const search = h('input', { type: 'search', value: q, placeholder: th ? 'ค้นหาผู้ขาย' : 'Search suppliers', oninput: (e: Event) => { q = (e.target as HTMLInputElement).value; void draw(); } });
    mount(box, o.owners.suppliers !== o.app ? h('div', { class: 'banner info' }, keptIn(o.owners.suppliers, lang)) : null,
      h('div', { class: 'filters' }, search),
      card(`${th ? 'ผู้ขาย' : 'Suppliers'} (${list.length})`, list.length ? h('ul', { class: 'list' }, list.map((s) => h('li', { class: mine ? 'r' : '', onclick: () => mine && edit(s) },
        h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, s.code), ' ', th && s.name_th ? s.name_th : s.name),
          h('div', { class: 'xs mut' }, [s.email, s.phone, s.payment_terms].filter(Boolean).join(' · '))))))
        : h('div', { class: 'empty' }, th ? 'ยังไม่มีผู้ขาย' : 'No suppliers yet.'),
      { flush: true, acts: mine ? [h('button', { class: 'btn sm p', onclick: () => edit() }, '+ ' + (th ? 'เพิ่มผู้ขาย' : 'Add supplier'))] : [] }));
    if (q) { search.focus(); (search as HTMLInputElement).setSelectionRange(q.length, q.length); }
  };
  function edit(s?: BasicSupplier) {
    const inp = (v: string | null | undefined, extra: Record<string, unknown> = {}) => h('input', { value: v ?? '', ...extra }) as HTMLInputElement;
    const f = { name: inp(s?.name, { required: true }), name_th: inp(s?.name_th), reg_no: inp(s?.reg_no), email: inp(s?.email, { type: 'email' }), phone: inp(s?.phone),
      payment_terms: inp(s?.payment_terms, { placeholder: th ? 'เช่น 30 วัน' : 'e.g. 30 days' }), address: h('textarea', { rows: 2 }, s?.address ?? '') as HTMLTextAreaElement,
      note: h('textarea', { rows: 2 }, s?.note ?? '') as HTMLTextAreaElement };
    const { close } = sheet(s ? `${th ? 'แก้ไข' : 'Edit'} · ${s.code}` : (th ? 'เพิ่มผู้ขาย' : 'Add supplier'), [h('div', { class: 'fg' },
      field(th ? 'ชื่อ' : 'Name', f.name), field(th ? 'ชื่อ (ไทย)' : 'Name (Thai)', f.name_th), field(th ? 'เลขประจำตัวผู้เสียภาษี' : 'Tax ID', f.reg_no),
      field(th ? 'เงื่อนไขการชำระเงิน' : 'Payment terms', f.payment_terms), field(th ? 'อีเมล' : 'Email', f.email), field(th ? 'โทรศัพท์' : 'Phone', f.phone),
      field(th ? 'ที่อยู่' : 'Address', f.address, { full: true }), field(th ? 'หมายเหตุ' : 'Note', f.note, { full: true }))],
    [h('button', { type: 'submit', class: 'btn p' }, th ? 'บันทึก' : 'Save')], async () => {
      if (!(await ensureMfa(o.root))) return;
      const p: Record<string, string> = { id: s?.id ?? '' };
      for (const [k, el] of Object.entries(f)) p[k] = el.value.trim();
      const { error } = await sb.rpc('srm_supplier_basic_save', { p });
      if (error) { toast(errText(error), 'err'); return; }
      close(); toast(th ? 'บันทึกแล้ว' : 'Saved'); void draw();
    });
  }
  void draw();
  return box;
}
