import { t } from './i18n';
import { CONFIG } from './config';
import type { Whoami } from './supabase';
import type { NavGroup, NavItem } from './shell';

/** What Dashboard and My work open in the current app, and how many items wait under My work. */
export type ModNav = { dash: Partial<NavItem>; work: Partial<NavItem> };

/**
 * Navigation shared by every platform. It always starts with the same three items:
 * Home (the Application Portal), Dashboard and My work (both for the app you are in).
 * Use active 'home', 'dash' or 'work' for them.
 * The Apps and Coming later groups show only on the portal's Home (apps: true).
 */
export function navGroups(me: Whoami, base: string, mod?: ModNav, apps = false): NavGroup[] {
  const a = me.access;
  const portal = base + '#';
  const byName = (x: NavItem, y: NavItem) => x.label.localeCompare(y.label);
  const top: NavGroup = { items: [
      { key: 'home', label: t('home2'), href: base, icon: 'home' },
      { key: 'dash', label: t('dashboard'), href: portal + 'dashboard', icon: 'chart', ...(mod?.dash ?? {}) },
      { key: 'work', label: t('myWork'), href: portal + 'mywork', icon: 'check', ...(mod?.work ?? {}) },
      { key: 'profile', label: t('profileNav'), href: portal + 'profile', icon: 'user' },
  ] };
  if (!apps) return [top];
  return [
    top,
    { title: t('apps'), items: [
      ...(a.admin || a.portal === 'grc' ? [{ key: 'egrc', label: t('tileEgrc'), href: CONFIG.egrcUrl, icon: 'shield' }] : []),
      ...(me.employee ? [{ key: 'assets', label: t('tileAssets'), href: base + 'assets/', icon: 'box' }] : []),
      ...(me.employee ? [{ key: 'emp', label: t('tileEmp'), href: base + 'employee/', icon: 'idcard' }] : []),
      ...(me.employee ? [{ key: 'it', label: t('tileIt'), href: base + 'it/', icon: 'monitor' }] : []),
      ...(a.admin || a.facility ? [{ key: 'facility', label: t('tileFac'), href: base + 'facility/', icon: 'building' }] : []),
      ...(a.admin || a.bizdev ? [{ key: 'bizdev', label: t('tileBizdev'), href: base + 'bizdev/', icon: 'target' }] : []),
      ...(me.employee ? [{ key: 'training', label: t('tileTraining'), href: base + 'training/', icon: 'book' }] : []),
      ...(a.admin || a.hr ? [{ key: 'hr', label: t('tileHr'), href: base + 'hr/', icon: 'briefcase' }] : []),
      ...(a.admin ? [{ key: 'admin', label: t('tileAdmin'), href: base + 'admin/', icon: 'lock' }] : []),
    ].sort(byName) },
    { title: t('tileSoon'), items: [
      { key: 'proc', label: t('tileProc'), off: true, icon: 'file' },
      { key: 'pm', label: t('tilePm'), off: true, icon: 'kanban' },
    ].sort(byName) },
  ];
}
