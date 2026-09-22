begin;
\ir fixtures/auth_context.inc

create extension if not exists pgtap with schema extensions;

select extensions.plan(60);

select extensions.is(
  current_setting('plpgsql.extra_errors'),
  'all',
  'PL/pgSQL compiler diagnostics are treated as errors'
);

select extensions.has_table('public', 'profiles', 'profiles table exists');
select extensions.has_table('private', 'auth_user_links', 'Auth link table exists');
select extensions.has_table('private', 'profile_identifiers', 'trusted identifier table exists');

select extensions.ok(
  not (select rolcanlogin from pg_roles where rolname = 'ainigma_function_owner'),
  'function owner cannot log in'
);
select extensions.ok(
  not (select rolbypassrls from pg_roles where rolname = 'ainigma_function_owner'),
  'function owner does not bypass RLS'
);
insert into auth.users (
  id,
  aud,
  role,
  email,
  raw_app_meta_data,
  raw_user_meta_data,
  created_at,
  updated_at
)
values
  (
    '10000000-0000-0000-0000-000000000001',
    'authenticated',
    'authenticated',
    'first@example.test',
    '{"provider":"github","providers":["github"]}',
    '{}',
    clock_timestamp(),
    clock_timestamp()
  ),
  (
    '10000000-0000-0000-0000-000000000002',
    'authenticated',
    'authenticated',
    'second@example.test',
    '{"provider":"github","providers":["github"]}',
    '{}',
    clock_timestamp(),
    clock_timestamp()
  );

select extensions.is(
  (
    select count(*)::bigint
    from public.profiles as profile
    where exists (
      select 1
      from private.auth_user_links as link
      where link.profile_id = profile.id
        and link.auth_user_id in (
          '10000000-0000-0000-0000-000000000001',
          '10000000-0000-0000-0000-000000000002'
        )
    )
  ),
  2::bigint,
  'Auth inserts create exactly one profile each'
);
select extensions.is(
  (
    select count(*)::bigint
    from private.auth_user_links
    where auth_user_id in (
      '10000000-0000-0000-0000-000000000001',
      '10000000-0000-0000-0000-000000000002'
    )
  ),
  2::bigint,
  'Auth inserts create exactly one link each'
);
select extensions.is(
  (
    select count(distinct profile_id)::bigint
    from private.auth_user_links
    where auth_user_id in (
      '10000000-0000-0000-0000-000000000001',
      '10000000-0000-0000-0000-000000000002'
    )
  ),
  2::bigint,
  'different Auth users are not merged by metadata'
);

grant ainigma_maintenance to postgres;
set role ainigma_maintenance;
select private.ensure_auth_user_profile('10000000-0000-0000-0000-000000000001');
select pg_temp.test_reset_authentication();
revoke ainigma_maintenance from postgres;

select extensions.is(
  (
    select count(*)::bigint
    from private.auth_user_links
    where auth_user_id in (
      '10000000-0000-0000-0000-000000000001',
      '10000000-0000-0000-0000-000000000002'
    )
  ),
  2::bigint,
  'profile reconciliation is idempotent'
);

insert into auth.identities (
  id,
  provider_id,
  user_id,
  identity_data,
  provider,
  created_at,
  updated_at
)
values (
  '20000000-0000-0000-0000-000000000001',
  '12345678',
  '10000000-0000-0000-0000-000000000001',
  '{"sub":"12345678","user_name":"FirstStudent","name":"First Student","email":"first@example.test","email_verified":true}',
  'github',
  clock_timestamp(),
  clock_timestamp()
);

grant ainigma_maintenance to postgres;
set role ainigma_maintenance;
select private.sync_auth_identity('20000000-0000-0000-0000-000000000001');
select pg_temp.test_reset_authentication();
revoke ainigma_maintenance from postgres;

select extensions.is(
  (
    select profile.display_name
    from public.profiles as profile
    join private.auth_user_links as link on link.profile_id = profile.id
    where link.auth_user_id = '10000000-0000-0000-0000-000000000001'
  ),
  'First Student',
  'provider display name initializes the default profile name'
);
select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'external_user_id'
      and normalized_value = '12345678'
      and revoked_at is null
  ),
  1::bigint,
  'GitHub numeric subject is synchronized as the stable identifier'
);

insert into auth.identities (
  id,
  provider_id,
  user_id,
  identity_data,
  provider,
  created_at,
  updated_at
)
values (
  '20000000-0000-0000-0000-000000000002',
  'entra-subject-2',
  '10000000-0000-0000-0000-000000000002',
  '{"sub":"entra-subject-2","iss":"https://login.microsoftonline.com/test-tenant/v2.0","preferred_username":"EntraStudent","email":"entra.student@university.example","email_verified":true}',
  'azure',
  clock_timestamp(),
  clock_timestamp()
);

select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'external_user_id'
      and issuer = 'https://login.microsoftonline.com/test-tenant/v2.0'
      and normalized_value = 'entra-subject-2'
      and revoked_at is null
  ),
  1::bigint,
  'a direct SSO subject is synchronized without a provider-specific database adapter'
);
select extensions.is(
  (
    select count(*)::bigint
    from private.reconcile_auth_identities() as result
    where result.auth_identity_id = '20000000-0000-0000-0000-000000000002'
      and result.status = 'synced'
  ),
  1::bigint,
  'identity reconciliation includes direct SSO providers'
);
select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'external_user_handle'
      and issuer = 'https://login.microsoftonline.com/test-tenant/v2.0'
      and normalized_value = 'entrastudent'
      and revoked_at is null
  ),
  1::bigint,
  'a direct SSO username is synchronized as a provider-neutral handle'
);
select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'email'
      and issuer = 'https://login.microsoftonline.com/test-tenant/v2.0'
      and normalized_value = 'entra.student@university.example'
      and revoked_at is null
  ),
  1::bigint,
  'a direct SSO verified email is synchronized'
);

select extensions.throws_ok(
  $$insert into auth.identities (
      id,
      provider_id,
      user_id,
      identity_data,
      provider,
      created_at,
      updated_at
    )
    values (
      '20000000-0000-0000-0000-000000000003',
      'ambiguous-subject',
      '10000000-0000-0000-0000-000000000002',
      '{"sub":"ambiguous-subject","iss":"https://issuer.example.test","preferred_username":"first-student","user_name":"second-student"}',
      'oidc',
      clock_timestamp(),
      clock_timestamp()
    )$$,
  '22023',
  'ambiguous_external_user_handle',
  'conflicting provider username claims are not resolved by arbitrary precedence'
);

select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'external_user_handle'
      and normalized_value = 'firststudent'
      and revoked_at is null
  ),
  1::bigint,
  'GitHub username is synchronized as a lowercase alias'
);
select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'email'
      and normalized_value = 'first@example.test'
      and revoked_at is null
  ),
  1::bigint,
  'provider-verified email is synchronized'
);

update public.profiles
set display_name = 'Chosen Name'
where id = (
  select link.profile_id
  from private.auth_user_links as link
  where link.auth_user_id = '10000000-0000-0000-0000-000000000001'
);

update auth.identities
set identity_data = jsonb_set(
      jsonb_set(identity_data, '{name}', '"Renamed Student"'),
      '{user_name}',
      '"RenamedStudent"'
    ),
    updated_at = clock_timestamp()
where id = '20000000-0000-0000-0000-000000000001';

grant ainigma_maintenance to postgres;
set role ainigma_maintenance;
select private.sync_auth_identity('20000000-0000-0000-0000-000000000001');
select pg_temp.test_reset_authentication();
revoke ainigma_maintenance from postgres;

select extensions.is(
  (
    select profile.display_name
    from public.profiles as profile
    join private.auth_user_links as link on link.profile_id = profile.id
    where link.auth_user_id = '10000000-0000-0000-0000-000000000001'
  ),
  'Renamed Student',
  'provider refresh synchronizes the preferred display name'
);
select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'external_user_handle'
      and normalized_value = 'firststudent'
      and revoked_at is not null
  ),
  1::bigint,
  'renaming a GitHub user retires the old alias'
);
select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'external_user_handle'
      and normalized_value = 'renamedstudent'
      and revoked_at is null
  ),
  1::bigint,
  'renaming a GitHub user creates the new active alias'
);

update auth.identities
set identity_data = jsonb_set(identity_data, '{email}', '"student@student.oulu.fi"'),
    updated_at = clock_timestamp()
where id = '20000000-0000-0000-0000-000000000001';

select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'email'
      and normalized_value = 'first@example.test'
      and revoked_at is not null
  ),
  1::bigint,
  'replaced provider email retires the previous verified address'
);
select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'email'
      and normalized_value = 'student@student.oulu.fi'
      and revoked_at is null
  ),
  1::bigint,
  'an email added after profile creation becomes an active verified identifier'
);

update auth.users
set raw_user_meta_data = '{"user_name":"attacker-controlled","course_role":"owner"}'
where id = '10000000-0000-0000-0000-000000000001';

grant ainigma_maintenance to postgres;
set role ainigma_maintenance;
select private.sync_auth_identity('20000000-0000-0000-0000-000000000001');
select pg_temp.test_reset_authentication();
revoke ainigma_maintenance from postgres;

select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where normalized_value = 'attacker-controlled'
  ),
  0::bigint,
  'user-editable Auth metadata is not trusted'
);

select extensions.has_index(
  'private',
  'profile_identifiers',
  'profile_identifiers_active_identity_uidx',
  'active identifiers have a tuple-wide unique index'
);
select extensions.has_index(
  'private',
  'profile_identifiers',
  'profile_identifiers_active_external_user_uidx',
  'a profile has at most one active external user ID per provider'
);
select extensions.has_index(
  'private',
  'profile_identifiers',
  'profile_identifiers_active_provider_fact_uidx',
  'a profile has at most one active handle or email per provider'
);
select extensions.throws_ok(
  $$insert into private.profile_identifiers (
      profile_id,
      kind,
      issuer,
      scheme_version,
      normalized_value,
      verified_at,
      last_verified_at
    )
    values (
      (select profile_id from private.auth_user_links
       where auth_user_id = '10000000-0000-0000-0000-000000000001'),
      'external_user_handle',
      'github',
      1,
      'another-active-handle',
      clock_timestamp(),
      clock_timestamp()
    )$$,
  '23505',
  null,
  'a profile cannot have two active handles for one provider'
);
select extensions.throws_ok(
  $$insert into private.profile_identifiers (
      profile_id,
      kind,
      issuer,
      scheme_version,
      normalized_value,
      verified_at,
      last_verified_at
    )
    values (
      (select profile_id from private.auth_user_links
       where auth_user_id = '10000000-0000-0000-0000-000000000001'),
      'email',
      'github',
      1,
      'another-active-email@example.test',
      clock_timestamp(),
      clock_timestamp()
    )$$,
  '23505',
  null,
  'a profile cannot have two active emails for one provider'
);
select extensions.ok(
  not has_schema_privilege('authenticated', 'private', 'USAGE'),
  'authenticated has no direct private schema access'
);
select extensions.ok(
  not has_table_privilege('anon', 'public.profiles', 'SELECT'),
  'anonymous users cannot select profiles'
);
select extensions.ok(
  not has_table_privilege('anon', 'public.courses', 'SELECT'),
  'anonymous users cannot select courses directly'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'public.profiles', 'SELECT'),
  'authenticated users cannot read profiles directly'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'public.courses', 'SELECT'),
  'authenticated users cannot read courses directly'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'public.profiles', 'INSERT'),
  'authenticated users cannot insert profiles'
);
select extensions.ok(
  not has_column_privilege('authenticated', 'public.profiles', 'display_name', 'UPDATE'),
  'authenticated users cannot update profiles directly'
);
select extensions.ok(
  not has_column_privilege('authenticated', 'public.profiles', 'id', 'UPDATE'),
  'authenticated users cannot update profile identity'
);
select extensions.is(
  (
    select pg_get_userbyid(proowner)
    from pg_proc
    where oid = 'private.current_profile_id()'::regprocedure
  ),
  'ainigma_function_owner'::name,
  'authorization helper has the dedicated owner'
);
select extensions.ok(
  (
    select prosecdef
    from pg_proc
    where oid = 'private.current_profile_id()'::regprocedure
  ),
  'authorization helper is security definer'
);
select extensions.ok(
  (
    select proconfig @> array['search_path=""']::text[]
    from pg_proc
    where oid = 'private.current_profile_id()'::regprocedure
  ),
  'authorization helper has an empty search path'
);
select extensions.ok(
  not (
    select prosecdef
    from pg_proc
    where oid = 'private.request_auth_user_id()'::regprocedure
  ),
  'Auth UID lookup runs with caller privileges'
);
select extensions.is(
  (
    select count(*)::integer
    from pg_proc as function_row
    join pg_language as language_row on language_row.oid = function_row.prolang
    where function_row.oid = any (array[
      'private.report_identity_anomalies()'::regprocedure,
      'private.request_auth_user_id()'::regprocedure,
      'public.get_my_profile()'::regprocedure,
      'public.update_my_profile(text)'::regprocedure
    ])
      and language_row.lanname = 'sql'
      and function_row.prosqlbody is not null
  ),
  4,
  'pure identity functions use parsed SQL-standard bodies'
);
select extensions.ok(
  not has_function_privilege('anon', 'private.current_profile_id()', 'EXECUTE'),
  'anonymous users cannot execute authorization helpers'
);
select extensions.ok(
  not has_function_privilege('authenticated', 'private.ensure_auth_user_profile(uuid)', 'EXECUTE'),
  'browser users cannot execute reconciliation functions'
);
select extensions.ok(
  has_function_privilege('authenticated', 'public.get_my_profile()', 'EXECUTE'),
  'authenticated users can call the profile RPC'
);
select extensions.ok(
  has_function_privilege('anon', 'public.list_available_courses()', 'EXECUTE'),
  'anonymous users can discover published course offerings'
);
select extensions.ok(
  has_function_privilege('authenticated', 'public.list_available_courses()', 'EXECUTE'),
  'authenticated users can discover published course offerings'
);
select extensions.ok(
  not has_function_privilege('anon', 'public.get_my_profile()', 'EXECUTE'),
  'anonymous users cannot call the profile RPC'
);
select extensions.ok(
  has_function_privilege('authenticated', 'public.get_my_course_repository(text)', 'EXECUTE'),
  'authenticated users can inspect their course repository request'
);
select extensions.ok(
  not has_function_privilege('anon', 'public.get_my_course_repository(text)', 'EXECUTE'),
  'anonymous users cannot inspect course repository requests'
);
select extensions.ok(
  has_function_privilege('authenticated', 'public.request_my_course_repository(text)', 'EXECUTE'),
  'authenticated users can request their course repository'
);
select extensions.ok(
  not has_function_privilege('anon', 'public.request_my_course_repository(text)', 'EXECUTE'),
  'anonymous users cannot request course repositories'
);
select extensions.ok(
  not has_function_privilege(
    'ainigma_external_provisioning_worker',
    'private.enqueue_course_repository_provisioning(uuid, uuid)',
    'EXECUTE'
  ),
  'the external provisioning worker cannot request repositories on behalf of learners'
);
select extensions.ok(
  not has_function_privilege(
    'authenticated',
    'private.enqueue_course_repository_provisioning(uuid, uuid)',
    'EXECUTE'
  ),
  'browser users cannot execute the internal repository enqueue function'
);
select extensions.ok(
  not exists (
    select 1
    from pg_proc as function_row
    join pg_namespace as schema_row
      on schema_row.oid = function_row.pronamespace
    where schema_row.nspname = 'public'
      and function_row.proname in (
        'get_my_profile',
        'update_my_profile',
        'list_my_courses',
        'list_course_roster',
        'get_my_course_repository',
        'request_my_course_repository'
      )
      and pg_catalog.oidvectortypes(function_row.proargtypes) like '%uuid%'
  ),
  'public browser RPCs accept no UUID arguments'
);

select extensions.is(
  (
    with expected(function_oid, anonymous_allowed) as (
      values
        ('public.get_my_profile()'::regprocedure, false),
        ('public.update_my_profile(text)'::regprocedure, false),
        ('public.list_available_courses()'::regprocedure, true),
        ('public.list_my_courses()'::regprocedure, false),
        ('public.list_course_roster(text)'::regprocedure, false),
        ('public.request_course_access(text, text)'::regprocedure, false),
        ('public.get_my_course_repository(text)'::regprocedure, false),
        ('public.request_my_course_repository(text)'::regprocedure, false),
        ('public.list_my_course_access_requests()'::regprocedure, false),
        ('public.set_course_enrollment_mode(text, public.course_enrollment_mode)'::regprocedure, false),
        ('public.list_course_access_requests(text, public.course_access_request_status, text)'::regprocedure, false),
        ('public.approve_course_access_requests(text, uuid[])'::regprocedure, false),
        ('public.reject_course_access_requests(text, uuid[], text)'::regprocedure, false)
    )
    select count(*)::integer
    from expected
    where has_function_privilege('anon', function_oid::oid, 'EXECUTE') is distinct from anonymous_allowed
  ),
  0,
  'anonymous access is limited to the published course catalog RPC'
);
select extensions.is(
  (
    with expected(function_oid) as (
      values
        ('public.get_my_profile()'::regprocedure),
        ('public.update_my_profile(text)'::regprocedure),
        ('public.list_available_courses()'::regprocedure),
        ('public.list_my_courses()'::regprocedure),
        ('public.list_course_roster(text)'::regprocedure),
        ('public.request_course_access(text, text)'::regprocedure),
        ('public.get_my_course_repository(text)'::regprocedure),
        ('public.request_my_course_repository(text)'::regprocedure),
        ('public.list_my_course_access_requests()'::regprocedure),
        ('public.set_course_enrollment_mode(text, public.course_enrollment_mode)'::regprocedure),
        ('public.list_course_access_requests(text, public.course_access_request_status, text)'::regprocedure),
        ('public.approve_course_access_requests(text, uuid[])'::regprocedure),
        ('public.reject_course_access_requests(text, uuid[], text)'::regprocedure)
    )
    select count(*)::integer
    from expected
    where not has_function_privilege('authenticated', function_oid::oid, 'EXECUTE')
  ),
  0,
  'authenticated access is explicitly granted to every public application RPC'
);

select pg_temp.test_authenticate_without_subject();
select extensions.throws_ok(
  $$select * from public.get_my_profile()$$,
  'PT401',
  'authentication_required',
  'an authenticated database role without a JWT cannot access profile data'
);
select pg_temp.test_authenticate_as_unprovisioned(
  '10000000-0000-0000-0000-000000000099'
);
select extensions.throws_ok(
  $$select * from public.get_my_profile()$$,
  'PT403',
  'profile_not_provisioned',
  'a JWT for an unknown Auth user cannot access profile data'
);

select * from extensions.finish();
rollback;
