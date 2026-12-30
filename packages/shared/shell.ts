import { loadNotices, nx, type Notice } from './notices';
import { h, mount } from './ui';
import { t, toggleLang, lang } from './i18n';
import { sb } from './supabase';
import { signOut } from './auth';
import { icon } from './icons';

/** Icons for each platform's own menu items, by tab key. */
const TAB_ICONS: Record<string, string> = {
  dashboard: 'chart', work: 'clipboard', projects: 'clipboard', requisitions: 'list', myassets: 'box', mytraining: 'book', itaccess: 'key', purchase: 'cart', docs: 'file',
  users: 'users', org: 'org', billing: 'file', library: 'book', templates: 'layout', employees: 'users', units: 'list', sites: 'pin', plans: 'calendar', jobs: 'wrench', fieldapp: 'phone', devices: 'monitor', data: 'trash',
  points: 'coin', bcp: 'alert', register: 'box', handovers: 'swap', counts: 'check', mine: 'user', settings: 'gear', team: 'users',
  people: 'users', leave: 'calendar', lifecycle: 'clipboard', requests: 'file', attendance: 'clock',
  details: 'idcard', supplies: 'bag', phone: 'phone', access: 'lock', reviews: 'shield', leavers: 'door', systems: 'monitor', changes: 'wrench',
  equipment: 'gear', visitors: 'idcard', keys: 'key', patrols: 'route', stock: 'bag',
  leads: 'target', customers: 'building', activities: 'list', quotes: 'file', catalog: 'book', contracts: 'clipboard', salesadmin: 'briefcase', courses: 'book', records: 'list', licences: 'idcard', sessions: 'calendar', center: 'book', reports: 'chart', incident: 'alert', orders: 'cart', toorder: 'list', approvals: 'check', suppliers: 'truck', goods: 'box', intake: 'box',
};

export type NavItem = { key: string; label: string; href?: string; onclick?: () => void; off?: boolean; hint?: string; count?: number; icon?: string };
export type NavGroup = { title?: string; items: NavItem[]; /** kept for Search, not shown */ hidden?: boolean; /** leads the platform's own menu */ lead?: boolean };

type Found = { label: string; sub: string; icon?: string; go: () => void; head?: string };
type Rec = { kind: string; id: string; label: string; sub: string; href: string };

/** Record kinds that Search can find, with their heading and icon. */
const KINDS: Record<string, [string, string, string]> = {
  person: ['People', 'บุคคล', 'user'], asset: ['Assets', 'ทรัพย์สิน', 'box'], document: ['Documents', 'เอกสาร', 'file'],
  request: ['Purchase requests', 'ใบขอซื้อ', 'cart'], order: ['Purchase orders', 'ใบสั่งซื้อ', 'list'], project: ['Projects', 'โครงการ', 'clipboard'],
  lead: ['Leads', 'โอกาสการขาย', 'target'], customer: ['Customers', 'ลูกค้า', 'building'], contract: ['Contracts', 'สัญญา', 'clipboard'],
  supplier: ['Suppliers', 'ผู้ขาย', 'truck'], ticket: ['Support tickets', 'คำขอความช่วยเหลือ', 'alert'],
};
const kindName = (k: string) => (KINDS[k] ? (lang === 'th' ? KINDS[k][1] : KINDS[k][0]) : k);

/** Open a record found by Search. Its own app reads the hash when it starts, so the same page reloads. */
function openRecord(href: string) {
  if (!href.startsWith('/')) return;
  const u = new URL(href, location.origin);
  if (u.pathname === location.pathname) { location.hash = u.hash; location.reload(); }
  else location.assign(href);
}
let findList: Found[] = [];
let keysBound = false;
const isMac = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);

/** Search every menu item and app by name (Ctrl K or Cmd K, or / when not typing). */
function openFind() {
  if (document.querySelector('dialog.find')) return;
  const dlg = h('dialog', { class: 'find' });
  const input = h('input', { type: 'search', placeholder: t('findHint' as never), 'aria-label': t('search' as never), autocomplete: 'off' }) as HTMLInputElement;
  const list = h('ul', { class: 'findres' });
  let hits: Found[] = [], pick = 0, recs: Found[] = [], busy = false, asked = '', timer = 0;
  const close = () => { dlg.close(); dlg.remove(); };
  const go = (f: Found) => { close(); f.go(); };
  const draw = () => {
    const q = input.value.trim().toLowerCase();
    const menu = findList.filter((f) => !q || f.label.toLowerCase().includes(q) || f.sub.toLowerCase().includes(q)).slice(0, q.length >= 2 ? 6 : 14);
    hits = q.length >= 2 && asked === q ? [...menu, ...recs] : menu;
    pick = Math.min(pick, Math.max(0, hits.length - 1));
    const rows: Node[] = [];
    let lastHead = '';
    hits.forEach((f, i) => {
      if (f.head && f.head !== lastHead) { lastHead = f.head; rows.push(h('li', { class: 'fhead' }, f.head)); }
      rows.push(h('li', { class: i === pick ? 'on' : '', onclick: () => go(f), onmousemove: () => { if (pick !== i) { pick = i; draw(); } } },
        f.icon ? icon(f.icon) : h('span', { class: 'ic0' }), h('span', { class: 'lbl' }, f.label), h('span', { class: 'sub' }, f.sub)));
    });
    if (busy) rows.push(h('li', { class: 'none' }, lang === 'th' ? 'กำลังค้นหารายการ…' : 'Searching records…'));
    list.replaceChildren(...(rows.length ? rows : [h('li', { class: 'none' }, t('findNone' as never))]));
  };
  const askServer = () => {
    window.clearTimeout(timer);
    const q = input.value.trim().toLowerCase();
    if (q.length < 2) { recs = []; asked = ''; busy = false; return; }
    busy = true;
    timer = window.setTimeout(async () => {
      const { data } = await sb.rpc('find_records', { p_q: q });
      if (input.value.trim().toLowerCase() !== q) return;
      recs = ((data as Rec[] | null) ?? []).map((r) => ({ label: r.label, sub: r.sub, icon: KINDS[r.kind]?.[2] ?? 'search', head: kindName(r.kind), go: () => openRecord(r.href) }));
      asked = q; busy = false; draw();
    }, 250);
  };
  input.addEventListener('input', () => { pick = 0; askServer(); draw(); });
  input.addEventListener('keydown', (e) => {
    if (e.key === 'ArrowDown') { e.preventDefault(); pick = Math.min(pick + 1, hits.length - 1); draw(); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); pick = Math.max(pick - 1, 0); draw(); }
    else if (e.key === 'Enter') { e.preventDefault(); if (hits[pick]) go(hits[pick]); }
  });
  dlg.addEventListener('click', (e) => { if (e.target === dlg) close(); });
  dlg.addEventListener('close', () => dlg.remove());
  mount(dlg, h('div', { class: 'findbox' }, h('div', { class: 'findin' }, icon('search'), input, h('kbd', null, 'Esc')), list));
  document.body.appendChild(dlg);
  dlg.showModal();
  draw();
  input.focus();
}
function bindKeys() {
  if (keysBound) return;
  keysBound = true;
  document.addEventListener('keydown', (e) => {
    const tg = e.target as HTMLElement | null;
    const typing = !!tg && (/^(INPUT|TEXTAREA|SELECT)$/.test(tg.tagName) || tg.isContentEditable);
    if ((e.ctrlKey || e.metaKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === 'k' && document.getElementById('side')) { e.preventDefault(); openFind(); }
    else if (e.key === '/' && !typing && !e.ctrlKey && !e.metaKey && document.getElementById('side') && !document.querySelector('dialog[open]')) { e.preventDefault(); openFind(); }
  }, true);
}

const MINI_KEY = 'side-mini';
const foldKey = (name: string) => 'fold:' + name;

/**
 * The eGRC layout: dark sidebar with the brand and navigation, a top bar with
 * the page title, Search and actions, and the working view. A platform's own pages are listed in the sidebar,
 * under its name, and fold away behind the arrow. The sidebar can shrink to icons (the button beside the name).
 * Returns the view element to fill.
 */
export function shell(o: {
  root: HTMLElement; active: string; groups: NavGroup[]; title: string; crumb?: string; acts?: Node[];
  tabs?: { key: string; label: string; onclick: () => void; icon?: string; count?: number }[]; tab?: string; user: string; onLang: () => void;
  /** Name shown top left inside a platform (e.g. HR). The portal leaves it out. */ brand?: string;
}): HTMLElement {
  const view = h('div', { id: 'view' });
  const closeNav = () => document.body.classList.remove('nav-open');
  const lead = o.groups.filter((g) => g.lead).flatMap((g) => g.items);
  const tabs = [...lead.map((n) => ({ key: n.key, label: n.label, icon: n.icon, count: n.count, onclick: () => n.onclick?.() })), ...(o.tabs ?? [])];
  const tabOn = Boolean(o.tab && tabs.some((tb) => tb.key === o.tab));
  document.body.classList.toggle('side-mini', localStorage.getItem(MINI_KEY) === '1');

  // everything Search can open: the menu, this platform's pages and every app (hidden groups included)
  findList = [
    ...o.groups.filter((g) => !g.lead).flatMap((g) => g.items.filter((n) => !n.off).map((n) => ({ label: n.label, sub: g.title ?? t('platform'), icon: n.icon,
      go: () => { if (n.href) location.href = n.href; else n.onclick?.(); } }))),
    ...tabs.map((tb) => ({ label: tb.label, sub: o.brand ?? '', icon: tb.icon ?? TAB_ICONS[tb.key], go: () => { closeNav(); tb.onclick(); } })),
  ];
  bindKeys();

  const ni = (n: NavItem) => {
    const inner = [n.icon ? icon(n.icon) : null, h('span', { class: 'lbl' }, n.label), n.count ? h('span', { class: 'cnt' }, n.count) : null, n.hint ? h('i', null, n.hint) : null];
    // when one of the platform's own pages is open, only that page is highlighted, not Self/Work/Team above it
    const cls = 'ni' + (n.key === o.active && !tabOn ? ' on' : '') + (n.off ? ' off' : '');
    return n.href ? h('a', { class: cls, href: n.href, title: n.label }, inner) : h('button', { class: cls, title: n.label, onclick: () => { closeNav(); n.onclick?.(); } }, inner);
  };
  // a titled group whose items fold away behind its arrow; the choice is kept on this device
  const folder = (name: string, items: Node[]) => {
    const box = h('div', { class: 'fold' + (localStorage.getItem(foldKey(name)) === '1' ? ' shut' : '') });
    const head = h('button', { class: 'grp gbtn', 'aria-expanded': String(!box.classList.contains('shut')), onclick: () => {
      const shut = box.classList.toggle('shut');
      head.setAttribute('aria-expanded', String(!shut));
      if (shut) localStorage.setItem(foldKey(name), '1'); else localStorage.removeItem(foldKey(name));
    } }, h('span', null, name), h('span', { class: 'arr' }, '▾'));
    box.append(head, h('div', { class: 'fitems' }, items));
    return box;
  };
  // Inside a platform, Home / Self / Work / Team / More sit behind one menu button at the bottom of the sidebar,
  // so the platform's own menu starts at the top. Workplace itself (no brand) keeps them as its main menu.
  const topIdx = o.brand ? o.groups.findIndex((g) => !g.hidden && !g.lead && !g.title) : -1;
  document.querySelectorAll('.wpop').forEach((x) => x.remove());
  const pop = h('div', { class: 'wpop', role: 'menu', hidden: true }, topIdx >= 0 ? o.groups[topIdx].items.map(ni) : []);
  const shut = () => { pop.hidden = true; ham?.setAttribute('aria-expanded', 'false'); };
  const ham = topIdx >= 0 ? h('button', { class: 'ham', type: 'button', title: t('menu'), 'aria-label': t('menu'), 'aria-expanded': 'false', onclick: (e: Event) => {
    e.stopPropagation();
    if (!pop.hidden) { shut(); return; }
    const r = (e.currentTarget as HTMLElement).getBoundingClientRect();
    pop.style.left = Math.max(8, r.left) + 'px'; pop.style.bottom = Math.max(8, window.innerHeight - r.top + 6) + 'px';
    pop.hidden = false; ham!.setAttribute('aria-expanded', 'true');
  } }, h('i'), h('i'), h('i')) : null;
  if (ham) {
    document.body.appendChild(pop);
    pop.addEventListener('click', (e) => { if ((e.target as HTMLElement).closest('.ni')) shut(); });
    const away = (e: Event) => { if (!document.body.contains(pop)) { document.removeEventListener('click', away); return; } if (!pop.contains(e.target as Node)) shut(); };
    document.addEventListener('click', away);
    document.addEventListener('keydown', (e) => { if (e.key === 'Escape') shut(); });
    window.addEventListener('resize', shut);
  }
  const mini = () => {
    const on = document.body.classList.toggle('side-mini');
    if (on) localStorage.setItem(MINI_KEY, '1'); else localStorage.removeItem(MINI_KEY);
  };
  o.root.className = 'shell';
  mount(o.root,
    h('aside', { id: 'side' },
      h('div', { class: 'brand' }, h('div', { class: 'seal' }, 'UIN'), h('div', { class: 'bname' }, h('b', null, o.brand ?? t('platform')), h('small', null, o.brand ? t('platform') : t('platformSub'))),
        h('button', { class: 'sidetog', type: 'button', title: t('collapseMenu' as never), 'aria-label': t('collapseMenu' as never), onclick: mini }, h('span', { class: 'l' }, '«'), h('span', { class: 'r' }, '»'))),
      h('nav', null,
        o.groups.filter((g, i) => !g.hidden && !g.lead && i !== topIdx).map((g) => g.title ? folder(g.title, g.items.map(ni)) : g.items.map(ni)),
        // the platform's own menu sits in the sidebar, under Home, Self, Work, Team and More
        tabs.length ? folder(o.brand ?? t('menu' as never), tabs.map((tb) => h('button', { class: 'ni sub' + (tb.key === o.tab ? ' on' : ''), title: tb.label,
          onclick: () => { closeNav(); tb.onclick(); } }, (tb.icon ?? TAB_ICONS[tb.key]) ? icon(tb.icon ?? TAB_ICONS[tb.key]) : null, h('span', { class: 'lbl' }, tb.label), tb.count ? h('span', { class: 'cnt' }, tb.count) : null))) : null),
      h('div', { class: 'foot' }, ham, h('span', { class: 'fsp' }),
        h('button', { onclick: () => { toggleLang(); o.onLang(); } }, t('language')),
        h('button', { onclick: signOut }, t('signOut')))),
    h('div', { id: 'scrim', onclick: closeNav }),
    h('div', { id: 'main' },
      h('header', { id: 'top' },
        h('button', { class: 'menu', 'aria-label': t('menu'), onclick: () => document.body.classList.toggle('nav-open') }, '☰'),
        h('div', { class: 'tt' }, o.crumb ? h('div', { class: 'crumb' }, o.crumb) : null, h('h1', null, o.title)),
        h('div', { class: 'acts' }, o.acts ?? []),
        h('button', { class: 'findbtn', type: 'button', onclick: openFind, 'aria-label': t('search' as never) }, icon('search'), h('span', { class: 'lbl' }, t('search' as never)), h('kbd', null, isMac ? '⌘ K' : 'Ctrl K')),
        bellBtn()),
      view));
  return view;
}

/** The bell beside Search: what waits for me across the apps the company has on. */
let noticeCache: Promise<Notice[]> | null = null;
function bellBtn() {
  const badge = h('span', { class: 'bellcnt', hidden: true });
  const btn = h('button', { class: 'bellbtn', type: 'button', title: nx('title'), 'aria-label': nx('title'), onclick: async () => {
    const list = await (noticeCache ??= loadNotices().catch(() => []));
    const dlg = h('dialog', { class: 'find bellpop' });
    const close = () => { dlg.close(); dlg.remove(); };
    dlg.addEventListener('click', (e) => { if (e.target === dlg) close(); });
    mount(dlg, h('div', { class: 'findbox' },
      h('div', { class: 'bellhd' }, h('b', null, nx('title')), h('button', { type: 'button', class: 'btn ghost sm', onclick: close, 'aria-label': t('close' as never) }, '✕')),
      list.length ? h('ul', { class: 'list' }, list.map((x) => h('li', null, h('div', { class: 'grow' }, `${nx(x.key)} (${x.n})`),
        h('a', { class: 'btn sm', href: x.href, onclick: close }, nx('open'))))) : h('div', { class: 'empty' }, nx('none'))));
    document.body.appendChild(dlg);
    dlg.showModal();
  } }, icon('bell'), badge);
  void (noticeCache ??= loadNotices().catch(() => [])).then((list) => {
    const n = list.reduce((a, x) => a + x.n, 0);
    if (n) { badge.textContent = n > 99 ? '99+' : String(n); badge.hidden = false; }
  });
  return btn;
}
/** Call after something changes what waits for the person, so the bell counts again on the next page. */
export function refreshNotices() { noticeCache = null; }

export function card(title: string | null, body: Node | Node[] | null, opts?: { acts?: Node[]; flush?: boolean }) {
  return h('section', { class: 'card' },
    title || opts?.acts ? h('div', { class: 'hd' }, h('h3', null, title ?? ''), opts?.acts ?? []) : null,
    h('div', { class: opts?.flush ? 'bd flush' : 'bd' }, body as Node));
}

export function field(label: string, input: HTMLElement, opts?: { full?: boolean; help?: string }) {
  return h('div', { class: opts?.full ? 'fl full' : 'fl' }, h('label', null, label), input, opts?.help ? h('div', { class: 'help' }, opts.help) : null);
}

/** A modal sheet like eGRC's forms. Returns the dialog; call close() to remove it. */
export function sheet(title: string, body: Node[], foot: Node[], onsubmit?: (e: Event) => void) {
  const dlg = h('dialog', { class: 'sheet' });
  const close = () => { dlg.close(); dlg.remove(); };
  const form = h('form', { onsubmit: (e: Event) => { e.preventDefault(); onsubmit?.(e); } },
    h('div', { class: 'hd' }, h('h2', null, title), h('button', { type: 'button', class: 'btn ghost sm', onclick: close, 'aria-label': t('close') }, '✕')),
    h('div', { class: 'bd' }, body),
    h('div', { class: 'ft' }, foot, h('button', { type: 'button', class: 'btn', onclick: close }, t('close'))));
  dlg.appendChild(form);
  document.body.appendChild(dlg);
  dlg.showModal();
  return { dlg, close };
}
