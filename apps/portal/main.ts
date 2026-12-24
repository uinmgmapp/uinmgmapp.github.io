import '../../packages/shared/styles.css';
import { sb, whoami, errText, type Whoami } from '../../packages/shared/supabase';
import { requireSession, aal, ensureMfa, signOut } from '../../packages/shared/auth';
import { h, mount } from '../../packages/shared/ui';
import { t, toggleLang } from '../../packages/shared/i18n';
import { CONFIG } from '../../packages/shared/config';

const root = document.getElementById('app')!;

async function start() {
  await requireSession(root);
  // The first ever sign-in must pass MFA so that it can become the owner.
  let me: Whoami;
  try { me = await whoami(); } catch (e) { mount(root, h('div', { class: 'card' }, errText(e))); return; }
  if (!me.employee && !me.owner_claimed) {
    if (await ensureMfa(root)) me = await whoami();
  }
  render(me);
}

async function render(me: Whoami) {
  if (!me.employee) {
    mount(root, h('div', { class: 'card narrow' }, h('p', null, t('notLinked')), h('button', { onclick: signOut }, t('signOut'))));
    return;
  }
  if (me.employee.status === 'left') {
    mount(root, h('div', { class: 'card narrow' }, h('p', null, t('left')), h('button', { onclick: signOut }, t('signOut'))));
    return;
  }
  const a = me.access;
  const lvl = await aal();
  const tile = (href: string, title: string, sub: string, off = false) =>
    h('a', { class: off ? 'tile off' : 'tile', href }, h('strong', null, title), h('span', { class: 'muted small' }, sub));
  mount(root,
    h('div', { class: 'topbar' },
      h('h1', null, `${t('hello')}, ${me.employee.full_name}`),
      h('div', { class: 'row actions' },
        h('button', { onclick: () => { toggleLang(); render(me); } }, t('language')),
        h('button', { onclick: signOut }, t('signOut')))),
    h('h2', null, t('yourApps')),
    h('div', { class: 'tiles' },
      a.field ? tile('./field/', t('tileField'), t('tileFieldSub')) : null,
      a.admin ? tile('./admin/', t('tileAdmin'), t('tileAdminSub')) : null,
      a.admin || a.portal === 'grc' ? tile(CONFIG.egrcUrl, t('tileEgrc'), t('tileEgrcSub')) : null,
      tile('#', t('tileIt'), t('tileSoon'), true),
      tile('#', t('tileProc'), t('tileSoon'), true),
      tile('#', t('tileBizdev'), t('tileSoon'), true)),
    h('h2', null, t('profile')),
    h('div', { class: 'card' },
      h('p', null, me.employee.full_name, me.employee.full_name_th ? ` (${me.employee.full_name_th})` : ''),
      h('p', { class: 'muted small' }, [me.employee.email, me.employee.position, me.employee.employee_no].filter(Boolean).join(' · ')),
      lvl.current === 'aal2'
        ? h('p', { class: 'ok small' }, t('mfaOn'))
        : h('button', { onclick: async () => { if (await ensureMfa(root, () => render(me))) render(await whoami()); } }, t('mfaSetup'))));
}

sb.auth.onAuthStateChange((ev) => { if (ev === 'SIGNED_OUT') location.reload(); });
start();
