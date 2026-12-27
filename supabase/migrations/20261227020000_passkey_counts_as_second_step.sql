-- User's yes 2026-12-27 ("Yes, count passkeys"): a passkey sign-in (Face ID, fingerprint or the phone's PIN on the person's own device)
-- counts as the second step. Supabase marks passkey sessions aal1, so steps that need the authenticator also accept them.
create or replace function app.aal2() returns boolean language sql stable set search_path = '' as $$
  select coalesce((select auth.jwt()) ->> 'aal', '') = 'aal2'
      or exists (select 1 from jsonb_array_elements(coalesce((select auth.jwt()) -> 'amr', '[]'::jsonb)) a where a ->> 'method' = 'passkey');
$$;
