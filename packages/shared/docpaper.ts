// A design-based document (a Form built in Document Center) drawn read-only, for places outside Document Center such as the field app.
import './docpaper.css';
import { h, fmtDate } from './ui';
import { lang } from './i18n';
import { sb } from './supabase';

type Field = { key: string; label: string; label_th?: string; type: string; options?: string[]; columns?: { key: string; label: string }[] };
type Layout = { style?: string | null; cover?: boolean; toc?: boolean; history?: boolean } | null;
type Info = Record<string, string | null> & { history?: { version: string; date: string; note: string }[] };
export type DesignData = { fields: Field[]; layout: Layout; style: { header: string[]; footer: string[] } | null; company: string | null; company_th: string | null; logo_path: string | null; info: Info | null };

const T = {
  en: { yes: 'Yes', no: 'No', page: 'Page number', ctl: 'Document control', title: 'Title', type: 'Type', cls: 'Classification', owner: 'Owner', first: 'Original issue date',
    prev: 'Previous review date', eff: 'Current review date', next: 'Next review date', no_: 'Document number', ver: 'Version', namePos: 'Name and position', sign: 'Signature', date: 'Date',
    author: 'Prepared by', reviewer: 'Reviewed by', approver: 'Approved by', contents: 'Contents', hist: 'Change history', rev: 'Revision', revNote: 'Description',
    noHist: 'No issued versions yet.', nameDate: 'Name and date' },
  th: { yes: 'ใช่', no: 'ไม่ใช่', page: 'เลขหน้า', ctl: 'ควบคุมเอกสาร', title: 'ชื่อเอกสาร', type: 'ประเภทเอกสาร', cls: 'ระดับเอกสาร', owner: 'เจ้าของเอกสาร', first: 'จัดทำครั้งแรก',
    prev: 'ทบทวนครั้งก่อน', eff: 'ทบทวนครั้งปัจจุบัน', next: 'ทบทวนครั้งต่อไป', no_: 'เลขที่เอกสาร', ver: 'เวอร์ชัน', namePos: 'ชื่อ-ตำแหน่ง', sign: 'ลงชื่อ', date: 'วันที่',
    author: 'ผู้จัดทำ', reviewer: 'ผู้ทบทวน', approver: 'ผู้อนุมัติ', contents: 'สารบัญ', hist: 'ประวัติการแก้ไข', rev: 'การแก้ไข', revNote: 'รายละเอียด',
    noHist: 'ยังไม่มีเวอร์ชันที่ประกาศใช้', nameDate: 'ชื่อและวันที่' },
};

export async function loadDesign(docId: string): Promise<{ data: DesignData; logo: string }> {
  const { data, error } = await sb.rpc('dc_design_view', { p_doc: docId });
  if (error) throw error;
  if (!data) throw new Error(lang === 'th' ? 'ไม่พบเอกสารนี้' : 'This document is not available to you.');
  const x = data as DesignData;
  let logo = '';
  if (x.logo_path) { const r = await sb.storage.from('dc-files').createSignedUrl(x.logo_path, 3600); logo = r.data?.signedUrl ?? ''; }
  return { data: x, logo };
}

/** The blank page: company, title, document number and version, then every block, as Document Center prints it. */
export function designPaper(x: DesignData, logo: string): HTMLElement {
  const tt = T[lang === 'th' ? 'th' : 'en'];
  const info = x.info ?? {};
  const lbl = (f: { label: string; label_th?: string }) => (lang === 'th' && f.label_th ? f.label_th : f.label);
  const d = (iso: string | null | undefined) => (iso ? fmtDate(iso.slice(0, 10), lang) : '');
  const ttl = lang === 'th' && info.title_th ? info.title_th : info.title ?? '';
  const co = (lang === 'th' && x.company_th ? x.company_th : x.company) ?? '';
  const L = x.layout ?? {};
  const hdr = x.style?.header ?? ['company', 'title'], ftr = x.style?.footer ?? ['no', 'version'];
  const val = (f: Field): Node | string => {
    switch (f.type) {
      case 'table': return h('table', { class: 'ptab' }, h('thead', null, h('tr', null, (f.columns ?? []).map((c) => h('th', null, c.label)))),
        h('tbody', null, [0, 1, 2].map(() => h('tr', null, (f.columns ?? []).map(() => h('td', null, ' '))))));
      case 'choice': case 'checks': return (f.options ?? []).map((o) => '☐ ' + o).join('   ');
      case 'yesno': return `☐ ${tt.yes}   ☐ ${tt.no}`;
      case 'rating': return [1, 2, 3, 4, 5].map((n) => `☐ ${n}`).join('   ');
      default: return ' ';
    }
  };
  let n = 0;
  const header = h('div', { class: 'phd' },
    h('div', { class: 'pco' }, hdr.includes('logo') && logo ? h('img', { class: 'plogo', src: logo, alt: '' }) : null, hdr.includes('company') ? h('span', null, co) : null),
    h('div', { class: 'pttl' }, hdr.includes('title') ? h('div', null, ttl) : null, !x.style ? h('div', null, `${info.no ?? ''}${info.version ? ' · v' + info.version : ''}`) : null));
  const footer = ftr.length ? h('div', { class: 'pft' }, ftr.includes('no') ? h('span', null, info.no ?? '') : null,
    ftr.includes('version') ? h('span', null, info.version ? 'v' + info.version : '') : null,
    ftr.includes('class') ? h('span', null, (info.classification ?? '').toUpperCase()) : null) : null;
  const row = (k: string, v: string | null | undefined) => h('tr', null, h('th', { class: 'pth' }, k), h('td', null, v || '—'));
  const cover = L.cover ? h('div', { class: 'pcover' },
    h('div', { class: 'pcohd' }, logo ? h('img', { class: 'plogo big', src: logo, alt: '' }) : null, h('div', { class: 'pco' }, co)),
    h('div', { class: 'pcotitle' }, h('div', null, info.title_th ?? ''), h('div', null, info.title ?? '')),
    h('div', { class: 'psub' }, tt.ctl),
    h('table', { class: 'ptab' }, h('tbody', null, row(tt.title, ttl), row(tt.type, lang === 'th' && info.type_th ? info.type_th : info.type), row(tt.cls, info.classification),
      row(tt.owner, lang === 'th' && info.unit_th ? info.unit_th : info.unit), row(tt.first, d(info.first_issue ?? info.effective_on)), row(tt.prev, d(info.prev_review)),
      row(tt.eff, d(info.effective_on)), row(tt.next, d(info.next_review)), row(tt.no_, info.no), row(tt.ver, info.version))),
    h('table', { class: 'ptab' }, h('thead', null, h('tr', null, h('th', null, ''), h('th', null, tt.namePos), h('th', null, tt.sign), h('th', null, tt.date))),
      h('tbody', null, (['author', 'reviewer', 'approver'] as const).map((k) => h('tr', null, h('th', { class: 'pth' }, tt[k]),
        h('td', null, (info[k] ?? '') + (info[`${k}_position`] ? ` · ${info[`${k}_position`]}` : '')), h('td', { class: 'psign' }, ''), h('td', null, '')))))) : null;
  const toc = L.toc ? h('div', { class: 'ptoc' }, h('div', { class: 'psub' }, tt.contents), h('ol', null, x.fields.filter((f) => f.type === 'heading').map((f) => h('li', null, lbl(f))))) : null;
  const hist = L.history ? h('div', null, h('div', { class: 'psub' }, tt.hist),
    h('table', { class: 'ptab' }, h('thead', null, h('tr', null, h('th', null, tt.rev), h('th', null, tt.date), h('th', null, tt.revNote))),
      h('tbody', null, (info.history ?? []).length ? info.history!.map((r) => h('tr', null, h('td', null, r.version), h('td', null, d(r.date)), h('td', null, r.note)))
        : h('tr', null, h('td', { colspan: 3 }, tt.noHist))))) : null;
  const body = x.fields.map((f) => f.type === 'heading' ? h('div', { class: 'psub' }, (L.toc ? `${++n}. ` : '') + lbl(f))
    : f.type === 'info' ? h('div', { class: 'pinfo' }, lbl(f))
    : f.type === 'signature' ? h('div', { class: 'psig' }, h('div', null, h('div', { class: 'line' }), h('div', null, lbl(f)), h('div', { class: 'pmut' }, tt.nameDate)))
    : f.type === 'table' ? h('div', null, h('div', null, lbl(f)), val(f))
    : h('table', { class: 'ptab' }, h('tbody', null, h('tr', null, h('th', { class: 'pth' }, lbl(f)), h('td', { class: f.type === 'long' ? 'plong' : undefined }, val(f))))));
  return h('div', { class: 'dpaper' }, h('div', { class: 'paper' }, cover, header, toc, hist, ...body, footer));
}
