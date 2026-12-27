// Sends BCP phone notifications (web push). Called only by the database, which signs each call with a shared secret.
// The notification key pair is made once, here, and kept in the database vault; it never reaches a browser except the public half.
import webpush from 'npm:web-push@3.6.7';
import { createClient } from 'npm:@supabase/supabase-js@2';

const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });

async function hmac(secret: string, body: string) {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = new Uint8Array(await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(body)));
  return Array.from(sig, (b) => b.toString(16).padStart(2, '0')).join('');
}
function same(a: string, b: string) {
  if (a.length !== b.length) return false;
  let d = 0; for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}
async function keys() {
  const { data, error } = await db.rpc('bcp_push_keys');
  if (error) throw error;
  let k = (data ?? {}) as Record<string, string>;
  if (!k.vapid_public || !k.vapid_private) {
    const v = webpush.generateVAPIDKeys();
    const { error: e2 } = await db.rpc('bcp_vapid_init', { p_public: v.publicKey, p_private: v.privateKey });
    if (e2) throw e2;
    const again = await db.rpc('bcp_push_keys');
    k = (again.data ?? {}) as Record<string, string>;
  }
  return k;
}
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);
  let input: { p_body?: string; p_sig?: string; init?: boolean };
  try { input = await req.json(); } catch { return json({ error: 'Bad request' }, 400); }
  const k = await keys();
  if (input.init) return json({ ready: !!k.vapid_public });
  if (!k.bcp_push_secret || typeof input.p_body !== 'string' || typeof input.p_sig !== 'string') return json({ error: 'Bad request' }, 400);
  if (!same(await hmac(k.bcp_push_secret, input.p_body), input.p_sig)) return json({ error: 'Bad signature' }, 401);
  const body = JSON.parse(input.p_body) as { ts: number; title: string; body: string; url: string; tag: string; subs: { id: string; endpoint: string; p256dh: string; auth: string }[] };
  if (Math.abs(Date.now() / 1000 - body.ts) > 300) return json({ error: 'Too old' }, 401);
  webpush.setVapidDetails('https://uinmgmapp.github.io/field/', k.vapid_public, k.vapid_private);
  const payload = JSON.stringify({ title: body.title, body: body.body, url: body.url, tag: body.tag });
  const ok: string[] = [], failed: string[] = [], gone: string[] = [];
  await Promise.all(body.subs.map(async (s) => {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 3600, urgency: 'high', topic: body.tag.replace(/[^A-Za-z0-9_-]/g, '').slice(0, 32) });
      ok.push(s.id);
    } catch (e) {
      const code = (e as { statusCode?: number }).statusCode;
      (code === 404 || code === 410 ? gone : failed).push(s.id);
    }
  }));
  const res = JSON.stringify({ ts: Math.floor(Date.now() / 1000), ok, failed, gone });
  await db.rpc('bcp_push_result', { p_body: res, p_sig: await hmac(k.bcp_push_secret, res) });
  return json({ sent: ok.length, failed: failed.length, gone: gone.length });
});
