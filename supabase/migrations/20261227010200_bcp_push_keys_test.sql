-- Notification keys: the signing secret is made here; the key pair is made once by the bcp-push function and kept in the vault.
select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'bcp_push_secret', 'Signs calls from the database to the bcp-push function')
where not exists (select 1 from vault.secrets where name = 'bcp_push_secret');

create or replace function public.bcp_vapid_init(p_public text, p_private text) returns text language plpgsql security definer set search_path = '' as $$
declare cur text;
begin
  select decrypted_secret into cur from vault.decrypted_secrets where name = 'vapid_public';
  if cur is not null then return cur; end if;
  perform vault.create_secret(p_private, 'vapid_private', 'Notification key (private)');
  perform vault.create_secret(p_public, 'vapid_public', 'Notification key (public)');
  return p_public;
end $$;
revoke all on function public.bcp_vapid_init(text, text) from public, anon, authenticated;
grant execute on function public.bcp_vapid_init(text, text) to service_role;

create or replace function public.bcp_vapid_public() returns text language sql stable security definer set search_path = '' as $$
  select decrypted_secret from vault.decrypted_secrets where name = 'vapid_public';
$$;
revoke all on function public.bcp_vapid_public() from public, anon;
grant execute on function public.bcp_vapid_public() to authenticated;

alter table app.push_subs add column if not exists test_at timestamptz;
create or replace function public.bcp_push_test() returns int language plpgsql security definer set search_path = '' as $$
declare me uuid := app.me(); n int;
begin
  if me is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if exists (select 1 from app.push_subs p where p.employee_id = me and p.test_at > now() - interval '1 minute') then raise exception 'Wait a minute before sending another test.'; end if;
  update app.push_subs set test_at = now() where employee_id = me;
  if not found then raise exception 'Turn on alerts on this phone first.'; end if;
  n := app.bcp_push(array[me], 'Test alert', 'Alerts work on this phone. Nothing is happening.', '/field/#more', 'bcp-test');
  return n;
end $$;
revoke all on function public.bcp_push_test() from public, anon;
grant execute on function public.bcp_push_test() to authenticated;
