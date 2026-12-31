import { createClient } from '@supabase/supabase-js';
import { CONFIG } from './config';

// Never run inside another site's frame (clickjacking). GitHub Pages cannot send a "do not frame" header,
// and browsers ignore that rule in a page tag, so the page stops itself. Our own pages may frame each other.
// Every app loads this file before anything else runs, so a throw here stops the whole app.
function framedByOtherSite(): boolean {
  if (window.top === window.self) return false;
  try { return window.top!.location.origin !== location.origin; } catch { return true; }
}
if (framedByOtherSite()) {
  const a = document.createElement('a');
  a.href = location.href; a.target = '_top'; a.rel = 'noopener';
  a.textContent = 'Open this page in its own window';
  document.body.replaceChildren(a);
  throw new Error('Stopped: this page was opened inside another site.');
}

export const sb = createClient(CONFIG.supabaseUrl, CONFIG.supabaseKey, {
  auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
});

export type Whoami = {
  user_id: string;
  aal: 'aal1' | 'aal2';
  owner_claimed: boolean;
  employee: null | {
    id: string; full_name: string; full_name_th: string | null; email: string;
    employee_no: string | null; position: string | null; unit_id: string | null; status: string;
  };
  access: Record<string, string>;
  reports: number;
  /** Apps with a valid licence (Admin > App licences). Missing on an old server: treat everything as licensed. */
  apps?: string[];
  /** Admin > Field app > Enable Field App */
  field_on?: boolean;
  /** Apps whose licence has passed its end date: shown greyed out, not openable. Turned-off apps are in neither list. */
  apps_expired?: string[];
  /** The plan of each app that is on (free, trial, standard, enterprise). */
  plans?: Record<string, string>;
  /** Features the Free plan leaves out right now, as app.feature (e.g. assets.counts). */
  plan_off?: string[];
  /** Rights per platform, for platforms that check rights (Admin > Users Management > Roles & rights). */
  rights?: Record<string, string[]>;
  /** The person's own role, when an admin gave them one. */
  role?: { id: string; name: string } | null;
};

/** May this person do this activity? Admins may do everything. A platform that does not check rights yet
 *  falls back to "has a role there", which is how it worked before. */
export function can(me: Whoami, platform: string, right: string): boolean {
  if (me.access.admin) return true;
  const r = me.rights?.[platform];
  return r ? r.includes(right) : Boolean(me.access[platform]);
}

export async function whoami(): Promise<Whoami> {
  const { data, error } = await sb.rpc('whoami');
  if (error) throw error;
  return data as Whoami;
}

/** A readable message from a Supabase or network error. */
export function errText(e: unknown): string {
  if (!e) return '';
  if (typeof e === 'string') return e;
  const m = (e as { message?: string }).message;
  return m || String(e);
}

/** True when the error came from the network rather than from a database rule. */
export function isNetworkError(e: unknown): boolean {
  const m = errText(e).toLowerCase();
  return !navigator.onLine || m.includes('failed to fetch') || m.includes('networkerror') || m.includes('load failed') || m.includes('timeout');
}

/** Which app keeps each kind of shared data right now (the first app in its order that is on). Others show it read-only. */
export type OwnerKey = 'sites' | 'units' | 'people' | 'suppliers' | 'assets' | 'documents' | 'purchase' | 'stock' | 'pm' | 'customers' | 'projects' | 'systems';
let ownersP: Promise<Record<OwnerKey, string>> | null = null;
export function owners(): Promise<Record<OwnerKey, string>> {
  ownersP ??= Promise.resolve(sb.rpc('owners')).then(({ data }) => (data ?? {}) as Record<OwnerKey, string>).catch(() => ({} as Record<OwnerKey, string>));
  return ownersP;
}
const APP_NAMES: Record<string, [string, string]> = {
  hr: ['HR', 'บุคคล (HR)'], admin: ['Admin', 'ผู้ดูแลระบบ'], facility: ['Facility', 'อาคารสถานที่'], assets: ['Assets', 'ทรัพย์สิน'], it: ['IT', 'ไอที'],
  suppliers: ['Suppliers', 'ผู้ขาย'], procurement: ['Procurement', 'จัดซื้อ'], documents: ['Document Center', 'ศูนย์เอกสาร'], bizdev: ['Business Development', 'พัฒนาธุรกิจ'],
  projects: ['Projects', 'บริหารโครงการ'], teams: ['Facility and IT', 'อาคารสถานที่และไอที'],
};
export const appName = (app: string, lang: string) => (APP_NAMES[app] ?? [app, app])[lang === 'th' ? 1 : 0];
/** The note shown where data is kept in another app. */
export const keptIn = (app: string, lang: string) => lang === 'th'
  ? `เก็บในแอป${appName(app, lang)}ขณะเปิดใช้ แสดงที่นี่แบบอ่านอย่างเดียว`
  : `Kept in the ${appName(app, lang)} app while it is on. Shown here read-only.`;
