-- Read-only catalog inventory of effective access for Supabase API roles and
-- every Ainigma capability role. Application roles and non-system schemas are
-- discovered automatically so adding either cannot silently escape the audit.
--
-- Run with:
--   vp exec supabase db query --local --file supabase/audit_access.sql
-- or:
--   vp exec supabase db query --linked --file supabase/audit_access.sql

with audit_roles(role_name) as (
  select role_row.rolname::name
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
      'allowed', privilege.allowed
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
      'owner', pg_catalog.pg_get_userbyid(relation.relowner)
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
  where namespace.nspname in (select schema_name from audit_schemas)
    and relation.relkind in ('r', 'p', 'v', 'm', 'f')
    and has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE')
    and privilege.allowed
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
  where namespace.nspname in (select schema_name from audit_schemas)
    and relation.relkind in ('r', 'p', 'v', 'm', 'f')
    and has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE')
    and attribute.attnum > 0
    and not attribute.attisdropped
    and privilege.allowed
    and (not privilege.table_allowed or attribute.attacl is not null)
),
sequence_privileges as (
  select
    'sequence'::text as section,
    audit_role.role_name::text,
    namespace.nspname::text as schema_name,
    relation.relname::text as object_name,
    privilege.privilege_type::text,
    jsonb_build_object('owner', pg_catalog.pg_get_userbyid(relation.relowner)) as details
  from audit_roles as audit_role
  cross join pg_catalog.pg_class as relation
  join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
  cross join lateral (values
    ('USAGE', has_sequence_privilege(audit_role.role_name, relation.oid, 'USAGE')),
    ('SELECT', has_sequence_privilege(audit_role.role_name, relation.oid, 'SELECT')),
    ('UPDATE', has_sequence_privilege(audit_role.role_name, relation.oid, 'UPDATE'))
  ) as privilege(privilege_type, allowed)
  where namespace.nspname in (select schema_name from audit_schemas)
    and relation.relkind = 'S'
    and has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE')
    and privilege.allowed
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
      'configuration', coalesce(to_jsonb(procedure.proconfig), '[]'::jsonb)
    ) as details
  from audit_roles as audit_role
  cross join pg_catalog.pg_proc as procedure
  join pg_catalog.pg_namespace as namespace on namespace.oid = procedure.pronamespace
  where namespace.nspname in (select schema_name from audit_schemas)
    and has_schema_privilege(audit_role.role_name, namespace.oid, 'USAGE')
    and has_function_privilege(audit_role.role_name, procedure.oid, 'EXECUTE')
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
