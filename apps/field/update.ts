// Keeps the field app current: when the person comes back to it, look for a newer published version
// and load it, but only while nothing is open (no job, form, lesson or sheet), so no work is interrupted.
// Actions waiting to send are kept on the phone (outbox) and go out after the reload as usual.

const current = () => document.querySelector<HTMLScriptElement>('script[type="module"][src*="/static/field-"]')?.getAttribute('src') ?? null;
let lastCheck = 0;
let ready = false;
export const updateReady = () => ready;

/** True when a newer copy of the app is published than the one running now. Checks at most every 2 minutes. */
export async function newerPublished(force = false): Promise<boolean> {
  if (ready) return true;
  if (!force && Date.now() - lastCheck < 120_000) return false;
  lastCheck = Date.now();
  const mine = current();
  if (!mine || !navigator.onLine) return false;
  try {
    const r = await fetch(`${location.pathname}?v=${Date.now()}`, { cache: 'no-store', credentials: 'same-origin' });
    if (!r.ok) return false;
    const m = /<script[^>]+src="([^"]*\/static\/field-[^"]+\.js)"/.exec(await r.text());
    ready = Boolean(m && m[1] !== mine);
    if (ready) (await navigator.serviceWorker?.getRegistration?.())?.update().catch(() => {});
  } catch { return false; }
  return ready;
}

const VIEW_KEY = 'field.resume_view';
/** Reload into the newest version, coming back to the same tab. */
export function reloadInto(view: string) {
  try { sessionStorage.setItem(VIEW_KEY, view); } catch { /* fine */ }
  location.reload();
}
/** The tab to show after an update reload, once. */
export function resumeView(): string | null {
  try { const v = sessionStorage.getItem(VIEW_KEY); sessionStorage.removeItem(VIEW_KEY); return v; } catch { return null; }
}
