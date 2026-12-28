// core-invite: an admin or HR sends a Supabase invitation email to an employee, or (mode 'link')
// gets the invitation link back to send it themselves by chat while company email (SMTP) isn't set up.
// Deployed with JWT verification ON. The caller must be an active admin or HR member who passed
// two-step sign-in (code, passkey or phone approval); the employee must already exist, not have left and have no account.
import { createClient } from 'npm:@supabase/supabase-js@2.121.0';

const APP_URL = Deno.env.get('CORE_APP_URL') ?? 'https://uinmgmapp.github.io/';
const ALLOWED = new Set([new URL(APP_URL).origin, ...(Deno.env.get('CORE_EXTRA_ORIGINS') ?? '').split(',').map((s) => s.trim()).filter(Boolean)]);

function cors(origin: string | null) {
  const ok = origin && ALLOWED.has(origin) ? origin : new URL(APP_URL).origin;
  return {
    'Access-Control-Allow-Origin': ok,
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Vary': 'Origin',
  };
}

Deno.serve(async (req) => {
  const headers = { ...cors(req.headers.get('origin')), 'Content-Type': 'application/json' };
  if (req.method === 'OPTIONS') return new Response('ok', { headers });
  const reply = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers });
  if (req.method !== 'POST') return reply(405, { error: 'POST only' });

  const url = Deno.env.get('SUPABASE_URL')!;
  const anon = Deno.env.get('SUPABASE_ANON_KEY')!;
  const service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  const auth = req.headers.get('Authorization') ?? '';

  // Check the caller with their own token: whoami says who they are, their role and MFA level.
  const asCaller = createClient(url, anon, { global: { headers: { Authorization: auth } }, auth: { persistSession: false } });
  const { data: me, error: meErr } = await asCaller.rpc('whoami');
  if (meErr || !me) return reply(401, { error: 'Sign in again.' });
  // an admin, or someone with the 'Send sign-in invitations' right in HR (Admin > Users Management > Roles & rights)
  const hrRights: string[] | undefined = me.rights?.hr;
  const mayInvite = Boolean(me.access?.admin) || (hrRights ? hrRights.includes('people.invite') : Boolean(me.access?.hr));
  if (!mayInvite) return reply(403, { error: 'Only HR or an admin can send invitations.' });
  // the second step counts as the database counts it: authenticator code, passkey or phone approval
  const { data: stepOk } = await asCaller.rpc('step_ok');
  if (stepOk !== true) return reply(403, { error: 'This step needs two-step sign-in (MFA).' });

  let body: { email?: string; mode?: string };
  try { body = await req.json(); } catch { return reply(400, { error: 'Bad request.' }); }
  const email = String(body.email ?? '').trim().toLowerCase();
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return reply(400, { error: 'Enter a valid email.' });

  // The employee must exist (the admin can read it) and must not have an account yet.
  const { data: emp } = await asCaller.from('employees').select('id, status, has_account').eq('email', email).maybeSingle();
  if (!emp) return reply(404, { error: 'Add this person as an employee first.' });
  if (emp.status === 'left') return reply(400, { error: 'This person has left.' });
  if (emp.has_account) return reply(400, { error: 'This person already has an account.' });

  const admin = createClient(url, service, { auth: { persistSession: false } });
  if (body.mode === 'link') {
    // No email is sent. The link signs this one person in to choose a password, so it goes only to them.
    let { data, error } = await admin.auth.admin.generateLink({ type: 'invite', email, options: { redirectTo: APP_URL } });
    if (error && /already|registered|exists/i.test(error.message)) {
      // invited before but never finished: a password-setting link does the same job
      ({ data, error } = await admin.auth.admin.generateLink({ type: 'recovery', email, options: { redirectTo: APP_URL } }));
    }
    if (error || !data?.properties?.action_link) return reply(400, { error: error?.message ?? 'Could not make the link.' });
    // whoever holds this link can set the password, so it is handed out only once it is in the audit log
    const kind = data.properties.verification_type === 'recovery' ? 'password_link' : 'invite_link';
    const { error: logErr } = await asCaller.rpc('invite_audit', { p_email: email, p_kind: kind });
    if (logErr) return reply(500, { error: 'Could not record the link in the audit log, so it was not handed out.' });
    return reply(200, { ok: true, link: data.properties.action_link });
  }
  const { error: logErr } = await asCaller.rpc('invite_audit', { p_email: email, p_kind: 'invite_email' });
  if (logErr) return reply(500, { error: 'Could not record the invitation in the audit log, so it was not sent.' });
  const { error } = await admin.auth.admin.inviteUserByEmail(email, { redirectTo: APP_URL });
  if (error) return reply(400, { error: error.message });
  return reply(200, { ok: true });
});
