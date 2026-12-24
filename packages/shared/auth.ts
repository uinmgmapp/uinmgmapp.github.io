import { sb, errText } from './supabase';
import { h, mount, toast } from './ui';
import { t, toggleLang } from './i18n';
import type { Session } from '@supabase/supabase-js';
import { isPhone } from './device';
import { deviceGuard, takeEndedNotice } from './devices';

/** Passkeys (Face ID, fingerprint, screen lock) are offered on phones whose browser supports them. */
export const passkeysAvailable = () => isPhone() && typeof window.PublicKeyCredential === 'function';

function passkeyErr(e: unknown): string {
  const code = (e as { code?: string })?.code ?? '';
  const m = errText(e);
  return code === 'passkey_disabled' || /passkey.*disabled|not enabled/i.test(m) ? t('passkeyOff') : m;
}

/** The eGRC sign-in card: tag, language button, title, then the form. */
function screen(root: HTMLElement, title: string, sub: string | null, ...body: (Node | null)[]) {
  root.className = '';
  mount(root, h('div', { class: 'auth' }, h('div', { class: 'box' },
    h('button', { type: 'button', class: 'langb', onclick: () => { toggleLang(); location.reload(); } }, t('language')),
    h('div', { class: 'tag' }, 'UIN'),
    h('h1', null, title), sub ? h('p', null, sub) : null, body)));
}

/**
 * Shows the sign-in screen until there is a session, and the set-password
 * screen after an invitation or reset link. Resolves with the session.
 */
export async function requireSession(root: HTMLElement): Promise<Session> {
  const hash = new URLSearchParams(location.hash.slice(1));
  const fromLink = hash.get('type');            // invite | recovery | signup
  const linkError = hash.get('error_description');
  const { data: { session } } = await sb.auth.getSession();
  if (session && (fromLink === 'invite' || fromLink === 'recovery')) {
    await setPassword(root);
    history.replaceState(null, '', location.pathname);
    await guard(root);
    return session;
  }
  if (session) { await guard(root); return session; }
  const endedHere = takeEndedNotice();
  const got = await new Promise<Session>((resolve) => {
    const email = h('input', { type: 'email', autocomplete: 'username', required: true });
    const pw = h('input', { type: 'password', autocomplete: 'current-password', required: true });
    const msg = h('div', { class: 'msg bad' }, linkError || (endedHere ? t('endedElsewhere') : ''));
    const go = h('button', { class: 'go', type: 'submit' }, t('signIn'));
    const form = h('form', {
      onsubmit: async (e: Event) => {
        e.preventDefault();
        msg.className = 'msg bad'; msg.textContent = ''; go.disabled = true;
        const { data, error } = await sb.auth.signInWithPassword({ email: email.value.trim(), password: pw.value });
        go.disabled = false;
        if (error) { msg.textContent = errText(error); return; }
        resolve(data.session!);
      },
    },
      h('label', null, t('email')), email,
      h('label', null, t('password')), pw,
      go);
    const pk = passkeysAvailable() ? h('div', null,
      h('div', { class: 'links' }, h('span', null, t('or'))),
      h('button', {
        type: 'button', class: 'go alt', onclick: async () => {
          msg.className = 'msg bad'; msg.textContent = '';
          const { data, error } = await sb.auth.signInWithPasskey();
          if (error || !data?.session) { msg.textContent = passkeyErr(error); return; }
          resolve(data.session);
        },
      }, t('passkeySignIn'))) : null;
    screen(root, t('signIn'), `${t('appName')}. ${t('signInSub')}`, form, pk,
      h('div', { class: 'links' }, h('span', null, t('byInvite')),
        h('button', {
          type: 'button', class: 'lnk', onclick: async () => {
            if (!email.value) { email.focus(); return; }
            await sb.auth.resetPasswordForEmail(email.value.trim(), { redirectTo: location.origin + location.pathname });
            msg.className = 'msg ok'; msg.textContent = t('resetSent');
          },
        }, t('forgot'))),
      msg);
    email.focus();
  });
  await guard(root);
  return got;
}

/** Checks the device in. A phone that was never used for the field app asks for the activation code first. */
async function guard(root: HTMLElement) {
  let r = await deviceGuard();
  while (r.needsCode) {
    await activatePhone(root);
    r = await deviceGuard();
  }
}

function activatePhone(root: HTMLElement): Promise<void> {
  return new Promise((resolve) => {
    const code = h('input', { inputmode: 'numeric', autocomplete: 'one-time-code', pattern: '[0-9]{6}', maxlength: 6, required: true });
    const msg = h('div', { class: 'msg bad' });
    const go = h('button', { class: 'go' }, t('activate'));
    screen(root, t('activateTitle'), t('activateSub'), h('form', {
      onsubmit: async (e: Event) => {
        e.preventDefault();
        go.disabled = true;
        const { data, error } = await sb.rpc('device_activate', { p_code: code.value.trim() });
        go.disabled = false;
        if (error) { msg.textContent = errText(error); code.select(); return; }
        if ((data as { ok?: boolean } | null)?.ok === false) { msg.textContent = t('endedElsewhere'); return; }
        toast(t('activated'));
        resolve();
      },
    }, h('label', null, t('activateCode')), code, go),
    msg,
    h('p', { class: 'xs mut' }, t('activateHelp')),
    h('button', { type: 'button', class: 'btn ghost sm', onclick: signOut }, t('signOut')));
    code.focus();
  });
}

function setPassword(root: HTMLElement): Promise<void> {
  return new Promise((resolve) => {
    const pw = h('input', { type: 'password', autocomplete: 'new-password', minlength: 10, required: true });
    const msg = h('div', { class: 'msg bad' });
    screen(root, t('setPassword'), null, h('form', {
      onsubmit: async (e: Event) => {
        e.preventDefault();
        const { error } = await sb.auth.updateUser({ password: pw.value });
        if (error) { msg.textContent = errText(error); return; }
        toast(t('saved'));
        resolve();
      },
    }, h('label', null, t('newPassword')), pw, h('button', { class: 'go' }, t('save'))), msg);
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
    const msg = h('div', { class: 'msg bad' });
    const back = onCancel ? h('div', { class: 'links' }, h('button', { type: 'button', class: 'lnk', onclick: () => { onCancel(); resolve(false); } }, '← ' + t('close'))) : null;
    const show = (factorId: string, qr?: string, secret?: string) => {
      screen(root, qr ? t('mfaSetup') : t('mfaTitle'), qr ? t('mfaScan') : t('mfaCode'),
        qr ? h('img', { src: qr, alt: 'QR', class: 'qr' }) : null,
        secret ? h('div', { class: 'key' }, t('mfaKey'), ' ', secret) : null,
        h('form', {
          onsubmit: async (e: Event) => {
            e.preventDefault();
            const { error } = await sb.auth.mfa.challengeAndVerify({ factorId, code: code.value.trim() });
            if (error) { msg.textContent = errText(error); return; }
            await sb.auth.refreshSession();
            toast(t('mfaOn'));
            resolve(true);
          },
        }, h('label', null, t('mfaCode')), code, h('button', { class: 'go' }, t('verify'))),
        msg, back);
      code.focus();
    };
    if (totp) { show(totp.id); return; }
    (async () => {
      // remove a half-finished enrolment, then start again
      for (const f of factors?.all ?? []) if (f.status === 'unverified') await sb.auth.mfa.unenroll({ factorId: f.id });
      const { data, error } = await sb.auth.mfa.enroll({ factorType: 'totp', friendlyName: 'Authenticator ' + new Date().toISOString().slice(0, 10) });
      if (error || !data) { msg.textContent = errText(error); screen(root, t('mfaSetup'), null, msg, back); return; }
      show(data.id, data.totp.qr_code, data.totp.secret);
    })();
  });
}

/** A plain message card, in the sign-in style. */
export function notice(root: HTMLElement, title: string, text: string, ...extra: Node[]) {
  screen(root, title, text, ...extra);
}

/** Saves a passkey on this phone for the signed-in person. Returns an error message, or '' when saved. */
export async function savePasskey(): Promise<string> {
  const { error } = await sb.auth.registerPasskey();
  return error ? passkeyErr(error) : '';
}

export async function signOut() {
  await sb.auth.signOut();
  location.reload();
}
