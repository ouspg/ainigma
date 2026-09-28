-- Reconcile Supabase Vault access as the Vault owner.
--
-- Supabase intentionally grants `service_role` access to Vault. Ainigma does
-- not read Vault through a Data API role, so self-hosted deployments narrow
-- that platform default after every reset, push, and Vault upgrade:
--
--   vp run supabase:vault:local
--   SUPABASE_VAULT_DATABASE_URL=... PGPASSFILE=... vp run supabase:vault
--
-- `roles.sql` remains the authority for the application's positive grant:
-- `ainigma_function_owner` may read two columns from `decrypted_secrets` and
-- execute the decrypt helper used by the HMAC functions. This owner-only file
-- removes access from every other application role and verifies that exact
-- allowlist. The deny side discovers Vault objects from the catalogs so an
-- extension upgrade cannot silently expose a new relation, column, sequence,
-- or routine.
--
-- Keep this single statement short, atomic, and idempotent. Supabase CLI sends
-- query files as one prepared statement, and a failed postcondition rolls the
-- statement back and must fail the deployment or reset that ran it.
do $vault_access$
declare
  v_finding text;
  v_role_name name;
  v_vault_owner name;
begin
  perform pg_catalog.set_config('lock_timeout', '5s', true);
  perform pg_catalog.set_config('statement_timeout', '30s', true);

  select pg_catalog.pg_get_userbyid(namespace.nspowner)::name
  into v_vault_owner
  from pg_catalog.pg_namespace as namespace
  where namespace.nspname = 'vault';

  if v_vault_owner is null then
    raise invalid_schema_name using message = 'vault_schema_missing';
  end if;

  if current_user <> v_vault_owner then
    raise insufficient_privilege using
      message = 'vault_owner_required',
      detail = format('connected as %I; vault is owned by %I', current_user, v_vault_owner),
      hint = 'Use the explicit Vault-owner target documented in supabase/README.md.';
  end if;

  if to_regrole('anon') is null
    or to_regrole('authenticated') is null
    or to_regrole('service_role') is null
  then
    raise undefined_object using message = 'supabase_api_roles_missing';
  end if;

  if to_regrole('ainigma_function_owner') is null then
    raise undefined_object using
      message = 'ainigma_function_owner_missing',
      hint = 'Apply supabase/roles.sql before reconciling Vault access.';
  end if;

  if to_regclass('vault.decrypted_secrets') is null then
    raise undefined_table using message = 'vault_decrypted_secrets_missing';
  end if;

  if to_regprocedure(
    'vault._crypto_aead_det_decrypt(bytea,bytea,bigint,bytea,bytea)'
  ) is null then
    raise undefined_function using message = 'vault_decrypt_helper_missing';
  end if;

  -- A schema owner does not necessarily own its contents. Require one clear
  -- owner so every REVOKE below is authoritative rather than a warning-only
  -- no-op against a grant made by another role.
  select min(owned_object.object_name)
  into v_finding
  from (
    select relation.oid::regclass::text as object_name
    from pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    where namespace.nspname = 'vault'
      and relation.relkind in ('r', 'p', 'v', 'm', 'f', 'S')
      and relation.relowner <> (select oid from pg_catalog.pg_roles where rolname = current_user)
    union all
    select procedure.oid::regprocedure::text
    from pg_catalog.pg_proc as procedure
    join pg_catalog.pg_namespace as namespace on namespace.oid = procedure.pronamespace
    where namespace.nspname = 'vault'
      and procedure.proowner <> (select oid from pg_catalog.pg_roles where rolname = current_user)
  ) as owned_object;

  if v_finding is not null then
    raise insufficient_privilege using
      message = 'vault_object_owner_mismatch',
      detail = format('%s is not owned by %I', v_finding, current_user),
      hint = 'Review the installed Vault extension before changing its access policy.';
  end if;

  execute 'revoke all privileges on schema vault from public restrict';
  execute 'revoke all privileges on all tables in schema vault from public restrict';
  execute 'revoke all privileges on all sequences in schema vault from public restrict';
  execute 'revoke all privileges on all routines in schema vault from public restrict';

  for v_role_name in
    select role_row.rolname
    from pg_catalog.pg_roles as role_row
    where role_row.rolname in ('anon', 'authenticated', 'service_role')
      or (
        role_row.rolname like 'ainigma\_%' escape '\'
        and role_row.rolname <> 'ainigma_function_owner'
      )
    order by role_row.rolname
  loop
    execute format(
      'revoke all privileges on schema vault from %I restrict',
      v_role_name
    );
    execute format(
      'revoke all privileges on all tables in schema vault from %I restrict',
      v_role_name
    );
    execute format(
      'revoke all privileges on all sequences in schema vault from %I restrict',
      v_role_name
    );
    execute format(
      'revoke all privileges on all routines in schema vault from %I restrict',
      v_role_name
    );

    -- Check effective access, not just direct ACL entries: PUBLIC grants and
    -- role memberships must not provide a second path to Vault.
    select min(finding.finding)
    into v_finding
    from (
      select format('schema vault %s', privilege.privilege_type) as finding
      from (values ('USAGE'), ('CREATE')) as privilege(privilege_type)
      where pg_catalog.has_schema_privilege(
        v_role_name,
        'vault',
        privilege.privilege_type
      )
      union all
      select format('%s %s', relation.oid::regclass, privilege.privilege_type)
      from pg_catalog.pg_class as relation
      join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
      cross join lateral (values
        ('SELECT'), ('INSERT'), ('UPDATE'), ('DELETE'),
        ('TRUNCATE'), ('REFERENCES'), ('TRIGGER'), ('MAINTAIN')
      ) as privilege(privilege_type)
      where namespace.nspname = 'vault'
        and relation.relkind in ('r', 'p', 'v', 'm', 'f')
        and pg_catalog.has_table_privilege(
          v_role_name,
          relation.oid,
          privilege.privilege_type
        )
      union all
      select format(
        '%s.%I %s',
        relation.oid::regclass,
        attribute.attname,
        privilege.privilege_type
      )
      from pg_catalog.pg_class as relation
      join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
      join pg_catalog.pg_attribute as attribute on attribute.attrelid = relation.oid
      cross join lateral (values
        ('SELECT'), ('INSERT'), ('UPDATE'), ('REFERENCES')
      ) as privilege(privilege_type)
      where namespace.nspname = 'vault'
        and relation.relkind in ('r', 'p', 'v', 'm', 'f')
        and attribute.attnum > 0
        and not attribute.attisdropped
        and pg_catalog.has_column_privilege(
          v_role_name,
          relation.oid,
          attribute.attnum,
          privilege.privilege_type
        )
      union all
      select format('%s %s', relation.oid::regclass, privilege.privilege_type)
      from pg_catalog.pg_class as relation
      join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
      cross join lateral (values ('USAGE'), ('SELECT'), ('UPDATE')) as privilege(privilege_type)
      where namespace.nspname = 'vault'
        and relation.relkind = 'S'
        and pg_catalog.has_sequence_privilege(
          v_role_name,
          relation.oid,
          privilege.privilege_type
        )
      union all
      select format('%s EXECUTE', procedure.oid::regprocedure)
      from pg_catalog.pg_proc as procedure
      join pg_catalog.pg_namespace as namespace on namespace.oid = procedure.pronamespace
      where namespace.nspname = 'vault'
        and pg_catalog.has_function_privilege(v_role_name, procedure.oid, 'EXECUTE')
    ) as finding;

    if v_finding is not null then
      raise insufficient_privilege using
        message = format('vault_%s_retains_access', v_role_name),
        detail = v_finding,
        hint = 'Inspect supabase/audit_access.sql for the effective privilege and its grantor.';
    end if;
  end loop;

  -- The positive side is intentionally explicit. If a Vault upgrade changes
  -- either dependency, require review instead of silently widening access.
  select min(finding.finding)
  into v_finding
  from (
    select 'schema vault USAGE is missing' as finding
    where not pg_catalog.has_schema_privilege(
      'ainigma_function_owner',
      'vault',
      'USAGE'
    )
    union all
    select 'schema vault CREATE'
    where pg_catalog.has_schema_privilege(
      'ainigma_function_owner',
      'vault',
      'CREATE'
    )
    union all
    select format('%s %s', relation.oid::regclass, privilege.privilege_type)
    from pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    cross join lateral (values
      ('SELECT'), ('INSERT'), ('UPDATE'), ('DELETE'),
      ('TRUNCATE'), ('REFERENCES'), ('TRIGGER'), ('MAINTAIN')
    ) as privilege(privilege_type)
    where namespace.nspname = 'vault'
      and relation.relkind in ('r', 'p', 'v', 'm', 'f')
      and pg_catalog.has_table_privilege(
        'ainigma_function_owner',
        relation.oid,
        privilege.privilege_type
      )
    union all
    select format(
      '%s.%I %s',
      relation.oid::regclass,
      attribute.attname,
      privilege.privilege_type
    )
    from pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    join pg_catalog.pg_attribute as attribute on attribute.attrelid = relation.oid
    cross join lateral (values
      ('SELECT'), ('INSERT'), ('UPDATE'), ('REFERENCES')
    ) as privilege(privilege_type)
    where namespace.nspname = 'vault'
      and relation.relkind in ('r', 'p', 'v', 'm', 'f')
      and attribute.attnum > 0
      and not attribute.attisdropped
      and pg_catalog.has_column_privilege(
        'ainigma_function_owner',
        relation.oid,
        attribute.attnum,
        privilege.privilege_type
      )
      and not (
        relation.oid = 'vault.decrypted_secrets'::regclass
        and attribute.attname in ('id', 'decrypted_secret')
        and privilege.privilege_type = 'SELECT'
      )
    union all
    select 'vault.decrypted_secrets.id SELECT is missing'
    where not pg_catalog.has_column_privilege(
      'ainigma_function_owner',
      'vault.decrypted_secrets',
      'id',
      'SELECT'
    )
    union all
    select 'vault.decrypted_secrets.decrypted_secret SELECT is missing'
    where not pg_catalog.has_column_privilege(
      'ainigma_function_owner',
      'vault.decrypted_secrets',
      'decrypted_secret',
      'SELECT'
    )
    union all
    select format('%s %s', relation.oid::regclass, privilege.privilege_type)
    from pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    cross join lateral (values ('USAGE'), ('SELECT'), ('UPDATE')) as privilege(privilege_type)
    where namespace.nspname = 'vault'
      and relation.relkind = 'S'
      and pg_catalog.has_sequence_privilege(
        'ainigma_function_owner',
        relation.oid,
        privilege.privilege_type
      )
    union all
    select format('%s EXECUTE', procedure.oid::regprocedure)
    from pg_catalog.pg_proc as procedure
    join pg_catalog.pg_namespace as namespace on namespace.oid = procedure.pronamespace
    where namespace.nspname = 'vault'
      and procedure.oid <>
        'vault._crypto_aead_det_decrypt(bytea,bytea,bigint,bytea,bytea)'::regprocedure
      and pg_catalog.has_function_privilege(
        'ainigma_function_owner',
        procedure.oid,
        'EXECUTE'
      )
    union all
    select 'vault._crypto_aead_det_decrypt EXECUTE is missing'
    where not pg_catalog.has_function_privilege(
      'ainigma_function_owner',
      'vault._crypto_aead_det_decrypt(bytea,bytea,bigint,bytea,bytea)',
      'EXECUTE'
    )
  ) as finding;

  if v_finding is not null then
    raise insufficient_privilege using
      message = 'vault_function_owner_access_drift',
      detail = v_finding,
      hint = 'Keep the positive Vault allowlist in supabase/roles.sql synchronized with the HMAC functions.';
  end if;
end
$vault_access$;
