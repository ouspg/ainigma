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
      ('ainigma_external_provisioning_worker'::name),
      ('ainigma_publisher'::name),
      ('ainigma_artifact_builder'::name),
      ('ainigma_vm_worker'::name),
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
