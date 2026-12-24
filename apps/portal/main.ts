import '../../packages/shared/fonts';
import '../../packages/shared/styles.css';
import { sb, whoami, errText, type Whoami } from '../../packages/shared/supabase';
import { requireSession, aal, ensureMfa, signOut, notice } from '../../packages/shared/auth';
import { h, mount } from '../../packages/shared/ui';
import { t } from '../../packages/shared/i18n';
import { shell, card } from '../../packages/shared/shell';
import { navGroups } from '../../packages/shared/nav';
import { isPhone } from '../../packages/shared/device';
import { CONFIG } from '../../packages/shared/config';

const root = document.getElementById('app')!;

async function start() {
  await requireSession(root);
  let me: Whoami;
  try { me = await whoami(); } catch (e) { notice(root, t('appName'), errText(e)); return; }
  // The first ever sign-in must pass MFA so that it can become the owner.
  if (!me.employee && !me.owner_claimed) {
    if (await ensureMfa(root)) me = await whoami();
  }
  render(me);
}

async function render(me: Whoami) {
  if (!me.employee) { notice(root, t('appName'), t('notLinked'), h('button', { class: 'go', onclick: signOut }, t('signOut'))); return; }
  if (me.employee.status === 'left') { notice(root, t('appName'), t('left'), h('button', { class: 'go', onclick: signOut }, t('signOut'))); return; }
  const a = me.access;
  const lvl = await aal();
  const view = shell({ root, active: 'home', groups: navGroups(me, './'), title: `${t('hello')}, ${me.employee.full_name}`,
    crumb: t('platform'), user: me.employee.email, onLang: () => render(me) });

  const mod = (href: string, ic: string, title: string, sub: string, off = false) =>
    h('a', { class: off ? 'mod off' : 'mod', href }, h('div', { class: 't' }, h('span', { class: 'ic' }, ic), title), h('div', { class: 'st' }, sub));

  mount(view,
    lvl.current !== 'aal2' && (a.admin || a.field === 'supervisor')
      ? h('div', { class: 'banner warn row' }, h('span', { class: 'grow' }, t('mfaNeeded')),
          h('button', { class: 'btn sm', onclick: async () => { if (await ensureMfa(root, () => render(me))) render(await whoami()); } }, t('mfaSetup')))
      : null,
    h('div', { class: 'secttl' }, t('yourApps')),
    h('div', { class: 'mods' },
      a.field ? mod('./field/', 'FA', t('tileField'), isPhone() ? t('tileFieldSub') : `${t('tileFieldSub')} · ${t('onPhone')}`) : null,
      a.admin || a.portal === 'grc' ? mod(CONFIG.egrcUrl, 'GRC', t('tileEgrc'), t('tileEgrcSub')) : null,
      a.admin ? mod('./admin/', 'AD', t('tileAdmin'), t('tileAdminSub')) : null,
      mod('#', 'EP', t('tileEmp'), `${t('tileEmpSub')} · ${t('tileSoon')}`, true),
      mod('#', 'IT', t('tileIt'), t('tileSoon'), true),
      mod('#', 'PR', t('tileProc'), t('tileSoon'), true),
      mod('#', 'BD', t('tileBizdev'), t('tileSoon'), true)),
    h('div', { class: 'secttl' }, t('profile')),
    card(null, h('div', null,
      h('div', { class: 'b' }, me.employee.full_name, me.employee.full_name_th ? ` (${me.employee.full_name_th})` : ''),
      h('div', { class: 'mut sm' }, [me.employee.email, me.employee.position, me.employee.employee_no].filter(Boolean).join(' · ')),
      h('div', { class: 'row', }, h('span', { class: 'mut sm' }, t('access') + ':'),
        Object.entries(a).map(([p, r]) => h('span', { class: 'pill acc' }, `${p} · ${r}`))),
      h('div', { class: 'row' }, lvl.current === 'aal2'
        ? h('span', { class: 'pill grn' }, t('mfaOn'))
        : h('button', { class: 'btn sm', onclick: async () => { if (await ensureMfa(root, () => render(me))) render(await whoami()); } }, t('mfaSetup'))))));
}

sb.auth.onAuthStateChange((ev) => { if (ev === 'SIGNED_OUT') location.reload(); });
start().catch((e) => mount(root, h('div', { class: 'auth' }, h('div', { class: 'box' }, errText(e)))));
