import { sb } from './supabase';

/** Which app this is, for the one-session limits: the field app on a phone, or any other app. */
export const appKind = (): 'web' | 'field' => (location.pathname.includes('/field/') ? 'field' : 'web');

/** A short name for this device, like "iPhone · Safari" or "Windows · Edge". */
export function deviceLabel() {
  const ua = navigator.userAgent;
  const os = /iPhone/.test(ua) ? 'iPhone' : /iPad|Macintosh.*Mobile/.test(ua) ? 'iPad' : /Android/.test(ua) ? 'Android'
    : /Windows/.test(ua) ? 'Windows' : /Mac OS X/.test(ua) ? 'Mac' : /CrOS/.test(ua) ? 'Chromebook' : /Linux/.test(ua) ? 'Linux' : 'Device';
  const br = /Edg\//.test(ua) ? 'Edge' : /SamsungBrowser/.test(ua) ? 'Samsung Internet' : /Firefox|FxiOS/.test(ua) ? 'Firefox'
    : /CriOS|Chrome\//.test(ua) ? 'Chrome' : /Safari\//.test(ua) ? 'Safari' : 'Browser';
  const app = matchMedia('(display-mode: standalone)').matches ? ' (app)' : '';
  return `${os} · ${br}${app}`;
}

function deviceKey() {
  let k = localStorage.getItem('uinmgm-device');
  if (!k) { k = crypto.randomUUID(); localStorage.setItem('uinmgm-device', k); }
  return k;
}

const ENDED = 'uinmgm-session-ended';
/** True once, after this device was signed out because of a newer sign-in or by an admin. */
export function takeEndedNotice() {
  const v = localStorage.getItem(ENDED);
  if (v) localStorage.removeItem(ENDED);
  return Boolean(v);
}

async function ended() {
  localStorage.setItem(ENDED, '1');
  try { await sb.auth.signOut({ scope: 'local' }); } catch { /* already gone */ }
  location.reload();
}

/** After a new sign-in on this same device (a passkey check for an approval), register the new session in place of the old one. */
export async function checkinNow() {
  await sb.rpc('device_checkin', { p_kind: appKind(), p_label: deviceLabel(), p_device: deviceKey() });
}

let watching = false;
/**
 * Registers this session as a device and keeps checking that it is still live.
 * A newer sign-in elsewhere, or an admin, ends it; then this device signs out.
 * Offline, nothing is checked and the app keeps working.
 */
export async function deviceGuard(): Promise<{ needsCode: boolean }> {
  if (!navigator.onLine) return { needsCode: false };
  let needsCode = false;
  try {
    const { data, error } = await sb.rpc('device_checkin', { p_kind: appKind(), p_label: deviceLabel(), p_device: deviceKey() });
    if (!error && data && (data as { ok?: boolean }).ok === false) { await ended(); return { needsCode: false }; }
    needsCode = Boolean(!error && (data as { needs_code?: boolean } | null)?.needs_code);
  } catch { /* network: try again later */ }
  if (needsCode) return { needsCode };
  if (watching) return { needsCode: false };
  watching = true;
  const check = async () => {
    if (!navigator.onLine || document.hidden) return;
    const { data: s } = await sb.auth.getSession();
    if (!s.session) return;
    const { data, error } = await sb.rpc('device_alive');
    if (!error && data === false) await ended();
  };
  setInterval(check, 60_000);
  document.addEventListener('visibilitychange', () => { if (!document.hidden) check(); });
  return { needsCode: false };
}
