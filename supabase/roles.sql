-- Custom non-login roles used by the application-owned database functions.
-- Keep this file idempotent: local resets and deployments may run it more than once.
-- Migration sessions must reject compiler-detectable PL/pgSQL hazards, not merely log warnings.
alter role postgres set plpgsql.extra_errors = 'all';

do $roles$
begin
  if not exists (select 1 from pg_roles where rolname = 'ainigma_function_owner') then
    create role ainigma_function_owner nologin noinherit;
  end if;

  if not exists (select 1 from pg_roles where rolname = 'ainigma_maintenance') then
    create role ainigma_maintenance nologin noinherit;
  end if;

  if not exists (select 1 from pg_roles where rolname = 'ainigma_external_provisioning_worker') then
    create role ainigma_external_provisioning_worker nologin noinherit;
  end if;

  if not exists (select 1 from pg_roles where rolname = 'ainigma_publisher') then
    create role ainigma_publisher nologin noinherit;
  end if;

  if not exists (select 1 from pg_roles where rolname = 'ainigma_artifact_builder') then
    create role ainigma_artifact_builder nologin noinherit;
  end if;

  if not exists (select 1 from pg_roles where rolname = 'ainigma_vm_worker') then
    create role ainigma_vm_worker nologin noinherit;
  end if;
end
$roles$;

grant ainigma_function_owner to postgres;
grant ainigma_maintenance to postgres;
grant ainigma_external_provisioning_worker to postgres;
grant ainigma_publisher to postgres;
grant ainigma_artifact_builder to postgres;
grant ainigma_vm_worker to postgres;
grant usage on schema extensions to ainigma_function_owner;
grant usage on schema extensions to ainigma_maintenance;

-- Function ownership transfers in generated migrations require the target role
-- to have CREATE on the containing schema before any migration is applied.
-- Keep this bootstrap idempotent and mirror its durable state in schemas/.
create schema if not exists private;
grant usage, create on schema public, private to ainigma_function_owner;

-- Vault is a Supabase-managed schema and is intentionally outside the
-- declarative application schema list. Keep its application access narrow and
-- idempotent here so the HMAC helper can read only an opaque secret ID and its
-- decrypted value; browser, service, and worker roles receive no Vault access.
do $vault_permissions$
begin
  if to_regnamespace('vault') is not null then
    execute 'grant usage on schema vault to ainigma_function_owner';
    execute 'grant select (id, decrypted_secret) on vault.decrypted_secrets to ainigma_function_owner';
    execute 'grant execute on function vault._crypto_aead_det_decrypt(bytea, bytea, bigint, bytea, bytea) to ainigma_function_owner';
    execute 'revoke all on vault.secrets, vault.decrypted_secrets from public, anon, authenticated, service_role';
    execute 'revoke all on function vault._crypto_aead_det_decrypt(bytea, bytea, bigint, bytea, bytea), vault.create_secret(text, text, text, uuid), vault.update_secret(uuid, text, text, text, uuid) from public, anon, authenticated, service_role';
  end if;
end
$vault_permissions$;
