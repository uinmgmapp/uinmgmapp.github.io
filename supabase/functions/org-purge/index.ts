// Delete Organization: removes the company's uploaded files, then its data and Workplace logins.
// Called only by the nightly job (app.org_delete_run) with the key kept in Vault, and only does anything
// when a deletion is due and a backup was taken after the deletion date (checked again in the database).
import { createClient } from 'jsr:@supabase/supabase-js@2';

const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  if (req.method !== 'POST') return reply({ error: 'Use POST.' }, 405);
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const { data: ok } = await admin.rpc('org_purge_key_ok', { p_key: req.headers.get('x-purge-key') ?? '' });
  if (ok !== true) return reply({ error: 'Not allowed.' }, 403);

  const { data: files, error } = await admin.rpc('org_purge_files');
  if (error) return reply({ error: error.message }, 409);
  const byBucket = new Map<string, string[]>();
  for (const f of (files ?? []) as { bucket: string; name: string }[]) {
    if (!byBucket.has(f.bucket)) byBucket.set(f.bucket, []);
    byBucket.get(f.bucket)!.push(f.name);
  }
  let removed = 0;
  for (const [bucket, names] of byBucket) {
    for (let i = 0; i < names.length; i += 100) {
      const part = names.slice(i, i + 100);
      const { error: e } = await admin.storage.from(bucket).remove(part);
      if (e) return reply({ error: `Files in ${bucket}: ${e.message}`, removed }, 500);
      removed += part.length;
    }
  }

  const { data: done, error: e2 } = await admin.rpc('org_purge_data');
  if (e2) return reply({ error: e2.message, files_removed: removed }, 500);
  return reply({ files_removed: removed, ...(done as Record<string, unknown>) });
});
