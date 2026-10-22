begin;
\ir fixtures/table_security.sql
\ir fixtures/seed_identities.sql
\ir fixtures/assignment_catalog.sql

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_publisher;
select extensions.plan(13);

-- Prove the predicates detect real permission changes, including PUBLIC grants.
create temporary table test_privilege_probe (id integer) on commit drop;
alter table test_privilege_probe force row level security;
select extensions.ok(
  not pg_temp.test_rls_enabled('pg_temp.test_privilege_probe')
    and pg_temp.test_rls_forced('pg_temp.test_privilege_probe'),
  'FORCE alone does not imply enabled RLS'
);
grant select (id) on test_privilege_probe to authenticated;
select extensions.ok(
  pg_temp.test_table_privileges_absent('authenticated', array['pg_temp.test_privilege_probe']::regclass[], 'SELECT')
    and has_column_privilege('authenticated', 'pg_temp.test_privilege_probe', 'id', 'SELECT'),
  'table predicates retain their scope when only column grants exist'
);
grant select on test_privilege_probe to public;
select extensions.ok(
  not pg_temp.test_table_privileges_absent('anon', array['pg_temp.test_privilege_probe']::regclass[], 'SELECT'),
  'a PUBLIC grant breaks a table denial'
);
select extensions.ok(
  pg_temp.test_table_privileges_absent('authenticated', array['pg_temp.test_privilege_probe']::regclass[], 'UPDATE'),
  'a SELECT grant does not imply UPDATE'
);
select extensions.ok(
  not pg_temp.test_table_privileges_absent('authenticated', '{}'::regclass[], 'SELECT')
    and not pg_temp.test_table_privileges_absent(
      'authenticated', array['pg_temp.test_privilege_probe', null]::regclass[], 'UPDATE'
    ),
  'empty or incomplete table checks fail closed'
);

create function pg_temp.test_allowed_rpc() returns integer language sql as 'select 1';
create function pg_temp.test_denied_rpc() returns integer language sql as 'select 1';
revoke all on function pg_temp.test_allowed_rpc(), pg_temp.test_denied_rpc() from public;
grant execute on function pg_temp.test_allowed_rpc() to authenticated;
select extensions.ok(
  pg_temp.test_rpc_grants(('authenticated', 'pg_temp.test_allowed_rpc()', true), ('anon', 'pg_temp.test_denied_rpc()', false)),
  'grant cases check every allowed and denied role'
);
grant execute on function pg_temp.test_denied_rpc() to public;
select extensions.ok(
  not pg_temp.test_rpc_grants(('anon', 'pg_temp.test_denied_rpc()', false)),
  'a PUBLIC grant breaks an RPC denial'
);
revoke execute on function pg_temp.test_allowed_rpc() from authenticated;
select extensions.ok(
  not pg_temp.test_rpc_grants(('authenticated', 'pg_temp.test_allowed_rpc()', true)),
  'revoking an expected RPC grant breaks the assertion'
);
select extensions.ok(
  not pg_temp.test_rpc_grants(variadic '{}'::pg_temp.test_rpc_grant[])
    and not pg_temp.test_rpc_grants(
      ('anon', 'pg_temp.test_denied_rpc()', true),
      (null, 'pg_temp.test_denied_rpc()', false),
      ('anon', null, false),
      ('anon', 'pg_temp.test_denied_rpc()', null)
    ),
  'empty or incomplete RPC cases fail closed'
);

select extensions.throws_ok(
  $$select pg_temp.test_auth_user_id('missing-persona')$$,
  'P0002', null, 'missing personas fail before a security scenario runs'
);
select extensions.throws_ok(
  $$select pg_temp.test_auth_user_id(null)$$,
  'P0002', null, 'NULL personas cannot silently select an unauthenticated scenario'
);
-- Fixture input access must never confer the publisher's application authority.
grant select on test_assignment_fixtures to authenticated;
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('owner'));
select extensions.throws_ok(
  $$select * from pg_temp.test_register_assignment_fixture('staff-review-one')$$,
  '42501', null, 'fixture registration cannot elevate an authenticated caller'
);
select pg_temp.test_reset_authentication();
set local role ainigma_publisher;
select extensions.throws_ok(
  $$select pg_temp.test_fixture_manifests(array['staff-review-one', 'missing-assignment'])$$,
  'P0002', null, 'publication input cannot silently omit a missing fixture'
);
select pg_temp.test_reset_authentication();
select * from extensions.finish();
rollback;
