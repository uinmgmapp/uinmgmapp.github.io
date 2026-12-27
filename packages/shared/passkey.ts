// Passkey sign-in that opens Face ID straight away. The server's challenge is fetched as soon as a screen
// that offers a passkey appears, so the tap goes straight to Face ID. Phones (Safari above all) only allow
// the Face ID prompt close to the tap; a server call in between made the prompt slow or fail the first time.
import { sb } from './supabase';

type Ready = { options: Record<string, unknown>; challengeId: string; at: number };
let ready: Ready | null = null;
let loading: Promise<void> | null = null;
const FRESH_MS = 2 * 60_000;

const b64urlToBytes = (s: string) => {
  const b = atob(s.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((s.length + 3) % 4));
  return Uint8Array.from(b, (c) => c.charCodeAt(0));
};
const bytesToB64url = (buf: ArrayBuffer) => btoa(String.fromCharCode(...new Uint8Array(buf))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

/** Fetches a challenge now, so the next passkey tap needs no wait. Safe to call often. */
export function preparePasskey() {
  if (loading || (ready && Date.now() - ready.at < FRESH_MS) || !navigator.onLine || typeof PublicKeyCredential === 'undefined') return;
  loading = sb.auth.passkey.startAuthentication()
    .then(({ data }) => {
      const d = data as { options?: Record<string, unknown>; challenge_id?: string } | null;
      if (d?.options && d.challenge_id) ready = { options: d.options, challengeId: d.challenge_id, at: Date.now() };
    })
    .catch(() => undefined)
    .finally(() => { loading = null; });
}

function toRequest(o: Record<string, unknown>): PublicKeyCredentialRequestOptions {
  const P = PublicKeyCredential as unknown as { parseRequestOptionsFromJSON?: (x: unknown) => PublicKeyCredentialRequestOptions };
  if (typeof P.parseRequestOptionsFromJSON === 'function') return P.parseRequestOptionsFromJSON(o);
  const allow = (o.allowCredentials as { id: string; type?: string; transports?: AuthenticatorTransport[] }[] | undefined) ?? [];
  return { ...(o as object), challenge: b64urlToBytes(String(o.challenge)),
    ...(allow.length ? { allowCredentials: allow.map((c) => ({ ...c, id: b64urlToBytes(c.id), type: 'public-key' as const })) } : { allowCredentials: undefined }) } as PublicKeyCredentialRequestOptions;
}

function toJson(c: PublicKeyCredential) {
  const j = (c as unknown as { toJSON?: () => unknown }).toJSON;
  if (typeof j === 'function') return j.call(c);
  const r = c.response as AuthenticatorAssertionResponse;
  return { id: c.id, rawId: c.id, type: 'public-key', clientExtensionResults: c.getClientExtensionResults(),
    authenticatorAttachment: (c as unknown as { authenticatorAttachment?: string }).authenticatorAttachment ?? undefined,
    response: { authenticatorData: bytesToB64url(r.authenticatorData), clientDataJSON: bytesToB64url(r.clientDataJSON),
      signature: bytesToB64url(r.signature), userHandle: r.userHandle ? bytesToB64url(r.userHandle) : undefined } };
}

/** Signs in with a passkey. Uses the challenge fetched ahead when there is a fresh one; otherwise the usual way. */
export async function passkeySignIn() {
  const r = ready && Date.now() - ready.at < FRESH_MS ? ready : null;
  ready = null;
  if (!r) { const res = await sb.auth.signInWithPasskey(); preparePasskey(); return res; }
  let cred: PublicKeyCredential | null;
  try {
    cred = await navigator.credentials.get({ publicKey: toRequest(r.options) }) as PublicKeyCredential | null;
  } catch (e) {
    preparePasskey();   // ready for another try
    return { data: { session: null, user: null }, error: e as Error };
  }
  if (!cred) { preparePasskey(); return { data: { session: null, user: null }, error: new Error('cancelled') }; }
  const res = await sb.auth.passkey.verifyAuthentication({ challengeId: r.challengeId, credential: toJson(cred) as never });
  return res as unknown as { data: { session: import('@supabase/supabase-js').Session | null; user: unknown } | null; error: Error | null };
}
