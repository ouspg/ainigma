begin;

create extension if not exists pgtap with schema extensions;

select extensions.plan(13);

select extensions.is_empty(
  $$
    select role_row.rolname
    from pg_catalog.pg_roles as role_row
    where role_row.rolname like 'ainigma\_%' escape '\'
      and (
        role_row.rolsuper
        or role_row.rolinherit
        or role_row.rolcreaterole
        or role_row.rolcreatedb
        or role_row.rolcanlogin
        or role_row.rolreplication
        or role_row.rolbypassrls
      )
  $$,
  'all Ainigma capability roles retain safe non-login attributes'
);

select extensions.is_empty(
  $$
    select member.rolname as member_role, granted.rolname as granted_role
    from pg_catalog.pg_auth_members as membership
    join pg_catalog.pg_roles as member on member.oid = membership.member
    join pg_catalog.pg_roles as granted on granted.oid = membership.roleid
    where member.rolname like 'ainigma\_%' escape '\'
      and granted.rolname like 'ainigma\_%' escape '\'
  $$,
  'Ainigma capability roles do not inherit one another'
);

select extensions.is_empty(
  $$
    select namespace.nspname, relation.relname
    from pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    where namespace.nspname in ('public', 'private')
      and relation.relkind in ('r', 'p')
      and not relation.relrowsecurity
  $$,
  'every application table has row-level security enabled'
);

select extensions.is_empty(
  $$
    select namespace.nspname, relation.relname
    from pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    where namespace.nspname in ('public', 'private')
      and relation.relkind in ('r', 'p')
      and not relation.relforcerowsecurity
  $$,
  'every application table forces row-level security for its owner'
);

select extensions.is_empty(
  $$
    select namespace.nspname, relation.relname
    from pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    where namespace.nspname = 'public'
      and relation.relkind = 'v'
      and not coalesce(relation.reloptions, '{}'::text[]) @> array['security_invoker=true']
  $$,
  'every public view uses invoker security'
);

select extensions.is_empty(
  $$
    select
      namespace.nspname,
      procedure.proname,
      pg_catalog.pg_get_function_identity_arguments(procedure.oid) as arguments
    from pg_catalog.pg_proc as procedure
    join pg_catalog.pg_namespace as namespace on namespace.oid = procedure.pronamespace
    where namespace.nspname in ('public', 'private')
      and procedure.prosecdef
      and not exists (
        select 1
        from unnest(coalesce(procedure.proconfig, '{}'::text[])) as configuration(setting)
        where configuration.setting in ('search_path=', 'search_path=""')
      )
  $$,
  'every application security-definer function has an empty search_path'
);

select extensions.is_empty(
  $$
    select
      namespace.nspname,
      procedure.proname,
      pg_catalog.pg_get_function_identity_arguments(procedure.oid) as arguments
    from pg_catalog.pg_proc as procedure
    join pg_catalog.pg_namespace as namespace on namespace.oid = procedure.pronamespace
    cross join lateral pg_catalog.aclexplode(
      coalesce(procedure.proacl, pg_catalog.acldefault('f', procedure.proowner))
    ) as function_acl
    where namespace.nspname in ('public', 'private')
      and function_acl.grantee = 0
      and function_acl.privilege_type = 'EXECUTE'
  $$,
  'application functions are never executable through PUBLIC defaults'
);

select extensions.is_empty(
  $$
    select role_row.rolname, relation.relname
    from pg_catalog.pg_roles as role_row
    cross join pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    where role_row.rolname in ('anon', 'authenticated', 'service_role')
      and namespace.nspname = 'public'
      and relation.relkind in ('r', 'p', 'v', 'm', 'f')
      and (
        has_table_privilege(
          role_row.oid,
          relation.oid,
          'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN'
        )
        or has_any_column_privilege(
          role_row.oid,
          relation.oid,
          'SELECT,INSERT,UPDATE,REFERENCES'
        )
      )
  $$,
  'Data API roles have no direct public relation access'
);

select extensions.is_empty(
  $$
    select role_row.rolname, relation.relname
    from pg_catalog.pg_roles as role_row
    cross join pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    where role_row.rolname in ('anon', 'authenticated', 'service_role')
      and namespace.nspname = 'private'
      and relation.relkind in ('r', 'p', 'v', 'm', 'f')
      and (
        has_table_privilege(
          role_row.oid,
          relation.oid,
          'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN'
        )
        or has_any_column_privilege(
          role_row.oid,
          relation.oid,
          'SELECT,INSERT,UPDATE,REFERENCES'
        )
      )
  $$,
  'Data API roles have no direct private relation access'
);

select extensions.is_empty(
  $$
    select role_row.rolname, namespace.nspname, relation.relname
    from pg_catalog.pg_roles as role_row
    cross join pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    where role_row.rolname in ('anon', 'authenticated', 'service_role')
      and namespace.nspname in ('public', 'private')
      and relation.relkind = 'S'
      and has_sequence_privilege(role_row.oid, relation.oid, 'USAGE,SELECT,UPDATE')
  $$,
  'Data API roles have no direct application sequence access'
);

select extensions.is_empty(
  $$
    select role_row.rolname, namespace.nspname, relation.relname
    from pg_catalog.pg_roles as role_row
    cross join pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    where role_row.rolname like 'ainigma\_%' escape '\'
      and role_row.rolname not in ('ainigma_function_owner', 'ainigma_maintenance')
      and namespace.nspname in ('public', 'private')
      and relation.relkind in ('r', 'p', 'v', 'm', 'f')
      and has_table_privilege(
        role_row.oid,
        relation.oid,
        'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN'
      )
  $$,
  'worker and publisher roles use RPCs rather than table-level grants'
);

select extensions.is_empty(
  $$
    select role_row.rolname, namespace.nspname, relation.relname
    from pg_catalog.pg_roles as role_row
    cross join pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    where role_row.rolname like 'ainigma\_%' escape '\'
      and role_row.rolname not in (
        'ainigma_function_owner',
        'ainigma_maintenance',
        'ainigma_external_provisioning_worker'
      )
      and namespace.nspname in ('public', 'private')
      and relation.relkind in ('r', 'p', 'v', 'm', 'f')
      and has_any_column_privilege(
        role_row.oid,
        relation.oid,
        'SELECT,INSERT,UPDATE,REFERENCES'
      )
  $$,
  'only the external provisioning worker may hold reviewed column grants'
);

select extensions.is_empty(
  $$
    select
      owner_role.rolname as owner_role,
      namespace.nspname as schema_name,
      grantee.rolname as grantee_role,
      default_privilege.privilege_type
    from pg_catalog.pg_default_acl as default_acl
    join pg_catalog.pg_roles as owner_role on owner_role.oid = default_acl.defaclrole
    join pg_catalog.pg_namespace as namespace on namespace.oid = default_acl.defaclnamespace
    cross join lateral pg_catalog.aclexplode(default_acl.defaclacl) as default_privilege
    left join pg_catalog.pg_roles as grantee on grantee.oid = default_privilege.grantee
    where namespace.nspname in ('public', 'private')
      and (owner_role.rolname = 'postgres' or owner_role.rolname like 'ainigma\_%' escape '\')
      and (
        default_privilege.grantee = 0
        or grantee.rolname in ('anon', 'authenticated', 'service_role')
      )
  $$,
  'application object owners do not auto-grant access to Data API roles'
);

select * from extensions.finish();

rollback;
