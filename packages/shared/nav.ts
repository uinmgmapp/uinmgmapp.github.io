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
 */
export function navGroups(me: Whoami, base: string, mod?: ModNav): NavGroup[] {
  const a = me.access;
  const portal = base + '#';
  return [
    { items: [
      { key: 'home', label: t('home2'), href: base },
      { key: 'dash', label: t('dashboard'), href: portal + 'dashboard', ...(mod?.dash ?? {}) },
      { key: 'work', label: t('myWork'), href: portal + 'mywork', ...(mod?.work ?? {}) },
    ] },
    { title: t('apps'), items: [
      ...(a.admin || a.portal === 'grc' ? [{ key: 'egrc', label: t('tileEgrc'), href: CONFIG.egrcUrl }] : []),
      ...(me.employee ? [{ key: 'assets', label: t('tileAssets'), href: base + 'assets/' }] : []),
      ...(a.admin ? [{ key: 'admin', label: t('tileAdmin'), href: base + 'admin/' }] : []),
    ] },
    { title: t('tileSoon'), items: [
      { key: 'emp', label: t('tileEmp'), off: true },
      { key: 'it', label: t('tileIt'), off: true },
      { key: 'proc', label: t('tileProc'), off: true },
      { key: 'bizdev', label: t('tileBizdev'), off: true },
    ] },
  ];
}

