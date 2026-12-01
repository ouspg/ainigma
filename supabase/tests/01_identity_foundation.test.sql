begin;
\ir fixtures/toolkit.sql

select extensions.plan(35);

-- Auth identity rows this suite inserts, generated so none is hard-coded.
select t.remember(name, pg_catalog.gen_random_uuid()::text)
from unnest(array['first_identity', 'second_identity', 'third_identity']) as name;

select extensions.is(
  current_setting('plpgsql.extra_errors'), 'all',
  'PL/pgSQL compiler diagnostics are treated as errors');

select extensions.ok(
  not (select rolcanlogin from pg_roles where rolname = 'ainigma_function_owner'),
  'function owner cannot log in');
select extensions.ok(
  not (select rolbypassrls from pg_roles where rolname = 'ainigma_function_owner'),
  'function owner does not bypass RLS');
select t.new_person('first', 'first@example.test', '{"provider":"github","providers":["github"]}');
select t.new_person('second', 'second@example.test', '{"provider":"github","providers":["github"]}');

select extensions.is(
  (
    select count(*)::bigint
    from public.profiles as profile
    where exists (
      select 1
      from private.auth_user_links as link
      where link.profile_id = profile.id
        and link.auth_user_id in (
          t.user_id('first'),
          t.user_id('second')
        )
    )
  ),
  2::bigint, 'Auth inserts create exactly one profile each');
select extensions.is(
  (
    select count(*)::bigint
    from private.auth_user_links
    where auth_user_id in (
      t.user_id('first'),
      t.user_id('second')
    )
  ),
  2::bigint, 'Auth inserts create exactly one link each');
select extensions.is(
  (
    select count(distinct profile_id)::bigint
    from private.auth_user_links
    where auth_user_id in (
      t.user_id('first'),
      t.user_id('second')
    )
  ),
  2::bigint, 'different Auth users are not merged by metadata');
select t.act('ainigma_maintenance',
  $$select private.ensure_auth_user_profile(t.user_id('first'))$$);

select extensions.is(
  (
    select count(*)::bigint
    from private.auth_user_links
    where auth_user_id in (
      t.user_id('first'),
      t.user_id('second')
    )
  ),
  2::bigint, 'profile reconciliation is idempotent');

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
  t.id('first_identity'),
  '12345678',
  t.user_id('first'),
  '{"sub":"12345678","user_name":"FirstStudent","name":"First Student","email":"first@example.test","email_verified":true}',
  'github',
  clock_timestamp(),
  clock_timestamp()
);
select t.act('ainigma_maintenance', $$select private.sync_auth_identity(t.id('first_identity'))$$);

select extensions.is(
  (
    select profile.display_name
    from public.profiles as profile
    join private.auth_user_links as link on link.profile_id = profile.id
    where link.auth_user_id = t.user_id('first')
  ),
  'First Student', 'provider display name initializes the default profile name');
select t.row_count('private.profile_identifiers',
  jsonb_build_object('kind', 'external_user_id', 'normalized_value', '12345678', 'revoked_at', null),
  1, 'GitHub numeric subject is synchronized as the stable identifier');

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
  t.id('second_identity'),
  'entra-subject-2',
  t.user_id('second'),
  '{"sub":"entra-subject-2","iss":"https://login.microsoftonline.com/test-tenant/v2.0","preferred_username":"EntraStudent","email":"entra.student@university.example","email_verified":true}',
  'azure',
  clock_timestamp(),
  clock_timestamp()
);

select t.row_count('private.profile_identifiers',
  jsonb_build_object('kind', 'external_user_id', 'issuer', 'https://login.microsoftonline.com/test-tenant/v2.0', 'normalized_value', 'entra-subject-2', 'revoked_at', null),
  1, 'a direct SSO subject is synchronized without a provider-specific database adapter');
select extensions.is(
  (
    select count(*)::bigint
    from private.reconcile_auth_identities() as result
    where result.auth_identity_id = t.id('second_identity')
      and result.status = 'synced'
  ),
  1::bigint, 'identity reconciliation includes direct SSO providers');
select t.row_count('private.profile_identifiers',
  jsonb_build_object('kind', 'external_user_handle', 'issuer', 'https://login.microsoftonline.com/test-tenant/v2.0', 'normalized_value', 'entrastudent', 'revoked_at', null),
  1, 'a direct SSO username is synchronized as a provider-neutral handle');
select t.row_count('private.profile_identifiers',
  jsonb_build_object('kind', 'email', 'issuer', 'https://login.microsoftonline.com/test-tenant/v2.0', 'normalized_value', 'entra.student@university.example', 'revoked_at', null),
  1, 'a direct SSO verified email is synchronized');

select extensions.throws_ok(
  $$insert into auth.identities (
    id, provider_id, user_id, identity_data, provider, created_at, updated_at
  )
  values (
    t.id('third_identity'), 'ambiguous-subject', t.user_id('second'),
    '{"sub":"ambiguous-subject","iss":"https://issuer.example.test","preferred_username":"first-student","user_name":"second-student"}',
    'oidc', clock_timestamp(), clock_timestamp()
  )$$,
  '22023', 'ambiguous_external_user_handle',
  'conflicting provider username claims are not resolved by arbitrary precedence');

select t.row_count('private.profile_identifiers',
  jsonb_build_object('kind', 'external_user_handle', 'normalized_value', 'firststudent', 'revoked_at', null),
  1, 'GitHub username is synchronized as a lowercase alias');
select t.row_count('private.profile_identifiers',
  jsonb_build_object('kind', 'email', 'normalized_value', 'first@example.test', 'revoked_at', null),
  1, 'provider-verified email is synchronized');

update public.profiles
set display_name = 'Chosen Name'
where id = (
  select link.profile_id
  from private.auth_user_links as link
  where link.auth_user_id = t.user_id('first')
);

update auth.identities
set identity_data = jsonb_set(
      jsonb_set(identity_data, '{name}', '"Renamed Student"'),
      '{user_name}',
      '"RenamedStudent"'
    ),
    updated_at = clock_timestamp()
where id = t.id('first_identity');
select t.act('ainigma_maintenance', $$select private.sync_auth_identity(t.id('first_identity'))$$);

select extensions.is(
  (
    select profile.display_name
    from public.profiles as profile
    join private.auth_user_links as link on link.profile_id = profile.id
    where link.auth_user_id = t.user_id('first')
  ),
  'Renamed Student', 'provider refresh synchronizes the preferred display name');
select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'external_user_handle'
      and normalized_value = 'firststudent'
      and revoked_at is not null
  ),
  1::bigint, 'renaming a GitHub user retires the old alias');
select t.row_count('private.profile_identifiers',
  jsonb_build_object('kind', 'external_user_handle', 'normalized_value', 'renamedstudent', 'revoked_at', null),
  1, 'renaming a GitHub user creates the new active alias');

update auth.identities
set identity_data = jsonb_set(identity_data, '{email}', '"student@student.oulu.fi"'),
    updated_at = clock_timestamp()
where id = t.id('first_identity');

select extensions.is(
  (
    select count(*)::bigint
    from private.profile_identifiers
    where kind = 'email'
      and normalized_value = 'first@example.test'
      and revoked_at is not null
  ),
  1::bigint, 'replaced provider email retires the previous verified address');
select t.row_count('private.profile_identifiers',
  jsonb_build_object('kind', 'email', 'normalized_value', 'student@student.oulu.fi', 'revoked_at', null),
  1, 'an email added after profile creation becomes an active verified identifier');

update auth.users
set raw_user_meta_data = '{"user_name":"attacker-controlled","offering_role":"owner"}'
where id = t.user_id('first');
select t.act('ainigma_maintenance', $$select private.sync_auth_identity(t.id('first_identity'))$$);

select t.row_count('private.profile_identifiers',
  jsonb_build_object('normalized_value', 'attacker-controlled'), 0,
  'user-editable Auth metadata is not trusted');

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
    profile_id, kind, issuer, scheme_version, normalized_value, verified_at, last_verified_at
  )
  values (
    (select profile_id from private.auth_user_links
     where auth_user_id = t.user_id('first')),
    'external_user_handle',
    'github',
    1,
    'another-active-handle',
    clock_timestamp(),
    clock_timestamp()
  )$$,
  '23505', null, 'a profile cannot have two active handles for one provider');
select extensions.throws_ok(
  $$insert into private.profile_identifiers (
    profile_id, kind, issuer, scheme_version, normalized_value, verified_at, last_verified_at
  )
  values (
    (select profile_id from private.auth_user_links
     where auth_user_id = t.user_id('first')),
    'email',
    'github',
    1,
    'another-active-email@example.test',
    clock_timestamp(),
    clock_timestamp()
  )$$,
  '23505', null, 'a profile cannot have two active emails for one provider');
select extensions.is(
  (
    select pg_get_userbyid(proowner)
    from pg_proc
    where oid = 'private.current_profile_id()'::regprocedure
  ),
  'ainigma_function_owner'::name, 'authorization helper has the dedicated owner');
select extensions.ok(
  (
    select prosecdef
    from pg_proc
    where oid = 'private.current_profile_id()'::regprocedure
  ),
  'authorization helper is security definer');
select extensions.ok(
  (
    select proconfig @> array['search_path=""']::text[]
    from pg_proc
    where oid = 'private.current_profile_id()'::regprocedure
  ),
  'authorization helper has an empty search path');
select extensions.ok(
  not (
    select prosecdef
    from pg_proc
    where oid = 'private.request_auth_user_id()'::regprocedure
  ),
  'Auth UID lookup runs with caller privileges');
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
  4, 'pure identity functions use parsed SQL-standard bodies');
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
        'list_my_offerings',
        'list_offering_roster',
        'get_my_offering_repository',
        'request_my_offering_repository'
      )
      and pg_catalog.oidvectortypes(function_row.proargtypes) like '%uuid%'
  ),
  'public browser RPCs accept no UUID arguments');

select t.denied('authenticated_without_subject',
  $$select * from public.get_my_profile()$$, 'PT401', 'authentication_required',
  'an authenticated database role without a JWT cannot access profile data');
select t.denied('unprovisioned_user',
  $$select * from public.get_my_profile()$$, 'PT403', 'profile_not_provisioned',
  'a JWT for an unknown Auth user cannot access profile data');

select * from extensions.finish();
rollback;