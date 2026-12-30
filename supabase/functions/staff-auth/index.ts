// staff-auth: sign-in by employee ID (only while the HR app is on), and the one-time setup QR for staff without email.
// Deployed with JWT verification OFF: 'info', 'signin', 'peek' and 'redeem' are used before anyone is signed in.
// 'setup' checks the caller's own token: HR with the "Send sign-in invitations" right and two-step sign-in.
//  - info:   { id_signin }  (whether the sign-in box takes an employee ID)
//  - signin: { ident, password } -> session. One answer for a wrong ID or password; 5 wrong tries lock the ID for 15 minutes.
//  - setup:  { employee } (HR) -> a 30-minute one-time token for the person's setup QR; makes their hidden login the first time.
//  - peek:   { token } -> the name the token is for.   - redeem: { token, password } -> sets the password, then a session.
import { createClient } from 'npm:@supabase/supabase-js@2.121.0';

const APP_URL = Deno.env.get('CORE_APP_URL') ?? 'https://uinmgmapp.github.io/';
const ALLOWED = new Set([new URL(APP_URL).origin, ...(Deno.env.get('CORE_EXTRA_ORIGINS') ?? '').split(',').map((s) => s.trim()).filter(Boolean)]);
const WRONG = 'Wrong ID or password.';
const LOCKED = 'Too many wrong tries. Wait 15 minutes, or ask HR.';

function cors(origin: string | null) {
  const ok = origin && ALLOWED.has(origin) ? origin : new URL(APP_URL).origin;
  return { 'Access-Control-Allow-Origin': ok, 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
    'Access-Control-Allow-Methods': 'POST, OPTIONS', 'Vary': 'Origin' };
}

Deno.serve(async (req) => {
  const headers = { ...cors(req.headers.get('origin')), 'Content-Type': 'application/json', 'Cache-Control': 'no-store' };
  if (req.method === 'OPTIONS') return new Response('ok', { headers });
  const reply = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers });
  if (req.method !== 'POST') return reply(405, { error: 'POST only' });
  const origin = req.headers.get('origin');
  if (origin && !ALLOWED.has(origin)) return reply(403, { error: 'Not allowed.' });

  const url = Deno.env.get('SUPABASE_URL')!;
  const anon = Deno.env.get('SUPABASE_ANON_KEY')!;
  const service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  const admin = createClient(url, service, { auth: { persistSession: false } });
  const signIn = async (email: string, password: string) => {
    const c = createClient(url, anon, { auth: { persistSession: false } });
    const { data, error } = await c.auth.signInWithPassword({ email, password });
    return error || !data.session ? null : data.session;
  };
  const sessionOut = (s: { access_token: string; refresh_token: string }) => ({ access_token: s.access_token, refresh_token: s.refresh_token });

  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return reply(400, { error: 'Bad request.' }); }
  const mode = String(body.mode ?? '');

  if (mode === 'info') {
    const { data } = await admin.rpc('staff_signin_info');
    return reply(200, { id_signin: Boolean((data as { id_signin?: boolean } | null)?.id_signin) });
  }

  if (mode === 'signin') {
    const ident = String(body.ident ?? '').trim();
    const password = String(body.password ?? '');
    if (!ident || !password || ident.length > 64 || ident.includes('@')) return reply(400, { error: WRONG });
    const { data: look, error: lookErr } = await admin.rpc('staff_signin_lookup', { p_ident: ident });
    if (lookErr) return reply(500, { error: 'Sign-in is not available right now. Try again.' });
    const l = look as { locked?: boolean; email?: string | null };
    if (l.locked) return reply(429, { error: LOCKED });
    const s = l.email ? await signIn(l.email, password) : null;
    await admin.rpc('staff_signin_result', { p_ident: ident, p_ok: Boolean(s) });
    if (!s) return reply(401, { error: WRONG });
    return reply(200, sessionOut(s));
  }

  if (mode === 'setup') {
    const auth = req.headers.get('Authorization') ?? '';
    const asCaller = createClient(url, anon, { global: { headers: { Authorization: auth } }, auth: { persistSession: false } });
    const employee = String(body.employee ?? '');
    const { data: chk, error: chkErr } = await asCaller.rpc('staff_setup_check', { p_employee: employee });
    if (chkErr || !chk) return reply(403, { error: chkErr?.message ?? 'Not allowed.' });
    const c = chk as { user_id: string | null; login_email: string };
    let uid = c.user_id;
    if (!uid) {
      // their hidden login: an address nobody can receive mail at, a random password until they choose their own
      const pw = crypto.getRandomValues(new Uint8Array(24)).reduce((a, b) => a + b.toString(16).padStart(2, '0'), '');
      const { data: made, error } = await admin.auth.admin.createUser({ email: c.login_email, password: pw, email_confirm: true });
      if (error && /already|registered|exists/i.test(error.message)) {
        // made on an earlier try that did not finish: find it again
        for (let page = 1; page <= 20 && !uid; page++) {
          const { data: list } = await admin.auth.admin.listUsers({ page, perPage: 200 });
          uid = list?.users.find((u) => u.email === c.login_email)?.id ?? null;
          if (!list || list.users.length < 200) break;
        }
      } else if (error || !made.user) return reply(400, { error: error?.message ?? 'Could not make the login.' });
      else uid = made.user.id;
      if (!uid) return reply(500, { error: 'Could not make the login.' });
    }
    const { data: tok, error: tokErr } = await asCaller.rpc('staff_setup_issue', { p_employee: employee, p_user: uid });
    if (tokErr || !tok) return reply(400, { error: tokErr?.message ?? 'Could not make the setup code.' });
    return reply(200, tok);
  }

  if (mode === 'peek') {
    const { data } = await admin.rpc('staff_setup_peek', { p_token: String(body.token ?? '') });
    if (!data) return reply(404, { error: 'This setup code has expired or was already used. Ask HR for a new one.' });
    return reply(200, data);
  }

  if (mode === 'redeem') {
    const token = String(body.token ?? '');
    const password = String(body.password ?? '');
    if (password.length < 10) return reply(400, { error: 'Use at least 10 characters.' });
    const { data: peek } = await admin.rpc('staff_setup_peek', { p_token: token });
    if (!peek) return reply(404, { error: 'This setup code has expired or was already used. Ask HR for a new one.' });
    const { data: used } = await admin.rpc('staff_setup_use', { p_token: token });
    const u = used as { user_id: string; email: string } | null;
    if (!u) return reply(404, { error: 'This setup code has expired or was already used. Ask HR for a new one.' });
    const { error: pwErr } = await admin.auth.admin.updateUserById(u.user_id, { password });
    if (pwErr) return reply(400, { error: `${pwErr.message} Ask HR for a new setup code.` });
    const s = await signIn(u.email, password);
    if (!s) return reply(500, { error: 'Your password is set. Sign in with your employee ID.' });
    return reply(200, sessionOut(s));
  }

  return reply(400, { error: 'Unknown request.' });
});
