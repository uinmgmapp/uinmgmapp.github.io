// Public connection settings for the core Supabase project (uinmgm-core, Singapore).
// The publishable key is safe in a public site: every table is behind row rules,
// and all writes go through database functions that check who is calling.
// Never put a secret or service_role key here.
export const CONFIG = {
  supabaseUrl: 'https://gsibxpqwdtjjpnlimkvn.supabase.co',
  supabaseKey: 'sb_publishable_SOEBI8-cVA8cpxLAkS3ZAQ_GD0VxYra',
  egrcUrl: 'https://uinmgmapp.github.io/eGRC/',
  appName: 'uinmgm workplace',
};
if (/^sb_secret_|service_role/.test(CONFIG.supabaseKey)) {
  throw new Error('A secret key is in config.ts. Remove it and rotate it in Supabase.');
}
