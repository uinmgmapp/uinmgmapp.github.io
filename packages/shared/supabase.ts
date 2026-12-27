import { createClient } from '@supabase/supabase-js';
import { CONFIG } from './config';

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
  /** Apps whose licence has passed its end date: shown greyed out, not openable. Turned-off apps are in neither list. */
  apps_expired?: string[];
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
