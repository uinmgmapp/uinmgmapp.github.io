import { h, mount } from './ui';
import { t, toggleLang } from './i18n';
import { signOut } from './auth';
import { icon } from './icons';

/** Icons for each platform's own menu items, by tab key. */
const TAB_ICONS: Record<string, string> = {
  billing: 'file', library: 'book', templates: 'layout', employees: 'users', units: 'list', sites: 'pin', plans: 'calendar', jobs: 'wrench', fieldapp: 'phone', devices: 'monitor', data: 'trash',
  points: 'coin', register: 'box', handovers: 'swap', counts: 'check', mine: 'user', settings: 'gear', team: 'users',
  people: 'users', leave: 'calendar', lifecycle: 'clipboard', requests: 'file', attendance: 'clock',
  details: 'idcard', supplies: 'bag', phone: 'phone', access: 'lock', reviews: 'shield', leavers: 'door', systems: 'monitor', changes: 'wrench',
  equipment: 'gear', visitors: 'idcard', keys: 'key', patrols: 'route', stock: 'bag',
  leads: 'target', customers: 'building', activities: 'list', quotes: 'file', catalog: 'book', contracts: 'clipboard', salesadmin: 'briefcase', courses: 'book', records: 'list', licences: 'idcard', sessions: 'calendar', center: 'book', reports: 'chart', incident: 'alert', orders: 'cart', toorder: 'list', approvals: 'check', suppliers: 'truck', goods: 'box', intake: 'box',
};

export type NavItem = { key: string; label: string; href?: string; onclick?: () => void; off?: boolean; hint?: string; count?: number; icon?: string };
export type NavGroup = { title?: string; items: NavItem[] };

/**
 * The eGRC layout: dark sidebar with the brand and navigation, a top bar with
 * the page title and actions, and the working view. A platform's own tabs are listed in the sidebar.
 * Returns the view element to fill.
 */
export function shell(o: {
  root: HTMLElement; active: string; groups: NavGroup[]; title: string; crumb?: string; acts?: Node[];
  tabs?: { key: string; label: string; onclick: () => void; icon?: string; count?: number }[]; tab?: string; user: string; onLang: () => void;
  /** Name shown top left inside a platform (e.g. HR). The portal leaves it out. */ brand?: string;
}): HTMLElement {
  const view = h('div', { id: 'view' });
  const closeNav = () => document.body.classList.remove('nav-open');
  const tabOn = Boolean(o.tab && o.tabs?.some((tb) => tb.key === o.tab));
  const ni = (n: NavItem) => {
    const inner = [n.icon ? icon(n.icon) : null, h('span', { class: 'lbl' }, n.label), n.count ? h('span', { class: 'cnt' }, n.count) : null, n.hint ? h('i', null, n.hint) : null];
    // when one of the platform's own pages is open, only that page is highlighted, not Self/Work/Team above it
    const cls = 'ni' + (n.key === o.active && !tabOn ? ' on' : '') + (n.off ? ' off' : '');
    return n.href ? h('a', { class: cls, href: n.href }, inner) : h('button', { class: cls, onclick: () => { closeNav(); n.onclick?.(); } }, inner);
  };
  o.root.className = 'shell';
  mount(o.root,
    h('aside', { id: 'side' },
      h('div', { class: 'brand' }, h('div', { class: 'seal' }, 'UIN'), h('div', null, h('b', null, o.brand ?? t('platform')), h('small', null, o.brand ? t('platform') : t('platformSub')))),
      h('nav', null, o.groups.map((g) => [g.title ? h('div', { class: 'grp' }, g.title) : null, g.items.map(ni)]),
        // the platform's own menu sits in the sidebar, under Home, Dashboard, My work and Profile
        o.tabs?.length ? [h('div', { class: 'grp' }, o.brand ?? ''), o.tabs.map((tb) => h('button', { class: 'ni sub' + (tb.key === o.tab ? ' on' : ''),
          onclick: () => { closeNav(); tb.onclick(); } }, (tb.icon ?? TAB_ICONS[tb.key]) ? icon(tb.icon ?? TAB_ICONS[tb.key]) : null, h('span', { class: 'lbl' }, tb.label), tb.count ? h('span', { class: 'cnt' }, tb.count) : null))] : null),
      h('div', { class: 'foot' }, h('span', null, o.user),
        h('button', { onclick: () => { toggleLang(); o.onLang(); } }, t('language')),
        h('button', { onclick: signOut }, t('signOut')))),
    h('div', { id: 'scrim', onclick: closeNav }),
    h('div', { id: 'main' },
      h('header', { id: 'top' },
        h('button', { class: 'menu', 'aria-label': t('menu'), onclick: () => document.body.classList.toggle('nav-open') }, '☰'),
        h('div', { class: 'tt' }, o.crumb ? h('div', { class: 'crumb' }, o.crumb) : null, h('h1', null, o.title)),
        h('div', { class: 'acts' }, o.acts ?? [])),
      view));
  return view;
}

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
