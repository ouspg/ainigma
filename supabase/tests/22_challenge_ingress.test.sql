begin;
\ir fixtures/seed_identities.inc
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to authenticated, ainigma_maintenance, ainigma_publisher;
grant ainigma_maintenance, ainigma_publisher to postgres;
select extensions.no_plan();

select set_config('ingress.profile_id', (
  select link.profile_id::text
  from private.auth_user_links as link
  where link.auth_user_id = pg_temp.test_auth_user_id('memberCourseA')
), true);

select extensions.is(
  private.ensure_learner_challenge_credential(current_setting('ingress.profile_id')::uuid),
  1,
  'the bounded credential backfill creates generation one for an active learner'
);
select extensions.is(
  private.ensure_learner_challenge_credential(current_setting('ingress.profile_id')::uuid),
  1,
  'credential backfill is idempotent'
);
select extensions.ok(
  (
    select credential.token ~ '^ain1_[A-Za-z0-9_-]{43}$'
      and extensions.digest(
        pg_catalog.decode(
          pg_catalog.rpad(
            pg_catalog.translate(pg_catalog.substr(credential.token, 6), '-_', '+/'),
            44,
            '='
          ),
          'base64'
        ),
        'sha256'
      ) = credential.token_digest
    from private.learner_challenge_credentials as credential
    where credential.profile_id = current_setting('ingress.profile_id')::uuid
  ),
  'canonical ticket text decodes to the secret used by the indexed digest'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select set_config('ingress.first_ticket', ticket, true)
from public.get_my_challenge_ticket();
select extensions.ok(
  current_setting('ingress.first_ticket') ~ '^ain1_[A-Za-z0-9_-]{43}$',
  'the learner can explicitly retrieve only their canonical ticket'
);
select set_config('ingress.rotated_ticket', ticket, true)
from public.rotate_my_challenge_ticket(1);
select extensions.ok(
  current_setting('ingress.rotated_ticket') <> current_setting('ingress.first_ticket'),
  'rotation replaces the credential secret'
);
select extensions.is(
  (select generation from public.rotate_my_challenge_ticket(1)),
  2,
  'a retry of the immediately preceding rotation is idempotent'
);
select extensions.is(
  (select ticket from public.rotate_my_challenge_ticket(1)),
  current_setting('ingress.rotated_ticket'),
  'an idempotent rotation retry returns the same ticket'
);
select extensions.throws_ok(
  $$select * from public.rotate_my_challenge_ticket(3)$$,
  'PT409',
  'challenge_ticket_generation_conflict',
  'a future or stale non-predecessor generation fails closed'
);
select pg_temp.test_reset_authentication();

select extensions.ok(
  not pg_catalog.has_table_privilege(
    'authenticated', 'private.learner_challenge_credentials', 'SELECT'
  )
  and not pg_catalog.has_table_privilege(
    'ainigma_ingress', 'private.learner_challenge_credentials', 'SELECT'
  ),
  'browser and ingress roles cannot read credential rows directly'
);
select extensions.ok(
  pg_catalog.has_function_privilege(
    'authenticated', 'public.get_my_challenge_ticket()', 'EXECUTE'
  )
  and not pg_catalog.has_function_privilege(
    'anon', 'public.get_my_challenge_ticket()', 'EXECUTE'
  ),
  'only authenticated browser callers receive the ticket RPC grant'
);

set local role ainigma_publisher;
select set_config('ingress.version_id', private.register_assignment_version(
  private.register_assignment_definition('test-course-a', 'ingress-contract'),
  '1.0.0',
  'instance',
  1
)::text, true);
select private.register_assignment_version_subpart(
  current_setting('ingress.version_id')::uuid,
  'answer',
  'learner_answer',
  1,
  true,
  'trim-v1',
  'generated',
  128
);
select private.publish_course_release_assignments(
  pg_temp.test_course_release_id('test-course-a-local'),
  '[{"assignment_key":"ingress-contract","assignment_version":"1.0.0"}]'
);
select private.publish_course_offering_assignments(
  'test-course-a-test-course-a-local',
  '[{"assignment_key":"ingress-contract","group_key":"ingress","submission_deadline":"2099-01-01T00:00:00Z"}]'
);
select pg_temp.test_reset_authentication();
select set_config('ingress.assignment_id', (
  select assignment.id::text
  from private.assignments as assignment
  where assignment.assignment_key = 'ingress-contract'
), true);
set local role ainigma_publisher;
select extensions.is(
  private.publish_assignment_ingress_policy(
    current_setting('ingress.assignment_id')::uuid,
    '{}'::jsonb
  ),
  private.publish_assignment_ingress_policy(
    current_setting('ingress.assignment_id')::uuid,
    '{}'::jsonb
  ),
  'republication reuses an identical immutable effective policy revision'
);
select extensions.throws_ok(
  format(
    'select private.publish_assignment_ingress_policy(%L::uuid, %L::jsonb)',
    current_setting('ingress.assignment_id'),
    '{"typo":1}'
  ),
  'PT400',
  'invalid_ingress_policy',
  'policy publication rejects unknown fields'
);
select pg_temp.test_reset_authentication();

create role ainigma_instance_ingress_pgtap login;
grant ainigma_instance_worker to ainigma_instance_ingress_pgtap;
select set_config('ingress.course_id', (
  select id::text from public.courses where offering_key = 'test-course-a-local'
), true);
set local role ainigma_maintenance;
select extensions.is(
  private.register_worker_host(
    '72000000-0000-0000-0000-000000000001',
    'ainigma_instance_ingress_pgtap',
    'instance_worker',
    'ingress-test-worker',
    current_setting('ingress.course_id')::uuid
  ),
  '72000000-0000-0000-0000-000000000001'::uuid,
  'new instance workers require and retain an explicit offering scope'
);
select extensions.throws_ok(
  $$select private.register_worker_ingress_endpoint(
    '72000000-0000-0000-0000-000000000101',
    '72000000-0000-0000-0000-000000000001',
    '72000000-0000-0000-0000-000000000201',
    'remote_mtls',
    null,
    null,
    'worker.example.invalid',
    443,
    'spiffe://ainigma/worker/test',
    true
  )$$,
  'PT400',
  'invalid_ingress_endpoint',
  'future remote routes cannot be enabled before mTLS transport exists'
);
select extensions.is(
  private.register_worker_ingress_endpoint(
    '72000000-0000-0000-0000-000000000102',
    '72000000-0000-0000-0000-000000000001',
    '72000000-0000-0000-0000-000000000202',
    'local_unix',
    '/run/ainigma-challenge/pgtap.sock',
    621,
    null,
    null,
    null,
    false
  ),
  '72000000-0000-0000-0000-000000000102'::uuid,
  'a local endpoint is registered disabled for staged rollout'
);
select extensions.is(
  private.set_worker_ingress_endpoint_enabled(
    '72000000-0000-0000-0000-000000000102',
    '72000000-0000-0000-0000-000000000202',
    true
  ),
  private.set_worker_ingress_endpoint_enabled(
    '72000000-0000-0000-0000-000000000102',
    '72000000-0000-0000-0000-000000000202',
    true
  ),
  'endpoint enablement is generation-fenced and idempotent'
);
select pg_temp.test_reset_authentication();
select extensions.ok(
  (
    select endpoint.enabled
    from private.worker_ingress_endpoints as endpoint
    where endpoint.endpoint_id = '72000000-0000-0000-0000-000000000102'
  ),
  'the reviewed endpoint becomes eligible without replacing its identity'
);
set local role ainigma_maintenance;
select extensions.throws_ok(
  $$select private.set_worker_ingress_endpoint_enabled(
    '72000000-0000-0000-0000-000000000102',
    '72000000-0000-0000-0000-000000000299',
    false
  )$$,
  'PT409',
  'ingress_endpoint_generation_conflict',
  'a stale generation cannot disable a replacement endpoint'
);
select pg_temp.test_reset_authentication();

select extensions.ok(
  pg_catalog.has_function_privilege(
    'ainigma_maintenance',
    'private.set_worker_ingress_endpoint_enabled(uuid,uuid,boolean)',
    'EXECUTE'
  )
  and not pg_catalog.has_function_privilege(
    'authenticated',
    'private.set_worker_ingress_endpoint_enabled(uuid,uuid,boolean)',
    'EXECUTE'
  ),
  'only maintenance can change endpoint admission state'
);

select extensions.is_empty(
  $$
    select role_row.rolname
    from pg_catalog.pg_roles as role_row
    where role_row.rolname = 'ainigma_ingress'
      and (
        role_row.rolcanlogin
        or role_row.rolsuper
        or role_row.rolbypassrls
        or role_row.rolcreaterole
        or role_row.rolcreatedb
        or role_row.rolreplication
      )
  $$,
  'the ingress capability role cannot log in and has no administrative bypasses'
);

select * from extensions.finish();
rollback;
