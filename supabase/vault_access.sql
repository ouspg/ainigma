-- Narrow Supabase Vault access to the application function owner.
--
-- Vault is a Supabase-managed schema: its relations and crypto helpers are owned
-- by `supabase_admin`, which also granted `service_role` read and delete access.
-- PostgreSQL removes only entries granted by the revoking role (or by the object
-- owner), so the same statements issued from `roles.sql` — applied by the
-- migration role `postgres` — are silent no-ops. Apply this file as the Vault
-- owner instead:
--
--   vp run supabase:vault             # local database, through the db container
--   psql -f supabase/vault_access.sql # self-hosted, as supabase_admin
--
-- The application never reads Vault through an API role. Only
-- `ainigma_function_owner` holds the two `decrypted_secrets` columns and the
-- decrypt helper used by the HMAC pepper functions, while operators, fixtures,
-- and migrations create or rotate secrets as `postgres`. Keep this file
-- idempotent; it fails closed when the narrowing did not take effect.
do $vault_access$
declare
  v_role_name name;
begin
  if to_regnamespace('vault') is null then
    raise exception 'vault_schema_missing';
  end if;

  execute 'revoke all on vault.secrets, vault.decrypted_secrets from public, anon, authenticated, service_role';
  execute 'revoke all on function vault._crypto_aead_det_decrypt(bytea, bytea, bigint, bytea, bytea), vault.create_secret(text, text, text, uuid), vault.update_secret(uuid, text, text, text, uuid) from public, anon, authenticated, service_role';
  execute 'revoke usage on schema vault from public, anon, authenticated, service_role';

  for v_role_name in
    select role_row.rolname
    from pg_catalog.pg_roles as role_row
    where role_row.rolname in ('anon', 'authenticated', 'service_role')
  loop
    if has_schema_privilege(v_role_name, 'vault', 'USAGE')
      or has_table_privilege(
        v_role_name,
        'vault.secrets',
        'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN'
      )
      or has_table_privilege(
        v_role_name,
        'vault.decrypted_secrets',
        'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN'
      )
      or has_function_privilege(
        v_role_name,
        'vault._crypto_aead_det_decrypt(bytea,bytea,bigint,bytea,bytea)',
        'EXECUTE'
      )
      or has_function_privilege(v_role_name, 'vault.create_secret(text,text,text,uuid)', 'EXECUTE')
      or has_function_privilege(v_role_name, 'vault.update_secret(uuid,text,text,text,uuid)', 'EXECUTE')
    then
      raise exception using
        message = format('vault_%s_retains_access', v_role_name),
        detail = 'apply this file with the Vault owner role (supabase_admin); the migration role cannot revoke Supabase-managed grants',
        hint = 'vp run supabase:vault';
    end if;
  end loop;
end
$vault_access$;
