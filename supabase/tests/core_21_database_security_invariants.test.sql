begin;

create extension if not exists pgtap with schema extensions;
\ir fixtures/modules.sql

select extensions.plan(25);

select extensions.is_empty(
  $$
    select role_row.rolname
    from pg_catalog.pg_roles as role_row
    where role_row.rolname like 'ainigma\_%' escape '\'
      and exists (
        select 1
        from pg_catalog.pg_auth_members as bootstrap_membership
        join pg_catalog.pg_roles as bootstrap_member
          on bootstrap_member.oid = bootstrap_membership.member
        where bootstrap_membership.roleid = role_row.oid
          and bootstrap_member.rolname = 'postgres'
          and bootstrap_membership.inherit_option
          and bootstrap_membership.set_option
      )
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
      and exists (
        select 1
        from pg_catalog.pg_auth_members as bootstrap_membership
        join pg_catalog.pg_roles as bootstrap_member
          on bootstrap_member.oid = bootstrap_membership.member
        where bootstrap_membership.roleid = member.oid
          and bootstrap_member.rolname = 'postgres'
          and bootstrap_membership.inherit_option
          and bootstrap_membership.set_option
      )
      and exists (
        select 1
        from pg_catalog.pg_auth_members as bootstrap_membership
        join pg_catalog.pg_roles as bootstrap_member
          on bootstrap_member.oid = bootstrap_membership.member
        where bootstrap_membership.roleid = granted.oid
          and bootstrap_member.rolname = 'postgres'
          and bootstrap_membership.inherit_option
          and bootstrap_membership.set_option
      )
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
      pg_catalog.pg_get_function_identity_arguments(procedure.oid) as arguments,
      pg_catalog.pg_get_userbyid(procedure.proowner) as owner
    from pg_catalog.pg_proc as procedure
    join pg_catalog.pg_namespace as namespace on namespace.oid = procedure.pronamespace
    where namespace.nspname in ('public', 'private')
      and procedure.prosecdef
      and pg_catalog.pg_get_userbyid(procedure.proowner) <> 'ainigma_function_owner'
      -- The teaching module's Realtime adapter exists only where it is loaded.
      and procedure.oid is distinct from
        pg_catalog.to_regprocedure('private.send_participant_activity_broadcast(uuid,bigint)')
      -- Only the range module needs to mutate Vault through the installer.
      and procedure.oid is distinct from
        pg_catalog.to_regprocedure('private.range_provider_write(uuid,text,text,text)')
      and procedure.oid not in (
        'private.send_work(text,jsonb,integer)'::regprocedure,
        'private.read_work(text,jsonb)'::regprocedure,
        'private.lock_work(text,bigint,integer)'::regprocedure,
        'private.finish_work(text,bigint,integer,integer)'::regprocedure,
        'private.task_queue_delivery(text,uuid,text,integer)'::regprocedure
      )
  $$,
  'only reviewed infrastructure adapters retain their schema-installer owner'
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
    select role_row.rolname, procedure.oid::regprocedure::text as function_name
    from pg_catalog.pg_roles as role_row
    cross join pg_catalog.pg_proc as procedure
    join pg_catalog.pg_namespace as namespace on namespace.oid = procedure.pronamespace
    where role_row.rolname in ('anon', 'authenticated', 'service_role')
      and namespace.nspname = 'private'
      and has_function_privilege(role_row.oid, procedure.oid, 'EXECUTE')
      and not (
        role_row.rolname = 'authenticated'
        and procedure.oid in (
          'private.can_download_task_object(text,text)'::regprocedure
        )
      )
  $$,
  'Data API roles have only reviewed private helper execution grants'
);

select extensions.ok(
  has_table_privilege(
    'ainigma_artifact_storage_uploader', 'storage.objects', 'INSERT'
  )
  and not has_table_privilege(
    'ainigma_artifact_storage_uploader', 'storage.objects', 'SELECT'
  )
  and not has_table_privilege(
    'ainigma_artifact_storage_uploader', 'storage.objects', 'UPDATE'
  )
  and not has_table_privilege(
    'ainigma_artifact_storage_uploader', 'storage.objects', 'DELETE'
  )
  and has_function_privilege(
    'ainigma_artifact_storage_uploader',
    'private.can_upload_task_download_object(text,text)',
    'EXECUTE'
  )
  and not has_function_privilege(
    'ainigma_artifact_storage_uploader',
    'private.register_task_generation_output(uuid,uuid,text,text,text,text,text,text,bigint,jsonb)',
    'EXECUTE'
  ),
  'Storage uploader can insert objects but cannot read, mutate, delete, or use builder SQL RPCs'
);

select extensions.is(
  (
    select bucket.public::text || '/' || bucket.file_size_limit::text
    from storage.buckets as bucket
    where bucket.id = 'task-downloads'
  ),
  'false/52428800',
  'task downloads use the declared private 50 MiB bucket'
);

select extensions.is(
  (
    select count(*)::integer
    from pg_catalog.pg_policy as policy
    where policy.polrelid = 'storage.objects'::regclass
      and policy.polname like 'task_downloads_%'
  ),
  2,
  'Storage objects retain exactly the reviewed task upload and download policies'
);

select extensions.ok(
  exists (
    select 1
    from pg_catalog.pg_class as index_relation
    join pg_catalog.pg_index as index_metadata
      on index_metadata.indexrelid = index_relation.oid
    where index_relation.oid =
      'private.task_generation_outputs_download_object_ref_key'::regclass
      and index_metadata.indisunique
      and index_metadata.indisvalid
      and index_metadata.indpred is not null
  ),
  'download object authorization has a valid partial unique locator index'
);

select extensions.is_empty(
  $$
    select distinct
      role_row.rolname,
      procedure.oid::regprocedure::text as function_name,
      type_namespace.nspname || '.' || argument_type.typname as argument_type
    from pg_catalog.pg_roles as role_row
    cross join pg_catalog.pg_proc as procedure
    join pg_catalog.pg_namespace as function_namespace
      on function_namespace.oid = procedure.pronamespace
    cross join lateral unnest(procedure.proargtypes::oid[]) as input(type_oid)
    join pg_catalog.pg_type as argument_type on argument_type.oid = input.type_oid
    join pg_catalog.pg_namespace as type_namespace on type_namespace.oid = argument_type.typnamespace
    where role_row.rolname in ('anon', 'authenticated')
      and function_namespace.nspname = 'public'
      and has_function_privilege(role_row.oid, procedure.oid, 'EXECUTE')
      and type_namespace.nspname = 'private'
  $$,
  'browser RPC input contracts never depend on private schema types'
);

select extensions.is_empty(
  $$
    select role_row.rolname, procedure.oid::regprocedure::text as function_name
    from pg_catalog.pg_roles as role_row
    cross join pg_catalog.pg_proc as procedure
    join pg_catalog.pg_namespace as namespace on namespace.oid = procedure.pronamespace
    where role_row.rolname like 'ainigma\_%' escape '\'
      and role_row.rolname <> 'ainigma_function_owner'
      and namespace.nspname = 'public'
      and has_function_privilege(role_row.oid, procedure.oid, 'EXECUTE')
  $$,
  'capability roles cannot invoke browser-facing RPCs'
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

select extensions.is_empty(
  $$
    with denied_role as (
      select role_row.oid, role_row.rolname
      from pg_catalog.pg_roles as role_row
      where role_row.rolname in ('anon', 'authenticated', 'service_role')
        or (
          role_row.rolname like 'ainigma\_%' escape '\'
          and role_row.rolname <> 'ainigma_function_owner'
        )
    )
    select
      denied_role.rolname::text,
      'schema vault ' || privilege.privilege_type as finding
    from denied_role
    cross join lateral (values ('USAGE'), ('CREATE')) as privilege(privilege_type)
    where pg_catalog.has_schema_privilege(
      denied_role.oid,
      'vault',
      privilege.privilege_type
    )
    union all
    select
      denied_role.rolname::text,
      relation.oid::regclass::text || ' ' || privilege.privilege_type
    from denied_role
    cross join pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    cross join lateral (values
      ('SELECT'), ('INSERT'), ('UPDATE'), ('DELETE'),
      ('TRUNCATE'), ('REFERENCES'), ('TRIGGER'), ('MAINTAIN')
    ) as privilege(privilege_type)
    where namespace.nspname = 'vault'
      and relation.relkind in ('r', 'p', 'v', 'm', 'f')
      and pg_catalog.has_table_privilege(
        denied_role.oid,
        relation.oid,
        privilege.privilege_type
      )
    union all
    select
      denied_role.rolname::text,
      relation.oid::regclass::text || '.' || attribute.attname || ' ' ||
        privilege.privilege_type
    from denied_role
    cross join pg_catalog.pg_class as relation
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
        denied_role.oid,
        relation.oid,
        attribute.attnum,
        privilege.privilege_type
      )
    union all
    select
      denied_role.rolname::text,
      relation.oid::regclass::text || ' ' || privilege.privilege_type
    from denied_role
    cross join pg_catalog.pg_class as relation
    join pg_catalog.pg_namespace as namespace on namespace.oid = relation.relnamespace
    cross join lateral (values ('USAGE'), ('SELECT'), ('UPDATE')) as privilege(privilege_type)
    where namespace.nspname = 'vault'
      and relation.relkind = 'S'
      and pg_catalog.has_sequence_privilege(
        denied_role.oid,
        relation.oid,
        privilege.privilege_type
      )
    union all
    select
      denied_role.rolname::text,
      procedure.oid::regprocedure::text || ' EXECUTE'
    from denied_role
    cross join pg_catalog.pg_proc as procedure
    join pg_catalog.pg_namespace as namespace on namespace.oid = procedure.pronamespace
    where namespace.nspname = 'vault'
      and pg_catalog.has_function_privilege(denied_role.oid, procedure.oid, 'EXECUTE')
  $$,
  'Data API and capability roles other than the function owner hold no Vault access'
);

select extensions.is_empty(
  $$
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
    select relation.oid::regclass::text || ' ' || privilege.privilege_type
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
    select
      relation.oid::regclass::text || '.' || attribute.attname || ' ' ||
        privilege.privilege_type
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
    select relation.oid::regclass::text || ' ' || privilege.privilege_type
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
    select procedure.oid::regprocedure::text || ' EXECUTE'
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
  $$,
  'the function owner holds exactly the reviewed Vault allowlist'
);

\if :teaching_module
select extensions.ok(
  exists (
    select 1
    from pg_catalog.pg_policy as policy
    where policy.polrelid = 'realtime.messages'::regclass
      and policy.polname = 'participant_activity_broadcast_receive'
      and policy.polcmd = 'r'
      and (select oid from pg_catalog.pg_roles where rolname = 'authenticated') = any(policy.polroles)
      and pg_catalog.pg_get_expr(policy.polqual, policy.polrelid) like '%realtime.topic()%'
      and pg_catalog.pg_get_expr(policy.polqual, policy.polrelid) like '%auth.uid()%'
  )
  and not exists (
    select 1
    from pg_catalog.pg_policy as policy
    where policy.polrelid = 'realtime.messages'::regclass
      and policy.polname <> 'participant_activity_broadcast_receive'
      and policy.polcmd in ('r', '*')
      and (
        0 = any(policy.polroles)
        or (select oid from pg_catalog.pg_roles where rolname = 'authenticated') = any(policy.polroles)
      )
  ),
  'authenticated clients may receive Broadcast only through the reviewed user-topic policy'
);
\else
select extensions.ok(
  not exists (
    select 1
    from pg_catalog.pg_policy as policy
    where policy.polrelid = 'realtime.messages'::regclass
      and policy.polcmd in ('r', '*')
      and (
        0 = any(policy.polroles)
        or (select oid from pg_catalog.pg_roles where rolname = 'authenticated') = any(policy.polroles)
      )
  ),
  'authenticated clients cannot receive Realtime Broadcast messages without the teaching module'
);
\endif

select extensions.ok(
  not exists (
    select 1
    from pg_catalog.pg_policy as policy
    where policy.polrelid = 'realtime.messages'::regclass
      and policy.polcmd in ('a', '*')
      and (
        0 = any(policy.polroles)
        or (select oid from pg_catalog.pg_roles where rolname = 'authenticated') = any(policy.polroles)
      )
  ),
  'authenticated browser clients cannot publish Realtime Broadcast messages'
);

select * from extensions.finish();

rollback;
