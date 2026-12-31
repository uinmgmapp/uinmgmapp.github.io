import { t } from './i18n';
import { CONFIG } from './config';
import type { Whoami } from './supabase';
import type { NavGroup, NavItem } from './shell';

/** What Dashboard and My work open in the current app, and how many items wait under My work. */
export type ModNav = { dash?: Partial<NavItem>; work?: Partial<NavItem>; self?: Partial<NavItem> };

/**
 * Navigation shared by every platform, the same as the field app's bottom bar:
 * Home (Workplace today), Self (Self Apps), Work, Team and More (profile and settings).
 * These always open the Workplace pages. A platform passes its own dashboard and work list in mod
 * (dash or self, and work): they lead that platform's own menu as Dashboard and My work. Team shows for supervisors.
 */
export function navGroups(me: Whoami, base: string, mod?: ModNav, apps = false): NavGroup[] {
  const portal = base + '#';
  const sup = Boolean(me.access.field === 'supervisor' || me.access.admin || (me.reports ?? 0) > 0) && licensed(me, 'hr');
  // Home, Self, Work, Team and More always open the Workplace pages, the same on every platform.
  const top: NavGroup = { items: [
      { key: 'home', label: t('home2'), href: base, icon: 'home' },
      { key: 'self', label: t('fSelf' as never), href: portal + 'self', icon: 'user' },
      { key: 'work', label: t('work' as never), href: portal + 'work', icon: 'briefcase' },
      ...(sup ? [{ key: 'dash', label: t('team' as never), href: portal + 'team', icon: 'users' }] : []),
      { key: 'profile', label: t('more' as never), href: portal + 'more', icon: 'gear' },
  ] };
  // A platform's own dashboard and work list lead its own menu (the shell puts them above its pages).
  const own = mod?.dash?.onclick ?? mod?.self?.onclick;
  const lead: NavGroup = { lead: true, items: [
    ...(own ? [{ key: 'dashboard', label: t('dashboard'), icon: 'chart', onclick: own, count: (mod?.dash ?? mod?.self)?.count }] : []),
    ...(mod?.work?.onclick ? [{ key: 'work', label: t('myWork'), icon: 'clipboard', onclick: mod.work.onclick, count: mod.work.count }] : []),
  ] };
  const self = { title: t('selfApps'), items: selfApps(me, base).filter((a) => !a.expired).map(({ key, label, href, icon }) => ({ key, label, href, icon })) };
  const func = { title: t('funcApps'), items: [...funcApps(me, base), ...adminApps(me, base)].filter((a) => !a.expired).map(({ key, label, href, icon }) => ({ key, label, href, icon })) };
  // Without the app lists in the menu they are still there for Search.
  return apps ? [top, self, func] : [top, lead, { ...self, hidden: true }, { ...func, hidden: true }];
}

/** Is this app licensed? Workplace core (no key) always is. */
export const licensed = (me: Whoami, key: string | null) => !key || !me.apps || me.apps.includes(key);
/** Licence passed its end date: the tile shows greyed out and does not open. */
export const expired = (me: Whoami, key: string | null) => !licensed(me, key) && Boolean(me.apps_expired?.includes(key!));
const showTile = (me: Whoami, k: string) => {
  // Report an incident shows once any Marketplace app is on; My phone once Admin turns the Field app on.
  if (k === 'incident') return !me.apps || me.apps.length > 0;
  if (k === 'phone') return me.field_on !== false;
  return licensed(me, LICENCE_OF[k] ?? null) || expired(me, LICENCE_OF[k] ?? null);
};
const mark = (me: Whoami, a: AppTile): AppTile => (expired(me, LICENCE_OF[a.key] ?? null) ? { ...a, expired: true, sub: t('licExpired' as never) } : a);
/** Which licence each Self App and Functional App needs (null: part of the workplace core). */
export const LICENCE_OF: Record<string, string | null> = {
  leave: 'hr', time: 'hr', profile: 'hr', supplies: 'facility', visitors: 'facility', myassets: 'assets', mytraining: 'training', itaccess: 'it', purchase: 'procurement', docs: 'documents', documents: 'documents', points: 'hr',
  incident: null, phone: null, egrc: 'egrc', assets: 'assets', it: 'it', facility: 'facility', bizdev: 'bizdev', training: 'training', hr: 'hr', projects: 'projects',
  procurement: 'procurement', suppliers: 'suppliers', admin: null, counter: 'counter', mailroom: 'mailroom', delivery: 'delivery',
};

export type AppTile = { key: string; label: string; sub: string; href: string; icon: string; abbr: string; expired?: boolean };

/**
 * Self Apps: what every employee uses for themselves. Each opens its page in the Self service portal (selfservice/), never a team's Functional App.
 * The field app's Self tiles show the same set (apps/field), so keep the two in step.
 */
export function selfApps(me: Whoami, base: string): AppTile[] {
  if (!me.employee) return [];
  const x = (key: string, label: string, sub: string, href: string, icon: string, abbr: string): AppTile => ({ key, label: t(label as never), sub: t(sub as never), href: base + href, icon, abbr });
  return [
    x('profile', 'saProfile', 'saProfileSub', 'selfservice/#details', 'user', 'MP'),
    x('myassets', 'saAssets', 'saAssetsSub', 'selfservice/#myassets', 'box', 'MA'),
    x('docs', 'saDocs', 'saDocsSub', 'selfservice/#docs', 'file', 'DC'),
    x('points', 'ptTitle', 'ptSub', 'selfservice/#points', 'coin', 'PT'),
    x('leave', 'saLeave', 'saLeaveSub', 'selfservice/#leave', 'calendar', 'LV'),
    x('time', 'saTime', 'saTimeSub', 'selfservice/#attendance', 'clock', 'TA'),
    x('supplies', 'saSupplies', 'saSuppliesSub', 'selfservice/#supplies', 'bag', 'SU'),
    x('mytraining', 'saTraining', 'saTrainingSub', 'selfservice/#mytraining', 'book', 'TR'),
    x('itaccess', 'saIt', 'saItSub', 'selfservice/#itaccess', 'key', 'IT'),
    x('visitors', 'saVisitors', 'saVisitorsSub', 'selfservice/#visitors', 'idcard', 'VI'),
    x('purchase', 'saPurchase', 'saPurchaseSub', 'selfservice/#purchase', 'cart', 'PR'),
    x('incident', 'saIncident', 'saIncidentSub', 'selfservice/#incident', 'alert', 'RI'),
    x('phone', 'saPhone', 'saPhoneSub', 'selfservice/#phone', 'phone', 'PH'),
  ].filter((a) => showTile(me, a.key)).map((a) => mark(me, a));
}

/** Functional Apps: each team's own platform, for the people who work in that team. Sorted by name. */
/** Business Apps: services the company sells or runs for customers. Placeholders for now (they open a "coming soon" note on Home), not in the field app. */
export function bizApps(me: Whoami): AppTile[] {
  if (!me.employee) return [];
  const x = (key: string, label: string, sub: string, icon: string, abbr: string): AppTile => ({ key, label: t(label as never), sub: t(sub as never), href: '', icon, abbr });
  return [
    x('counter', 'tileCounter', 'tileCounterSub', 'users', 'CS'),
    x('delivery', 'tileDelivery', 'tileDeliverySub', 'truck', 'DL'),
    x('mailroom', 'tileMailroom', 'tileMailroomSub', 'bag', 'MR'),
  ].filter((a) => showTile(me, a.key)).map((a) => mark(me, a)).sort((p, q) => p.label.localeCompare(q.label));
}

export function funcApps(me: Whoami, base: string): AppTile[] {
  const a = me.access;
  const x = (key: string, label: string, sub: string, href: string, icon: string, abbr: string): AppTile => ({ key, label: t(label as never), sub: t(sub as never), href, icon, abbr });
  return [
    a.admin || a.portal === 'grc' || Boolean(me.rights?.portal?.includes('egrc')) ? x('egrc', 'tileEgrc', 'tileEgrcSub', CONFIG.egrcUrl, 'shield', 'GRC') : null,
    a.admin || a.assets || a.it || a.facility ? x('assets', 'tileAssets', 'tileAssetsSub', base + 'assets/', 'box', 'AS') : null,
    a.admin || a.it ? x('it', 'tileIt', 'tileItSub', base + 'it/', 'monitor', 'IT') : null,
    a.admin || a.facility ? x('facility', 'tileFac', 'tileFacSub', base + 'facility/', 'building', 'FM') : null,
    a.admin || a.bizdev ? x('bizdev', 'tileBizdev', 'tileBizdevSub', base + 'bizdev/', 'target', 'BD') : null,
    a.admin || a.training ? x('training', 'tileTraining', 'tileTrainingSub', base + 'training/', 'book', 'TR') : null,
    a.admin || a.hr ? x('hr', 'tileHr', 'tileHrSub', base + 'hr/', 'briefcase', 'HR') : null,
    a.admin || a.projects || ['head', 'salesadmin', 'implementation'].includes(a.bizdev ?? '') ? x('projects', 'tilePm', 'tilePmSub', base + 'projects/', 'kanban', 'PM') : null,
    a.admin || a.documents ? x('documents', 'tileDocs', 'tileDocsSub', base + 'documents/#register', 'file', 'DC') : null,
    a.admin || a.procurement ? x('procurement', 'tileProc', 'tileProcSub', base + 'procurement/', 'cart', 'PC') : null,
    a.admin || a.suppliers || ['admin', 'accounting'].includes(a.procurement ?? '') ? x('suppliers', 'tileSup', 'tileSupSub', base + 'suppliers/', 'truck', 'SP') : null,
  ].filter((v): v is AppTile => Boolean(v) && showTile(me, v!.key)).map((a) => mark(me, a)).sort((p, q) => p.label.localeCompare(q.label));
}

/** Administration Apps: running the workplace itself (Admin). Shown apart from the team apps. */
export function adminApps(me: Whoami, base: string): AppTile[] {
  return me.access.admin ? [{ key: 'admin', label: t('tileAdmin' as never), sub: t('tileAdminSub' as never), href: base + 'admin/', icon: 'lock', abbr: 'AD' }] : [];
}
