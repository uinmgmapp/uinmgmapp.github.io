// Asks the person to prove it's still them when they come back to the field
// app after it was away (closed or in the background) for a set time.
// Online: a passkey (Face ID, fingerprint or the phone's screen lock) or the
// password signs in again, and it must be the same account. Offline: the
// phone's own Face ID or fingerprint check with the saved passkey unlocks it.
import { sb, errText } from '../../packages/shared/supabase';
import { passkeysAvailable, signOut, localPasskeyCheck } from '../../packages/shared/auth';
import { passkeySignIn, preparePasskey } from '../../packages/shared/passkey';
import { checkinNow } from '../../packages/shared/devices';
import { h, mount } from '../../packages/shared/ui';
import { cache } from './store';
import { t } from '../../packages/shared/i18n';

/** True when this phone can lock the app: it can check a passkey, or it's online for the password. */
export const canLock = () => passkeysAvailable() || navigator.onLine;

const localCheck = localPasskeyCheck;

/** who.label: the employee ID or the full name, as Admin > Field app sets. */
export function relock(root: HTMLElement, who: { userId: string; email: string; label: string }): Promise<void> {
  return new Promise((done) => {
    preparePasskey();   // fetch the challenge now, so Face ID opens on the first tap
    const msg = h('div', { class: 'msg bad' });
    const sameUser = async (id: string | undefined) => {
      if (id === who.userId) { await checkinNow().catch(() => undefined); done(); return true; }
      await cache.clear().catch(() => undefined);   // the earlier person's cached lists stay off this phone
      await signOut(); location.reload(); return false;   // another account: start again
    };
    const pk = passkeysAvailable() ? h('button', { type: 'button', class: 'go', onclick: async () => {
      msg.textContent = '';
      if (!navigator.onLine) {
        if (await localCheck()) done(); else msg.textContent = t('unlockFailed');
        return;
      }
      const { data, error } = await passkeySignIn();
      if (error || !data?.session) { msg.textContent = errText(error) || t('unlockFailed'); return; }
      await sameUser(data.session.user.id);
    } }, t('unlockPasskey')) : null;
    const pw = h('input', { type: 'password', autocomplete: 'current-password', required: true });
    const form = navigator.onLine ? h('form', { onsubmit: async (e: Event) => {
      e.preventDefault(); msg.textContent = '';
      const { data, error } = await sb.auth.signInWithPassword({ email: who.email, password: pw.value });
      if (error || !data.session) { msg.textContent = errText(error) || t('unlockFailed'); return; }
      await sameUser(data.session.user.id);
    } },
      pk ? h('div', { class: 'links' }, h('span', null, t('or'))) : null,
      h('div', { class: 'fl' }, h('label', null, t('password')), pw),
      h('button', { type: 'submit', class: pk ? 'go alt' : 'go' }, t('unlock'))) : null;
    root.className = '';
    mount(root, h('div', { class: 'auth' }, h('div', { class: 'box' },
      h('div', { class: 'tag' }, 'UIN'),
      h('h1', null, t('locked')), h('p', null, `${who.label} · ${t('lockedSub')}`),
      pk, form, msg,
      h('div', { class: 'links' }, h('button', { type: 'button', class: 'lnk', onclick: async () => { await signOut(); location.reload(); } }, t('signOut'))))));
  });
}
