import { sb, errText } from './supabase';
import { h, mount, toast } from './ui';
import { t, toggleLang } from './i18n';
import type { Session } from '@supabase/supabase-js';

/**
 * Shows the sign-in screen until there is a session, and the set-password
 * screen after an invitation or reset link. Resolves with the session.
 */
export async function requireSession(root: HTMLElement): Promise<Session> {
  const hash = new URLSearchParams(location.hash.slice(1));
  const fromLink = hash.get('type');            // invite | recovery | signup
  const linkError = hash.get('error_description');
  let { data: { session } } = await sb.auth.getSession();
  if (session && (fromLink === 'invite' || fromLink === 'recovery')) {
    await setPassword(root);
    history.replaceState(null, '', location.pathname);
    return session;
  }
  if (session) return session;
  return new Promise((resolve) => {
    const email = h('input', { type: 'email', autocomplete: 'username', required: true });
    const pw = h('input', { type: 'password', autocomplete: 'current-password', required: true });
    const msg = h('p', { class: 'muted' }, linkError || '');
    const form = h('form', {
      class: 'card narrow',
      onsubmit: async (e: Event) => {
        e.preventDefault();
        msg.textContent = '';
        const { data, error } = await sb.auth.signInWithPassword({ email: email.value.trim(), password: pw.value });
        if (error) { msg.textContent = errText(error); return; }
        resolve(data.session!);
      },
    },
      h('h1', null, t('appName')),
      h('label', null, t('email'), email),
      h('label', null, t('password'), pw),
      h('button', { class: 'primary', type: 'submit' }, t('signIn')),
      h('button', {
        type: 'button', class: 'link', onclick: async () => {
          if (!email.value) { email.focus(); return; }
          await sb.auth.resetPasswordForEmail(email.value.trim(), { redirectTo: location.origin + location.pathname });
          msg.textContent = t('resetSent');
        },
      }, t('forgot')),
      msg,
      h('button', { type: 'button', class: 'link', onclick: () => { toggleLang(); location.reload(); } }, t('language')),
    );
    mount(root, form);
  });
}

function setPassword(root: HTMLElement): Promise<void> {
  return new Promise((resolve) => {
    const pw = h('input', { type: 'password', autocomplete: 'new-password', minlength: 10, required: true });
    const msg = h('p', { class: 'muted' });
    mount(root, h('form', {
      class: 'card narrow',
      onsubmit: async (e: Event) => {
        e.preventDefault();
        const { error } = await sb.auth.updateUser({ password: pw.value });
        if (error) { msg.textContent = errText(error); return; }
        toast(t('saved'));
        resolve();
      },
    }, h('h1', null, t('setPassword')), h('label', null, t('newPassword'), pw), h('button', { class: 'primary' }, t('save')), msg));
  });
}

/** Current and next assurance level, e.g. aal1 -> aal2 when a factor is enrolled but not verified this session. */
export async function aal() {
  const { data } = await sb.auth.mfa.getAuthenticatorAssuranceLevel();
  return { current: data?.currentLevel ?? 'aal1', next: data?.nextLevel ?? 'aal1' };
}

/**
 * Makes sure this session passed two-step sign-in. Enrolls a TOTP factor the
 * first time. Resolves true when the session is aal2.
 */
export async function ensureMfa(root: HTMLElement, onCancel?: () => void): Promise<boolean> {
  const lvl = await aal();
  if (lvl.current === 'aal2') return true;
  const { data: factors } = await sb.auth.mfa.listFactors();
  const totp = factors?.totp?.find((f) => f.status === 'verified');
  return new Promise((resolve) => {
    const code = h('input', { inputmode: 'numeric', autocomplete: 'one-time-code', pattern: '[0-9]{6}', maxlength: 6, required: true });
    const msg = h('p', { class: 'muted' });
    const back = onCancel ? h('button', { type: 'button', class: 'link', onclick: () => { onCancel(); resolve(false); } }, t('close')) : null;
    const show = (factorId: string, qr?: string, secret?: string) => {
      mount(root, h('form', {
        class: 'card narrow',
        onsubmit: async (e: Event) => {
          e.preventDefault();
          const { error } = await sb.auth.mfa.challengeAndVerify({ factorId, code: code.value.trim() });
          if (error) { msg.textContent = errText(error); return; }
          await sb.auth.refreshSession();
          toast(t('mfaOn'));
          resolve(true);
        },
      },
        h('h1', null, qr ? t('mfaSetup') : t('mfaTitle')),
        qr ? h('p', null, t('mfaScan')) : null,
        qr ? h('img', { src: qr, alt: 'QR', class: 'qr' }) : null,
        secret ? h('p', { class: 'mono small' }, secret) : null,
        h('label', null, t('mfaCode'), code),
        h('button', { class: 'primary' }, t('verify')), msg, back));
      code.focus();
    };
    if (totp) { show(totp.id); return; }
    (async () => {
      // remove a half-finished enrolment, then start again
      for (const f of factors?.all ?? []) if (f.status === 'unverified') await sb.auth.mfa.unenroll({ factorId: f.id });
      const { data, error } = await sb.auth.mfa.enroll({ factorType: 'totp', friendlyName: 'Authenticator ' + new Date().toISOString().slice(0, 10) });
      if (error || !data) { msg.textContent = errText(error); mount(root, h('div', { class: 'card narrow' }, msg, back)); return; }
      show(data.id, data.totp.qr_code, data.totp.secret);
    })();
  });
}

export async function signOut() {
  await sb.auth.signOut();
  location.reload();
}
