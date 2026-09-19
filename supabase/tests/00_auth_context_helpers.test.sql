begin;
\ir fixtures/seed_identities.inc

create extension if not exists pgtap with schema extensions;

select extensions.plan(3);

select extensions.throws_ok(
  $$select pg_temp.test_authenticate_as(
    'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid
  )$$,
  '22023',
  'test_auth_user_not_found',
  'normal impersonation rejects an unknown Auth user'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('owner'));
select extensions.is(
  current_user || ':' || auth.uid()::text || ':' || (auth.jwt() ->> 'sub'),
  'authenticated:' || pg_temp.test_auth_user_id('owner')::text || ':'
    || pg_temp.test_auth_user_id('owner')::text,
  'normal impersonation sets the role and both JWT subject forms'
);

select pg_temp.test_reset_authentication();
select extensions.ok(
  current_user = session_user and auth.uid() is null and auth.jwt() is null,
  'reset restores the connection role and clears both JWT forms'
);

select * from extensions.finish();
rollback;
