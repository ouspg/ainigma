-- Read-only catalog inventory of effective access for Supabase API roles and
-- every Ainigma capability role. Application roles and non-system schemas are
-- discovered automatically so adding either cannot silently escape the audit.
--
-- Run with:
--   vp exec supabase db query --local --file supabase/audit_access.sql
-- or:
--   vp exec supabase db query --linked --file supabase/audit_access.sql
--
-- Every object section reports a privilege when the role holds USAGE on the
-- containing schema or when the object's ACL names that role directly. The second
-- form is reachable from an RLS policy expression or subquery even though the
-- role cannot reference the schema itself; extension objects that only inherit
-- the default PUBLIC grants in an unreferencable schema are omitted so vendor
-- baselines do not bury the application's own grants. `details ->> 'schema_usage'`
-- and `details ->> 'explicit_grant'` record which of the two applied.
--
-- Every object section carries the raw ACL (`schema_acl`, `relation_acl`,
-- `sequence_acl`, `column_acl`, `function_acl`). ACL entries name their grantor,
-- and PostgreSQL only lets the grantor or the object owner remove an entry, so a
-- grant applied by a Supabase-managed owner (for example `supabase_admin` on
-- `vault`) survives a revoke issued by the migration role.

with audit_roles(role_oid, role_name) as (
  select role_row.oid, role_row.rolname::name
  from pg_catalog.pg_roles as role_row
  where role_row.rolname in ('anon', 'authenticated', 'service_role')
     or role_row.rolname like 'ainigma\_%' escape '\'
),
audit_schemas(schema_name) as (
  select namespace.nspname::name
  from pg_catalog.pg_namespace as namespace
  where namespace.nspname <> 'information_schema'
    and namespace.nspname !~ '^pg_'
),
schema_privileges as (
  select
    'schema'::text as section,
    audit_role.role_name::text,
    namespace.nspname::text as schema_name,
    null::text as object_name,
    privilege.privilege_type::text,
    jsonb_build_object(
      'owner', pg_catalog.pg_get_userbyid(namespace.nspowner),
      'allowed', privilege.allowed,
      'schema_acl', coalesce(to_jsonb(namespace.nspacl), '[]'::jsonb)
    ) as details
  from audit_roles as audit_role
  cross join pg_catalog.pg_namespace as namespace
  cross join lateral (values
    ('USAGE', has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE')),
    ('CREATE', has_schema_privilege(audit_role.role_name, namespace.oid, 'CREATE'))
  ) as privilege(privilege_type, allowed)
  where namespace.nspname in (select schema_name from audit_schemas)
    and privilege.allowed
),
database_privileges as (
  select
    'database'::text as section,
    audit_role.role_name::text,
    null::text as schema_name,
    current_database()::text as object_name,
    privilege.privilege_type::text,
    jsonb_build_object('allowed', privilege.allowed) as details
  from audit_roles as audit_role
  cross join lateral (values
    ('CONNECT', has_database_privilege(audit_role.role_name, current_database(), 'CONNECT')),
    ('CREATE', has_database_privilege(audit_role.role_name, current_database(), 'CREATE')),
    ('TEMPORARY', has_database_privilege(audit_role.role_name, current_database(), 'TEMPORARY'))
  ) as privilege(privilege_type, allowed)
  where privilege.allowed
),
relation_privileges as (
  select
    'relation'::text as section,
    audit_role.role_name::text,
    namespace.nspname::text as schema_name,
    relation.relname::text as object_name,
    privilege.privilege_type::text,
    jsonb_build_object(
      'relkind', relation.relkind,
      'owner', pg_catalog.pg_get_userbyid(relation.relowner),
      'schema_usage', has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE'),
      'relation_acl', coalesce(to_jsonb(relation.relacl), '[]'::jsonb)
    ) as details
  from audit_roles as audit_role
  cross join pg_catalog.pg_class as relation
  join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
  cross join lateral (values
    ('SELECT', has_table_privilege(audit_role.role_name, relation.oid, 'SELECT')),
    ('INSERT', has_table_privilege(audit_role.role_name, relation.oid, 'INSERT')),
    ('UPDATE', has_table_privilege(audit_role.role_name, relation.oid, 'UPDATE')),
    ('DELETE', has_table_privilege(audit_role.role_name, relation.oid, 'DELETE')),
    ('REFERENCES', has_table_privilege(audit_role.role_name, relation.oid, 'REFERENCES')),
    ('TRIGGER', has_table_privilege(audit_role.role_name, relation.oid, 'TRIGGER')),
    ('TRUNCATE', has_table_privilege(audit_role.role_name, relation.oid, 'TRUNCATE')),
    ('MAINTAIN', has_table_privilege(audit_role.role_name, relation.oid, 'MAINTAIN'))
  ) as privilege(privilege_type, allowed)
  cross join lateral (
    select exists (
      select 1
      from pg_catalog.aclexplode(nullif(relation.relacl, '{}'::aclitem[])) as acl_entry
      where acl_entry.grantee = audit_role.role_oid
        and acl_entry.privilege_type = privilege.privilege_type
    ) as granted
  ) as explicit_grant
  where namespace.nspname in (select schema_name from audit_schemas)
    and relation.relkind in ('r', 'p', 'v', 'm', 'f')
    and privilege.allowed
    and (
      has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE')
      or explicit_grant.granted
    )
),
column_privileges as (
  select
    'column'::text as section,
    audit_role.role_name::text,
    namespace.nspname::text as schema_name,
    relation.relname::text || '.' || attribute.attname::text as object_name,
    privilege.privilege_type::text,
    jsonb_build_object(
      'relation', relation.relname,
      'column', attribute.attname,
      'data_type', pg_catalog.format_type(attribute.atttypid, attribute.atttypmod),
      'column_only', not privilege.table_allowed,
      'schema_usage', has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE'),
      'explicit_grant', explicit_grant.granted,
      'column_acl', coalesce(to_jsonb(attribute.attacl), '[]'::jsonb)
    ) as details
  from audit_roles as audit_role
  cross join pg_catalog.pg_class as relation
  join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
  join pg_catalog.pg_attribute as attribute on attribute.attrelid = relation.oid
  cross join lateral (values
    (
      'SELECT',
      has_column_privilege(audit_role.role_name, relation.oid, attribute.attnum, 'SELECT'),
      has_table_privilege(audit_role.role_name, relation.oid, 'SELECT')
    ),
    (
      'INSERT',
      has_column_privilege(audit_role.role_name, relation.oid, attribute.attnum, 'INSERT'),
      has_table_privilege(audit_role.role_name, relation.oid, 'INSERT')
    ),
    (
      'UPDATE',
      has_column_privilege(audit_role.role_name, relation.oid, attribute.attnum, 'UPDATE'),
      has_table_privilege(audit_role.role_name, relation.oid, 'UPDATE')
    ),
    (
      'REFERENCES',
      has_column_privilege(audit_role.role_name, relation.oid, attribute.attnum, 'REFERENCES'),
      has_table_privilege(audit_role.role_name, relation.oid, 'REFERENCES')
    )
  ) as privilege(privilege_type, allowed, table_allowed)
  cross join lateral (
    select exists (
      select 1
      from pg_catalog.aclexplode(nullif(attribute.attacl, '{}'::aclitem[])) as acl_entry
      where acl_entry.grantee = audit_role.role_oid
        and acl_entry.privilege_type = privilege.privilege_type
    ) as granted
  ) as explicit_grant
  where namespace.nspname in (select schema_name from audit_schemas)
    and relation.relkind in ('r', 'p', 'v', 'm', 'f')
    and attribute.attnum > 0
    and not attribute.attisdropped
    and privilege.allowed
    and (not privilege.table_allowed or attribute.attacl is not null)
    and (
      has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE')
      or explicit_grant.granted
    )
),
sequence_privileges as (
  select
    'sequence'::text as section,
    audit_role.role_name::text,
    namespace.nspname::text as schema_name,
    relation.relname::text as object_name,
    privilege.privilege_type::text,
    jsonb_build_object(
      'owner', pg_catalog.pg_get_userbyid(relation.relowner),
      'schema_usage', has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE'),
      'explicit_grant', explicit_grant.granted,
      'sequence_acl', coalesce(to_jsonb(relation.relacl), '[]'::jsonb)
    ) as details
  from audit_roles as audit_role
  cross join pg_catalog.pg_class as relation
  join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
  cross join lateral (values
    ('USAGE', has_sequence_privilege(audit_role.role_name, relation.oid, 'USAGE')),
    ('SELECT', has_sequence_privilege(audit_role.role_name, relation.oid, 'SELECT')),
    ('UPDATE', has_sequence_privilege(audit_role.role_name, relation.oid, 'UPDATE'))
  ) as privilege(privilege_type, allowed)
  cross join lateral (
    select exists (
      select 1
      from pg_catalog.aclexplode(nullif(relation.relacl, '{}'::aclitem[])) as acl_entry
      where acl_entry.grantee = audit_role.role_oid
        and acl_entry.privilege_type = privilege.privilege_type
    ) as granted
  ) as explicit_grant
  where namespace.nspname in (select schema_name from audit_schemas)
    and relation.relkind = 'S'
    and privilege.allowed
    and (
      has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE')
      or explicit_grant.granted
    )
),
function_privileges as (
  select
    'function'::text as section,
    audit_role.role_name::text,
    namespace.nspname::text as schema_name,
    procedure.proname::text as object_name,
    'EXECUTE'::text as privilege_type,
    jsonb_build_object(
      'arguments', pg_catalog.pg_get_function_identity_arguments(procedure.oid),
      'kind', procedure.prokind,
      'security_definer', procedure.prosecdef,
      'owner', pg_catalog.pg_get_userbyid(procedure.proowner),
      'configuration', coalesce(to_jsonb(procedure.proconfig), '[]'::jsonb),
      'schema_usage', has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE'),
      'explicit_grant', explicit_grant.granted,
      'function_acl', coalesce(to_jsonb(procedure.proacl), '[]'::jsonb)
    ) as details
  from audit_roles as audit_role
  cross join pg_catalog.pg_proc as procedure
  join pg_catalog.pg_namespace as namespace on namespace.oid = procedure.pronamespace
  cross join lateral (
    select exists (
      select 1
      from pg_catalog.aclexplode(nullif(procedure.proacl, '{}'::aclitem[])) as acl_entry
      where acl_entry.grantee = audit_role.role_oid
        and acl_entry.privilege_type = 'EXECUTE'
    ) as granted
  ) as explicit_grant
  where namespace.nspname in (select schema_name from audit_schemas)
    and has_function_privilege(audit_role.role_name, procedure.oid, 'EXECUTE')
    and (
      has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE')
      or explicit_grant.granted
    )
),
rls_status as (
  select
    'rls'::text as section,
    null::text as role_name,
    namespace.nspname::text as schema_name,
    relation.relname::text as object_name,
    'STATUS'::text as privilege_type,
    jsonb_build_object(
      'rls_enabled', relation.relrowsecurity,
      'rls_forced', relation.relforcerowsecurity,
      'owner', pg_catalog.pg_get_userbyid(relation.relowner)
    ) as details
  from pg_catalog.pg_class as relation
  join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
  where namespace.nspname in (select schema_name from audit_schemas)
    and relation.relkind in ('r', 'p')
),
policy_rules as (
  select
    'policy'::text as section,
    null::text as role_name,
    policy.schemaname::text as schema_name,
    policy.tablename::text as object_name,
    policy.cmd::text as privilege_type,
    jsonb_build_object(
      'policy', policy.policyname,
      'roles', policy.roles,
      'permissive', policy.permissive,
      'using', policy.qual,
      'with_check', policy.with_check
    ) as details
  from pg_catalog.pg_policies as policy
  where policy.schemaname in (select schema_name from audit_schemas)
),
role_attributes as (
  select
    'role'::text as section,
    role_row.rolname::text as role_name,
    null::text as schema_name,
    null::text as object_name,
    'ATTRIBUTES'::text as privilege_type,
    jsonb_build_object(
      'superuser', role_row.rolsuper,
      'inherit', role_row.rolinherit,
      'create_role', role_row.rolcreaterole,
      'create_db', role_row.rolcreatedb,
      'can_login', role_row.rolcanlogin,
      'replication', role_row.rolreplication,
      'bypass_rls', role_row.rolbypassrls
    ) as details
  from pg_catalog.pg_roles as role_row
  where role_row.rolname in (select role_name from audit_roles)
),
role_memberships as (
  select
    'membership'::text as section,
    member.rolname::text as role_name,
    null::text as schema_name,
    null::text as object_name,
    'GRANTED_ROLE'::text as privilege_type,
    jsonb_build_object(
      'granted_role', granted.rolname,
      'admin_option', membership.admin_option,
      'inherit_option', membership.inherit_option,
      'set_option', membership.set_option
    ) as details
  from pg_catalog.pg_auth_members as membership
  join pg_catalog.pg_roles as member on member.oid = membership.member
  join pg_catalog.pg_roles as granted on granted.oid = membership.roleid
  where member.rolname in (select role_name from audit_roles)
     or granted.rolname in (select role_name from audit_roles)
),
default_privileges as (
  select
    'default_privilege'::text as section,
    case when grant_item.grantee = 0 then 'PUBLIC' else grantee.rolname end::text as role_name,
    coalesce(namespace.nspname, '*')::text as schema_name,
    case default_acl.defaclobjtype
      when 'r' then 'TABLES'
      when 'S' then 'SEQUENCES'
      when 'f' then 'FUNCTIONS'
      when 'T' then 'TYPES'
      when 'n' then 'SCHEMAS'
      else default_acl.defaclobjtype::text
    end as object_name,
    grant_item.privilege_type::text,
    jsonb_build_object(
      'owner_role', owner_role.rolname,
      'grantable', grant_item.is_grantable
    ) as details
  from pg_catalog.pg_default_acl as default_acl
  join pg_catalog.pg_roles as owner_role on owner_role.oid = default_acl.defaclrole
  left join pg_catalog.pg_namespace as namespace on namespace.oid = default_acl.defaclnamespace
  cross join lateral pg_catalog.aclexplode(default_acl.defaclacl) as grant_item
  left join pg_catalog.pg_roles as grantee on grantee.oid = grant_item.grantee
  where default_acl.defaclnamespace = 0
     or namespace.nspname in (select schema_name from audit_schemas)
)
select * from schema_privileges
union all select * from database_privileges
union all select * from relation_privileges
union all select * from column_privileges
union all select * from sequence_privileges
union all select * from function_privileges
union all select * from rls_status
union all select * from policy_rules
union all select * from role_attributes
union all select * from role_memberships
union all select * from default_privileges
order by section, role_name nulls last, schema_name nulls last, object_name nulls last, privilege_type;
