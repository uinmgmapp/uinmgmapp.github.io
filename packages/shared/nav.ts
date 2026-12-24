import { t } from './i18n';
import { CONFIG } from './config';
import type { Whoami } from './supabase';
import type { NavGroup } from './shell';

/** Navigation shared by the portal and admin pages. */
export function navGroups(me: Whoami, base: string): NavGroup[] {
  const a = me.access;
  return [
    { items: [{ key: 'home', label: t('home2'), href: base }] },
    { title: t('apps'), items: [
      ...(a.admin || a.portal === 'grc' ? [{ key: 'egrc', label: t('tileEgrc'), href: CONFIG.egrcUrl }] : []),
      ...(a.admin || a.assets ? [{ key: 'assets', label: t('tileAssets'), href: base + 'assets/' }] : []),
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

