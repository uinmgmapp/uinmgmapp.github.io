import { passkeySignIn, preparePasskey } from './passkey';
import { sb, errText } from './supabase';
import { CONFIG } from './config';
import { h, mount, toast } from './ui';
import { t, toggleLang, lang } from './i18n';
import type { Session } from '@supabase/supabase-js';
import { isPhone } from './device';
import { deviceGuard, takeEndedNotice, appKind, checkinNow, deviceLabel } from './devices';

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
const PHONE_TEXT = {
  en: { title: 'Use the Field app on your phone', sub: 'On a phone, everything you need is in the Field app. The web platforms open on a computer or tablet.', go: 'Open the Field app' },
  th: { title: 'ใช้แอปภาคสนามบนโทรศัพท์', sub: 'บนโทรศัพท์ ทุกอย่างที่คุณต้องใช้อยู่ในแอปภาคสนาม ส่วนแพลตฟอร์มเว็บเปิดได้บนคอมพิวเตอร์หรือแท็บเล็ต', go: 'เปิดแอปภาคสนาม' },
};

/**
 * Phones use only the field app. On a phone, the web platforms show a pointer to the field app instead of signing in.
 * A web sign-in made earlier on this phone is ended; a field app sign-in (the same browser can share it) is left alone.
 * Invitation and reset links are passed on to the field app, so people can still set their password on a phone.
 */
async function phoneStop(root: HTMLElement, session: Session | null, fromLink: string | null): Promise<never> {
  const field = new URL('/field/', location.origin).href;
  if (fromLink === 'invite' || fromLink === 'recovery' || new URLSearchParams(location.hash.slice(1)).get('error_description')) {
    location.replace(field + (session ? `#type=${fromLink}` : location.hash));
    return new Promise<never>(() => {});
  }
  if (session) {
    try {
      const { data } = await sb.rpc('device_list');
      const here = ((data ?? []) as { kind: string; this_device: boolean }[]).find((d) => d.this_device);
      if (here?.kind === 'web') await sb.auth.signOut({ scope: 'local' });
    } catch { /* keep going: the page still stops here */ }
  }
  const tx = PHONE_TEXT[lang === 'th' ? 'th' : 'en'];
  screen(root, tx.title, tx.sub, h('button', { type: 'button', class: 'go', onclick: () => { location.href = field; } }, tx.go));
  return new Promise<never>(() => {});
}

/** The licence a platform's site needs, from its folder (Admin > App licences). The portal, Admin, field app and Employee portal need none. */
const SITE_LICENCE: Record<string, string> = { hr: 'hr', facility: 'facility', assets: 'assets', it: 'it', training: 'training', procurement: 'procurement',
  suppliers: 'suppliers', bizdev: 'bizdev', projects: 'projects' };
const LIC_TEXT = {
  en: { expTitle: 'This app\'s licence has expired', expSub: 'Your company\'s licence for this app has ended. Your data is kept. An admin can renew it in Admin > App licences.', title: 'This app is not licensed', sub: 'Your company has no active licence for this app. An admin can turn it on in Admin > App licences.', back: 'Back to the portal' },
  th: { expTitle: 'ไลเซนส์ของแอปนี้หมดอายุแล้ว', expSub: 'ไลเซนส์ของบริษัทสำหรับแอปนี้สิ้นสุดแล้ว ข้อมูลยังเก็บไว้ ผู้ดูแลระบบต่ออายุได้ที่ ผู้ดูแลระบบ > ไลเซนส์แอป', title: 'แอปนี้ยังไม่มีไลเซนส์', sub: 'บริษัทของคุณยังไม่มีไลเซนส์ที่ใช้งานได้สำหรับแอปนี้ ผู้ดูแลระบบเปิดได้ที่ ผู้ดูแลระบบ > ไลเซนส์แอป', back: 'กลับไปที่พอร์ทัล' },
};
async function licenceStop(root: HTMLElement): Promise<boolean> {
  const key = SITE_LICENCE[location.pathname.split('/').filter(Boolean)[0] ?? ''];
  if (!key) return false;
  const { data, error } = await sb.rpc('app_licence_state', { p_app: key });
  if (error || !data || data === 'ok') return false;
  const tx = LIC_TEXT[lang === 'th' ? 'th' : 'en'];
  screen(root, data === 'expired' ? tx.expTitle : tx.title, data === 'expired' ? tx.expSub : tx.sub, h('button', { type: 'button', class: 'go', onclick: () => { location.href = new URL('/', location.origin).href; } }, tx.back));
  return true;
}

/** Shows the sign-in screen, then stops on a site whose app is not licensed. */
export async function requireSession(root: HTMLElement): Promise<Session> {
  const s = await signedIn(root);
  if (await licenceStop(root)) return new Promise<Session>(() => {});
  await askSecondStep();
  return s;
}

/**
 * On a computer the second step is required to get in (user 2026-12-27): approve on my phone, or the authenticator code
 * (people who have not set one up are taken through setting it up). Closing it or failing signs out and returns to sign-in.
 */
async function askSecondStep() {
  if (isPhone() || appKind() !== 'web' || !navigator.onLine) return;
  if (await verified()) return;
  if (await ensureMfa()) return;
  sessionStorage.setItem('uinmgm-2fa-needed', '1');
  await sb.auth.signOut({ scope: 'local' });
  location.reload();
  await new Promise<void>(() => {});   // stop here: nothing behind it may load
}


// ---------- sign-in by employee ID (only while the HR app is on) and the setup QR for staff without email ----------
const ID_TEXT = {
  en: { emailOrId: 'Email or employee ID', wrong: 'Wrong ID or password.', askHr: 'Ask HR to reset your password. They will show you a setup QR to scan.',
    setupTitle: 'Set your password', setupSub: 'For {n}. You sign in with your employee ID {id} and this password.', pw2: 'Type it again',
    noMatch: 'The two passwords are not the same.', resetTitle: 'Choose a new password' },
  th: { emailOrId: 'อีเมลหรือรหัสพนักงาน', wrong: 'รหัสพนักงานหรือรหัสผ่านไม่ถูกต้อง', askHr: 'ติดต่อฝ่ายบุคคลเพื่อตั้งรหัสผ่านใหม่ ฝ่ายบุคคลจะแสดง QR ให้คุณสแกน',
    setupTitle: 'ตั้งรหัสผ่าน', setupSub: 'สำหรับ {n} คุณเข้าระบบด้วยรหัสพนักงาน {id} และรหัสผ่านนี้', pw2: 'พิมพ์อีกครั้ง',
    noMatch: 'รหัสผ่านทั้งสองช่องไม่ตรงกัน', resetTitle: 'ตั้งรหัสผ่านใหม่' },
};
const ix = (k: keyof typeof ID_TEXT.en) => ID_TEXT[lang === 'th' ? 'th' : 'en'][k];
const ID_KEY = 'uinmgm-id-signin';

async function staffAuth(body: Record<string, unknown>): Promise<{ ok: boolean; data: Record<string, unknown> }> {
  try {
    const r = await fetch(`${CONFIG.supabaseUrl}/functions/v1/staff-auth`, {
      method: 'POST', headers: { 'Content-Type': 'application/json', apikey: CONFIG.supabaseKey }, body: JSON.stringify(body) });
    const data = await r.json().catch(() => ({})) as Record<string, unknown>;
    return { ok: r.ok, data };
  } catch { return { ok: false, data: { error: t('offline') } }; }
}

async function useTokens(d: Record<string, unknown>): Promise<Session | null> {
  const { data, error } = await sb.auth.setSession({ access_token: String(d.access_token ?? ''), refresh_token: String(d.refresh_token ?? '') });
  return error ? null : data.session;
}

/** The setup QR that HR shows someone without email: set a password, then sign in. */
async function setupFromQr(root: HTMLElement, token: string): Promise<Session> {
  history.replaceState(null, '', location.pathname);   // the code works once: keep it out of the address bar
  const peek = await staffAuth({ mode: 'peek', token });
  return new Promise<Session>((resolve) => {
    const msg = h('div', { class: 'msg bad' }, peek.ok ? '' : String(peek.data.error ?? ''));
    const pw = h('input', { type: 'password', autocomplete: 'new-password', minlength: 10, required: true }) as HTMLInputElement;
    const pw2 = h('input', { type: 'password', autocomplete: 'new-password', minlength: 10, required: true }) as HTMLInputElement;
    const go = h('button', { class: 'go', type: 'submit' }, t('save')) as HTMLButtonElement;
    const name = String(peek.data.name ?? ''); const id = String(peek.data.employee_no ?? '');
    const form = peek.ok ? h('form', {
      onsubmit: async (e: Event) => {
        e.preventDefault();
        msg.textContent = '';
        if (pw.value !== pw2.value) { msg.textContent = ix('noMatch'); return; }
        go.disabled = true;
        const r = await staffAuth({ mode: 'redeem', token, password: pw.value });
        go.disabled = false;
        if (!r.ok) { msg.textContent = String(r.data.error ?? ''); return; }
        const s = await useTokens(r.data);
        if (!s) { location.reload(); return; }
        toast(t('saved'));
        resolve(s);
      },
    }, h('label', null, t('newPassword')), pw, h('label', null, ix('pw2')), pw2, go) : null;
    screen(root, peek.data.kind === 'reset' ? ix('resetTitle') : ix('setupTitle'), peek.ok ? ix('setupSub').replace('{n}', name).replace('{id}', id) : null, form, msg,
      peek.ok ? null : h('button', { type: 'button', class: 'go alt', onclick: () => location.reload() }, t('signIn')));
    pw.focus();
  });
}

async function signedIn(root: HTMLElement): Promise<Session> {
  const hash = new URLSearchParams(location.hash.slice(1));
  const fromLink = hash.get('type');            // invite | recovery | signup
  const linkError = hash.get('error_description');
  const setupToken = hash.get('setup');
  if (setupToken && /^[0-9a-f]{48}$/.test(setupToken)) {
    await sb.auth.signOut({ scope: 'local' });
    const s = await setupFromQr(root, setupToken);
    await guard(root);
    return s;
  }
  const { data: { session } } = await sb.auth.getSession();
  if (isPhone() && appKind() === 'web') return phoneStop(root, session, fromLink);
  if (session && (fromLink === 'invite' || fromLink === 'recovery')) {
    await setPassword(root);
    history.replaceState(null, '', location.pathname);
    await guard(root);
    return session;
  }
  if (session) { await guard(root); return session; }
  const endedHere = takeEndedNotice();
  const got = await new Promise<Session>((resolve) => {
    let idOn = localStorage.getItem(ID_KEY) === '1';
    const email = h('input', { type: idOn ? 'text' : 'email', autocomplete: 'username', autocapitalize: 'none', required: true }) as HTMLInputElement;
    const emailLbl = h('label', null, idOn ? ix('emailOrId') : t('email'));
    // HR on: the box also takes an employee ID (checked again each time, the answer kept for next time)
    void staffAuth({ mode: 'info' }).then((r) => {
      if (!r.ok) return;
      idOn = r.data.id_signin === true;
      localStorage.setItem(ID_KEY, idOn ? '1' : '0');
      email.type = idOn ? 'text' : 'email'; emailLbl.textContent = idOn ? ix('emailOrId') : t('email');
    });
    const pw = h('input', { type: 'password', autocomplete: 'current-password', required: true });
    const needed = sessionStorage.getItem('uinmgm-2fa-needed'); sessionStorage.removeItem('uinmgm-2fa-needed');
    const msg = h('div', { class: 'msg bad' }, linkError || (endedHere ? t('endedElsewhere') : needed ? t('mfaSignIn') : ''));
    const go = h('button', { class: 'go', type: 'submit' }, t('signIn'));
    const form = h('form', {
      onsubmit: async (e: Event) => {
        e.preventDefault();
        msg.className = 'msg bad'; msg.textContent = ''; go.disabled = true;
        const who = email.value.trim();
        if (idOn && !who.includes('@')) {
          const r = await staffAuth({ mode: 'signin', ident: who, password: pw.value });
          const s = r.ok ? await useTokens(r.data) : null;
          go.disabled = false;
          if (!s) { msg.textContent = String(r.data.error ?? ix('wrong')); return; }
          resolve(s);
          return;
        }
        const { data, error } = await sb.auth.signInWithPassword({ email: who, password: pw.value });
        go.disabled = false;
        if (error) { msg.textContent = idOn && /invalid login/i.test(error.message) ? ix('wrong') : errText(error); return; }
        resolve(data.session!);
      },
    },
      emailLbl, email,
      h('label', null, t('password')), pw,
      go);
    if (passkeysAvailable()) preparePasskey();   // so Face ID opens on the first tap
    const pk = passkeysAvailable() ? h('div', null,
      h('div', { class: 'links' }, h('span', null, t('or'))),
      h('button', {
        type: 'button', class: 'go alt', onclick: async () => {
          msg.className = 'msg bad'; msg.textContent = '';
          const { data, error } = await passkeySignIn();
          if (error || !data?.session) { msg.textContent = passkeyErr(error); return; }
          resolve(data.session);
        },
      }, t('passkeySignIn'))) : null;
    screen(root, t('signIn'), `${t('appName')}. ${t('signInSub')}`, form, pk,
      h('div', { class: 'links' }, h('span', null, t('byInvite')),
        h('button', {
          type: 'button', class: 'lnk', onclick: async () => {
            if (!email.value) { email.focus(); return; }
            if (idOn && !email.value.includes('@')) { msg.className = 'msg ok'; msg.textContent = ix('askHr'); return; }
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
  await accountCheck(root);
  let r = await deviceGuard();
  while (r.needsCode) {
    await activatePhone(root);
    r = await deviceGuard();
  }
}

const SETUP_TEXT = {
  en: {
    suspTitle: 'Your company\'s account is suspended', suspSub: 'Nobody in your company can use the workplace right now. Your data is kept. Your admin can contact uinmgm to turn it back on.',
    delTitle: 'Your company is being deleted', delSub: 'Workplace closes for good on {d}, {n} days from now.', delToday: 'Workplace closes for good today.',
    delAsk: 'Ask to restore', delAsked: 'You asked to restore it on {d}. uinmgm will turn Workplace back on.', delAskedNow: 'Restore requested. uinmgm will turn Workplace back on.',
    delAdminOnly: 'Only your admin can ask to restore it, from a computer.',
    backTitle: 'This is an App Backend login', backSub: 'App Backend logins can\'t open Workplace. Sign out, then sign in with your employee login.',
    noLinkTitle: 'Your login isn\'t linked to an employee yet', noLinkSub: 'Ask your admin to invite you from Users Management, then sign in with the email they used.',
    phoneTitle: 'Finish setup on a computer', phoneSub: 'This system isn\'t set up yet. Sign in to Workplace on a computer to set it up, then use the field app.',
    title: 'Set up your workplace', sub: 'Nobody has set up this system yet. As the first person in, you set it up and become its Admin.',
    step: 'Step', of: 'of', next: 'Next', back: 'Back', finish: 'Finish setup',
    codeT: 'Setup code', codeS: 'Someone with access to the Supabase project can read it in Table editor > app.setup, column code.', codeL: 'Setup code',
    mfaT: 'Second step', mfaS: 'Set up an authenticator app. You\'ll use its code each time you sign in on a computer.', mfaGo: 'Set up authenticator', mfaDone: 'Second step is set up.', mfaFail: 'The second step wasn\'t finished. Try again.',
    meT: 'Your details', meS: 'This becomes your employee record. Your work email comes from this login:', meName: 'Full name', meTh: 'Full name in Thai (optional)', meNo: 'Employee ID (optional)', mePos: 'Position (optional)', mePhone: 'Phone (optional)',
    need: 'Fill in the fields that aren\'t optional.', done: 'Setup is done. You\'re the Admin. Add apps in Admin > Marketplace.',
  },
  th: {
    suspTitle: 'บัญชีของบริษัทถูกระงับชั่วคราว', suspSub: 'ตอนนี้ทุกคนในบริษัทยังใช้งานระบบไม่ได้ ข้อมูลยังเก็บไว้ครบ ผู้ดูแลระบบของบริษัทติดต่อ uinmgm เพื่อเปิดใช้งานอีกครั้งได้',
    delTitle: 'บริษัทของคุณกำลังจะถูกลบ', delSub: 'Workplace จะปิดถาวรในวันที่ {d} อีก {n} วัน', delToday: 'Workplace จะปิดถาวรภายในวันนี้',
    delAsk: 'ขอเปิดใช้งานคืน', delAsked: 'คุณขอเปิดใช้งานคืนเมื่อ {d} แล้ว uinmgm จะเปิด Workplace ให้อีกครั้ง', delAskedNow: 'ส่งคำขอแล้ว uinmgm จะเปิด Workplace ให้อีกครั้ง',
    delAdminOnly: 'เฉพาะผู้ดูแลระบบของบริษัทที่ขอเปิดใช้งานคืนได้ จากคอมพิวเตอร์',
    backTitle: 'นี่คือบัญชีของ App Backend', backSub: 'บัญชีของ App Backend ใช้เข้า Workplace ไม่ได้ กรุณาออกจากระบบ แล้วเข้าสู่ระบบด้วยบัญชีพนักงานของคุณ',
    noLinkTitle: 'บัญชีนี้ยังไม่ได้เชื่อมกับพนักงาน', noLinkSub: 'ขอให้ผู้ดูแลระบบเชิญคุณจากการจัดการผู้ใช้ แล้วเข้าสู่ระบบด้วยอีเมลที่ใช้เชิญ',
    phoneTitle: 'ตั้งค่าระบบบนคอมพิวเตอร์ก่อน', phoneSub: 'ระบบนี้ยังไม่ได้ตั้งค่า เข้าสู่ระบบ Workplace บนคอมพิวเตอร์เพื่อตั้งค่า แล้วจึงใช้แอปภาคสนาม',
    title: 'ตั้งค่าที่ทำงานของคุณ', sub: 'ยังไม่มีใครตั้งค่าระบบนี้ คุณเป็นคนแรกที่เข้ามา จึงเป็นผู้ตั้งค่าและเป็นผู้ดูแลระบบ',
    step: 'ขั้นที่', of: 'จาก', next: 'ถัดไป', back: 'ย้อนกลับ', finish: 'ตั้งค่าให้เสร็จ',
    codeT: 'รหัสตั้งค่า', codeS: 'ผู้ที่เข้าถึงโปรเจกต์ Supabase อ่านได้ที่ Table editor > app.setup คอลัมน์ code', codeL: 'รหัสตั้งค่า',
    mfaT: 'การยืนยันขั้นที่สอง', mfaS: 'ตั้งค่าแอปยืนยันตัวตน คุณจะใช้รหัสจากแอปทุกครั้งที่เข้าสู่ระบบบนคอมพิวเตอร์', mfaGo: 'ตั้งค่าแอปยืนยันตัวตน', mfaDone: 'ตั้งค่าขั้นที่สองแล้ว', mfaFail: 'ยังไม่ได้ทำขั้นที่สองให้เสร็จ ลองอีกครั้ง',
    meT: 'ข้อมูลของคุณ', meS: 'ข้อมูลนี้จะเป็นประวัติพนักงานของคุณ อีเมลงานมาจากบัญชีที่เข้าสู่ระบบ:', meName: 'ชื่อ-นามสกุล', meTh: 'ชื่อ-นามสกุลภาษาไทย (ไม่บังคับ)', meNo: 'รหัสพนักงาน (ไม่บังคับ)', mePos: 'ตำแหน่ง (ไม่บังคับ)', mePhone: 'โทรศัพท์ (ไม่บังคับ)',
    need: 'กรอกช่องที่ไม่ได้ระบุว่าไม่บังคับให้ครบ', done: 'ตั้งค่าเสร็จแล้ว คุณเป็นผู้ดูแลระบบ เพิ่มแอปได้ที่ ผู้ดูแลระบบ > มาร์เก็ตเพลส',
  },
};
type SetupState = { linked: boolean; open?: boolean; email?: string; backend?: boolean };

/**
 * A login with no employee record. While the system has never been set up (no employee has a working login),
 * the first person on a computer goes through first-run setup and becomes Admin; anyone else is told to ask for an invite.
 */
async function accountCheck(root: HTMLElement) {
  if (!navigator.onLine) return;
  const ts = await sb.rpc('tenant_state');
  const tsd = ts.data as { status?: string; delete_on?: string; restore_asked_at?: string; can_restore?: boolean } | null;
  const tst = tsd?.status;
  if (!ts.error && tst === 'deleting' && tsd) {
    const tx = SETUP_TEXT[lang === 'th' ? 'th' : 'en'];
    const day = (iso?: string) => iso ? new Date(iso).toLocaleDateString(lang === 'th' ? 'th-TH' : 'en-GB', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'Asia/Bangkok' }) : '';
    const left = Math.max(0, Math.ceil((new Date(tsd.delete_on ?? Date.now()).getTime() - Date.now()) / 86400e3));
    const note = h('p', { class: 'xs' }, tsd.restore_asked_at ? tx.delAsked.replace('{d}', day(tsd.restore_asked_at)) : tsd.can_restore && !isPhone() ? '' : tx.delAdminOnly);
    const ask = tsd.can_restore && !isPhone() && !tsd.restore_asked_at ? h('button', { type: 'button', class: 'go', onclick: async (e: Event) => {
      const b = e.currentTarget as HTMLButtonElement;
      if (!(await ensureMfa())) return;
      b.disabled = true;
      const { error: er } = await sb.rpc('org_restore_ask');
      if (er) { b.disabled = false; toast(errText(er), 'err'); return; }
      b.remove(); note.textContent = tx.delAskedNow;
    } }, tx.delAsk) : null;
    screen(root, tx.delTitle, left === 0 ? tx.delToday : tx.delSub.replace('{d}', day(tsd.delete_on)).replace('{n}', String(left)), note, ask,
      h('button', { type: 'button', class: ask ? 'lnk' : 'go', onclick: signOut }, t('signOut')));
    await new Promise<void>(() => {});
  }
  if (!ts.error && tst && tst !== 'active') {
    const tx = SETUP_TEXT[lang === 'th' ? 'th' : 'en'];
    screen(root, tx.suspTitle, tx.suspSub, h('button', { type: 'button', class: 'go', onclick: signOut }, t('signOut')));
    await new Promise<void>(() => {});
  }
  const { data, error } = await sb.rpc('setup_state');
  if (error || !data) return;
  const st = data as SetupState;
  if (st.linked) return;
  const tx = SETUP_TEXT[lang === 'th' ? 'th' : 'en'];
  if (st.backend) {
    screen(root, tx.backTitle, tx.backSub, h('button', { type: 'button', class: 'go', onclick: signOut }, t('signOut')));
    await new Promise<void>(() => {});
  }
  if (st.open && !isPhone() && appKind() === 'web') { await firstRun(root, st); return; }
  screen(root, st.open ? tx.phoneTitle : tx.noLinkTitle, st.open ? tx.phoneSub : tx.noLinkSub,
    h('button', { type: 'button', class: 'go', onclick: signOut }, t('signOut')));
  await new Promise<void>(() => {});
}

function firstRun(root: HTMLElement, st: SetupState): Promise<void> {
  const tx = SETUP_TEXT[lang === 'th' ? 'th' : 'en'];
  const inp = (attrs: Record<string, unknown> = {}) => h('input', attrs) as HTMLInputElement;
  const f = {
    code: inp({ autocomplete: 'off', autocapitalize: 'characters', placeholder: 'XXXX-XXXX-XXXX' }),
    meName: inp({ autocomplete: 'name' }), meTh: inp(), meNo: inp(), mePos: inp(), mePhone: inp({ inputmode: 'tel', autocomplete: 'tel' }),
  };
  const lab = (text: string, el: HTMLElement) => [h('label', null, text), el];
  let step = 0;
  return new Promise((resolve) => {
    const msg = h('div', { class: 'msg bad' });
    const steps: { title: string; sub: string; body: () => Node[]; next: () => Promise<boolean> }[] = [
      { title: tx.codeT, sub: tx.codeS, body: () => lab(tx.codeL, f.code), next: async () => {
        if (!f.code.value.trim()) { msg.textContent = tx.need; return false; }
        const { data, error } = await sb.rpc('setup_check_code', { p_code: f.code.value });
        if (error) { msg.textContent = errText(error); return false; }
        const r = data as { ok: boolean; msg?: string };
        if (!r.ok) { msg.textContent = r.msg ?? ''; return false; }
        return true;
      } },
      { title: tx.mfaT, sub: tx.mfaS, body: () => [h('div', { class: 'mfaInfo' })], next: async () => {
        if (await verified()) return true;
        const ok = await ensureMfa(undefined, undefined, { noPhone: true });
        if (!ok) { msg.textContent = tx.mfaFail; return false; }
        return true;
      } },
      { title: tx.meT, sub: `${tx.meS} ${st.email ?? ''}`, body: () => [...lab(tx.meName, f.meName), ...lab(tx.meTh, f.meTh), ...lab(tx.meNo, f.meNo),
        ...lab(tx.mePos, f.mePos), ...lab(tx.mePhone, f.mePhone)], next: async () => {
        if (!f.meName.value.trim()) { msg.textContent = tx.need; return false; }
        const v = (el: HTMLInputElement) => el.value.trim();
        const { data, error } = await sb.rpc('setup_finish', {
          p_code: f.code.value,
          p_me: { full_name: v(f.meName), full_name_th: v(f.meTh), employee_no: v(f.meNo), position: v(f.mePos), phone: v(f.mePhone) },
        });
        if (error) { msg.textContent = errText(error); return false; }
        const r = data as { ok: boolean; msg?: string };
        if (!r.ok) { msg.textContent = r.msg ?? ''; step = 0; return false; }
        return true;
      } },
    ];
    const draw = () => {
      const s = steps[step];
      msg.textContent = msg.textContent || '';
      const go = h('button', { class: 'go', type: 'submit' }, step === steps.length - 1 ? tx.finish : tx.next) as HTMLButtonElement;
      const form = h('form', {
        onsubmit: async (e: Event) => {
          e.preventDefault();
          msg.textContent = ''; go.disabled = true;
          const ok = await s.next().catch((err) => { msg.textContent = errText(err); return false; });
          go.disabled = false;
          if (!ok) { draw(); return; }
          if (step === steps.length - 1) { toast(tx.done); resolve(); return; }
          step += 1; draw();
        },
      }, h('h2', null, `${tx.step} ${step + 1} ${tx.of} ${steps.length}: ${s.title}`), h('p', { class: 'sm mut' }, s.sub), ...s.body(), go);
      screen(root, tx.title, tx.sub, form,
        h('div', { class: 'links' },
          step > 0 ? h('button', { type: 'button', class: 'lnk', onclick: () => { msg.textContent = ''; step -= 1; draw(); } }, tx.back) : h('span'),
          h('button', { type: 'button', class: 'lnk', onclick: signOut }, t('signOut'))),
        msg);
      (form.querySelector('input') as HTMLInputElement | null)?.focus();
    };
    draw();
  });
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
        const res = data as { ok?: boolean; refused?: boolean; message?: string } | null;
        if (res?.refused) { msg.textContent = res.message ?? ''; code.value = ''; return; }
        if (res?.ok === false) { msg.textContent = t('endedElsewhere'); return; }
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
/** True when this sign-in already counts as two-step: the authenticator code, or a passkey (Face ID, fingerprint or the phone's PIN). */
/** True when this sign-in already counts as two-step (code, passkey, or approved on the phone). */
export async function stepOk(): Promise<boolean> { return verified(); }

async function verified(): Promise<boolean> {
  if ((await aal()).current === 'aal2') return true;
  const { data } = await sb.auth.getSession();
  const tok = data.session?.access_token;
  if (!tok) return false;
  try {
    const claims = JSON.parse(atob(tok.split('.')[1].replace(/-/g, '+').replace(/_/g, '/'))) as { amr?: { method?: string }[] };
    if ((claims.amr ?? []).some((a) => a.method === 'passkey')) return true;
  } catch { /* fall through */ }
  // a phone approval for this sign-in is known only to the server
  if (!navigator.onLine) return false;
  const { data: ok } = await sb.rpc('step_ok');
  return ok === true;
}

/**
 * On a computer: "Approve on my phone". Shows a 2-digit number; the field app on the person's registered phone shows
 * three numbers, they pick this one and confirm with Face ID or fingerprint. Calls done(true) once approved.
 */
function phoneApproveBlock(done: (ok: boolean) => void): HTMLElement | null {
  if (isPhone() || !navigator.onLine) return null;
  const box = h('div', { class: 'pkstep' });
  let timer = 0;
  const stop = () => { if (timer) window.clearInterval(timer); timer = 0; };
  const start = async () => {
    stop();
    const { data, error } = await sb.rpc('approval_request', { p_label: deviceLabel() });
    if (error || !data) { box.replaceChildren(btn, h('div', { class: 'msg' }, errText(error))); return; }
    const req = data as { id: string; code: number; expires_at: string };
    const left = h('span', { class: 'xs mut' });
    box.replaceChildren(
      h('div', { class: 'sm' }, t('approveOnPhoneHelp')),
      h('div', { class: 'apcode', 'aria-label': String(req.code) }, String(req.code)), left);
    const tick = async () => {
      if (!box.isConnected) { stop(); return; }
      const secs = Math.max(0, Math.round((new Date(req.expires_at).getTime() - Date.now()) / 1000));
      left.textContent = `${t('approveExpires')} ${secs}s`;
      const { data: st } = await sb.rpc('approval_status', { p_id: req.id });
      if (st === 'approved') { stop(); done(true); return; }
      if (st === 'denied' || st === 'wrong' || st === 'expired' || secs === 0) {
        stop();
        box.replaceChildren(h('div', { class: 'msg' }, st === 'denied' ? t('approveDenied') : st === 'wrong' ? t('approveWrong') : t('approveExpired')), btn);
      }
    };
    timer = window.setInterval(tick, 2000);
    void tick();
  };
  const btn = h('button', { type: 'button', class: 'btn p', onclick: start }, t('approveOnPhone'));
  box.append(btn, h('div', { class: 'or' }, t('or')));
  // Admin > Devices can turn this off; then only the code shows
  box.hidden = true;
  void sb.rpc('device_policy').then(({ data }) => { box.hidden = (data as { phone_approval?: boolean } | null)?.phone_approval === false; });
  return box;
}

export async function ensureMfa(_root?: HTMLElement, _onCancel?: () => void, opts: { noPhone?: boolean } = {}): Promise<boolean> {
  if (await verified()) return true;
  const { data: factors } = await sb.auth.mfa.listFactors();
  const totp = factors?.totp?.find((f) => f.status === 'verified');
  // a pop-up of its own, so it opens on top of any sheet the person is filling in (that sheet stays as it was)
  return new Promise((resolve) => {
    const dlg = h('dialog', { class: 'sheet mfa' });
    let done = false;
    const finish = (ok: boolean) => { if (done) return; done = true; dlg.close(); dlg.remove(); resolve(ok); };
    dlg.addEventListener('cancel', (e) => { e.preventDefault(); finish(false); });
    const code = h('input', { inputmode: 'numeric', autocomplete: 'one-time-code', pattern: '[0-9]{6}', maxlength: 6, required: true });
    const msg = h('div', { class: 'msg bad' });
    const body = h('div', { class: 'bd' });
    // on a phone, Face ID or fingerprint first (as at sign-in); the code stays below as the fallback
    const pkMsg = h('div', { class: 'msg' });
    if (passkeysAvailable()) preparePasskey();   // so Face ID opens on the first tap
    const pk = !passkeysAvailable() ? (opts.noPhone ? null : phoneApproveBlock((ok) => finish(ok))) : h('div', { class: 'pkstep' },
      h('button', { type: 'button', class: 'btn p', onclick: async () => {
        pkMsg.textContent = '';
        const before = (await sb.auth.getSession()).data.session?.user.id;
        const { data, error } = await passkeySignIn();
        if (error || !data?.session) { pkMsg.textContent = passkeyErr(error); return; }
        if (data.session.user.id !== before) { await sb.auth.signOut({ scope: 'local' }); location.reload(); return; }
        await checkinNow().catch(() => undefined);
        finish(true);
      } }, t('mfaPasskey')), pkMsg,
      h('div', { class: 'or' }, t('or')));
    const show = (factorId: string, qr?: string, secret?: string) => {
      body.replaceChildren(...[
        h('p', { class: 'sm' }, qr ? t('mfaScan') : t('mfaCode')),
        qr ? h('img', { src: qr, alt: 'QR', class: 'qr' }) : null,
        secret ? h('div', { class: 'key' }, t('mfaKey'), ' ', secret) : null,
        h('label', null, t('mfaCode')), code, msg].filter(Boolean) as Node[]);
      form.onsubmit = async (e: Event) => {
        e.preventDefault();
        const { error } = await sb.auth.mfa.challengeAndVerify({ factorId, code: code.value.trim() });
        if (error) { msg.textContent = errText(error); return; }
        await sb.auth.refreshSession();
        toast(t('mfaOn'));
        finish(true);
      };
      code.focus();
    };
    const form = h('form', null,
      h('div', { class: 'hd' }, h('h2', null, totp ? t('mfaTitle') : t('mfaSetup')),
        h('button', { type: 'button', class: 'btn ghost sm', onclick: () => finish(false), 'aria-label': t('close') }, '✕')),
      pk, body,
      h('div', { class: 'ft' }, h('button', { class: pk ? 'btn' : 'btn p', type: 'submit' }, t('verify')), h('button', { type: 'button', class: 'btn', onclick: () => finish(false) }, t('close'))));
    dlg.appendChild(form);
    document.body.appendChild(dlg);
    dlg.showModal();
    if (totp) { show(totp.id); return; }
    (async () => {
      // remove a half-finished enrolment, then start again
      for (const f of factors?.all ?? []) if (f.status === 'unverified') await sb.auth.mfa.unenroll({ factorId: f.id });
      const { data, error } = await sb.auth.mfa.enroll({ factorType: 'totp', friendlyName: 'Authenticator ' + new Date().toISOString().slice(0, 10) });
      if (error || !data) { msg.textContent = errText(error); body.replaceChildren(msg); return; }
      show(data.id, data.totp.qr_code, data.totp.secret);
    })();
  });
}

/** The phone's own Face ID or fingerprint check with the saved passkey, for when there is no signal. */
export async function localPasskeyCheck(): Promise<boolean> {
  try {
    const cred = await navigator.credentials.get({ publicKey: {
      challenge: crypto.getRandomValues(new Uint8Array(32)), rpId: location.hostname,
      userVerification: 'required', timeout: 60_000,
    } }) as PublicKeyCredential | null;
    const flags = cred ? new Uint8Array((cred.response as AuthenticatorAssertionResponse).authenticatorData)[32] : 0;
    return !!cred && (flags & 0x04) !== 0;   // the user-verified flag
  } catch { return false; }
}

/**
 * Asks the person to prove it's them right now, every time, even when the sign-in already counts as two-step:
 * Face ID or fingerprint (passkey) first on a phone, the authenticator code as the fallback.
 * Resolves true when confirmed.
 */
export async function confirmItsYou(opts: { local?: boolean } = {}): Promise<boolean> {
  // local: the phone checks Face ID or fingerprint against the saved passkey itself (no new sign-in, works without signal);
  // for things only shown on the phone, like the ID card. Nothing is sent to the server, so it never stands in for a server step.
  if (opts.local && passkeysAvailable() && await localPasskeyCheck()) return true;
  if (!navigator.onLine) { toast(t('offline'), 'err'); return false; }
  const { data: factors } = await sb.auth.mfa.listFactors();
  const totp = factors?.totp?.find((f) => f.status === 'verified');
  if (!totp && !passkeysAvailable() && isPhone()) return ensureMfa();   // nothing set up yet: set up the authenticator (that counts as fresh)
  return new Promise((resolve) => {
    const dlg = h('dialog', { class: 'sheet mfa' });
    let done = false;
    const finish = (ok: boolean) => { if (done) return; done = true; dlg.close(); dlg.remove(); resolve(ok); };
    dlg.addEventListener('cancel', (e) => { e.preventDefault(); finish(false); });
    const msg = h('div', { class: 'msg' });
    const code = h('input', { inputmode: 'numeric', autocomplete: 'one-time-code', pattern: '[0-9]{6}', maxlength: 6, required: true });
    if (passkeysAvailable()) preparePasskey();   // so Face ID opens on the first tap
    const pk = !passkeysAvailable() ? phoneApproveBlock((ok) => finish(ok)) : h('div', { class: 'pkstep' },
      h('button', { type: 'button', class: 'btn p', onclick: async () => {
        msg.textContent = '';
        const before = (await sb.auth.getSession()).data.session?.user.id;
        const { data, error } = await passkeySignIn();
        if (error || !data?.session) { msg.textContent = passkeyErr(error); return; }
        if (data.session.user.id !== before) { await sb.auth.signOut({ scope: 'local' }); location.reload(); return; }
        await checkinNow().catch(() => undefined);
        finish(true);
      } }, t('mfaPasskey')),
      totp ? h('div', { class: 'or' }, t('or')) : null);
    const form = h('form', { onsubmit: async (e: Event) => {
      e.preventDefault();
      if (!totp) return;
      const { error } = await sb.auth.mfa.challengeAndVerify({ factorId: totp.id, code: code.value.trim() });
      if (error) { msg.textContent = errText(error); return; }
      await sb.auth.refreshSession();
      finish(true);
    } },
      h('div', { class: 'hd' }, h('h2', null, t('confirmYou')),
        h('button', { type: 'button', class: 'btn ghost sm', onclick: () => finish(false), 'aria-label': t('close') }, '✕')),
      pk,
      h('div', { class: 'bd' }, ...(totp ? [h('label', null, t('mfaCode')), code] : []), msg),
      h('div', { class: 'ft' }, totp ? h('button', { class: pk ? 'btn' : 'btn p', type: 'submit' }, t('verify')) : null,
        h('button', { type: 'button', class: 'btn', onclick: () => finish(false) }, t('close'))));
    dlg.appendChild(form);
    document.body.appendChild(dlg);
    dlg.showModal();
    if (!pk) code.focus();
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
  // this device only: the default ends every sign-in of the account, which signed the phone out when signing out on a computer
  await sb.auth.signOut({ scope: 'local' });
  location.reload();
}
