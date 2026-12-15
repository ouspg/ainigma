-- Generated from supabase/roles.sql by `vp run supabase:sync-range`. Do not edit; edit the source.
-- Custom non-login roles used by the application-owned database functions.
-- Keep this file idempotent: local resets and deployments may run it more than once.
-- Migration sessions must reject compiler-detectable PL/pgSQL hazards, not merely log warnings.
alter role postgres set plpgsql.extra_errors = 'all';

do $roles$
declare
  v_role_name name;
  v_role pg_catalog.pg_roles%rowtype;
begin
  for v_role_name in
    select role_name
    from (values
      ('ainigma_function_owner'::name),
      ('ainigma_maintenance'::name),
      ('ainigma_range_api'::name),
      ('ainigma_range_gateway'::name),
      ('ainigma_publisher'::name),
      ('ainigma_artifact_builder'::name),
      ('ainigma_artifact_storage_uploader'::name),
      ('ainigma_instance_worker'::name),
      ('ainigma_ingress'::name)
    ) as application_roles(role_name)
  loop
    if not exists (select 1 from pg_roles where rolname = v_role_name) then
      execute format('create role %I nologin noinherit', v_role_name);
    end if;

    select role_row.*
    into strict v_role
    from pg_catalog.pg_roles as role_row
    where role_row.rolname = v_role_name;

    -- The Supabase migration role cannot safely rewrite privileged role
    -- attributes. Fail closed if an operator changed this contract out of
    -- band; deployment must not continue with an over-privileged role.
    if v_role.rolsuper
      or v_role.rolinherit
      or v_role.rolcreaterole
      or v_role.rolcreatedb
      or v_role.rolcanlogin
      or v_role.rolreplication
      or v_role.rolbypassrls
    then
      raise check_violation using
        message = format('role_%s_has_unsafe_attributes', v_role_name);
    end if;

    execute format('grant %I to postgres', v_role_name);
  end loop;
end
$roles$;

-- Storage authenticates a verified JWT by assuming its `role` claim from the
-- authenticator login. Keep object upload separate from the builder's SQL
-- capability: possession of either credential alone must not grant both.
grant ainigma_artifact_storage_uploader to authenticator
  with inherit false, set true;

-- Supabase owns the Storage schema, so declarative application-schema diffs
-- do not carry these ACLs. Seed the narrow JWT role alongside the other
-- global roles; object visibility remains governed by storage.objects RLS.
do $storage_permissions$
begin
  if to_regnamespace('storage') is not null
    and to_regclass('storage.objects') is not null
  then
    execute 'grant usage on schema storage to ainigma_artifact_storage_uploader';
    execute 'grant insert on table storage.objects to ainigma_artifact_storage_uploader';
  end if;
end
$storage_permissions$;

grant usage on schema extensions to ainigma_function_owner;
grant usage on schema extensions to ainigma_maintenance;

-- Function ownership transfers in generated migrations require the target role
-- to have CREATE on the containing schema before any migration is applied.
-- Keep this bootstrap idempotent and mirror its durable state in schemas/.
create schema if not exists private;
grant usage, create on schema public, private to ainigma_function_owner;

-- Vault is a Supabase-managed schema and is intentionally outside the
-- declarative application schema list. This block grants the HMAC helper its
-- read path only: it cannot narrow the platform's own grants, because PostgreSQL
-- removes only entries granted by the revoking role, and Vault's platform grants
-- were issued by `supabase_admin`. `vault_access.sql` performs that
-- narrowing as the owner; report the residual grant here rather than assuming a
-- revoke from this file removed it.
do $vault_permissions$
begin
  if to_regnamespace('vault') is not null then
    execute 'grant usage on schema vault to ainigma_function_owner';
    execute 'grant select (id, decrypted_secret) on vault.decrypted_secrets to ainigma_function_owner';
    execute 'grant execute on function vault._crypto_aead_det_decrypt(bytea, bytea, bigint, bytea, bytea) to ainigma_function_owner';

    if has_schema_privilege('service_role', 'vault', 'USAGE')
      or has_table_privilege('service_role', 'vault.secrets', 'SELECT')
    then
      raise warning using
        message = 'vault_api_role_access_retained',
        detail = 'service_role can still read Vault secrets; the Vault owner must narrow this schema',
        hint = 'apply supabase/vault_access.sql as the Vault owner';
    end if;
  end if;
end
$vault_permissions$;

-- Keep the inherited public RPCs outside the range Data API.
create schema if not exists range_public;
