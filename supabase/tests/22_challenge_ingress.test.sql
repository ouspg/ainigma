begin;
\ir fixtures/toolkit.sql
select extensions.no_plan();

-- Worker and endpoint identities this suite registers, generated so none is hard-coded.
select t.remember(name, pg_catalog.gen_random_uuid()::text)
from unnest(array[
  'endpoint', 'endpoint_generation', 'ingress_worker_host', 'remote_endpoint', 'remote_endpoint_generation', 'stale_endpoint_generation'
]) as name;

select t.remember('profile_id', t.profile('memberCourseA')::text);

select extensions.is(
  private.ensure_learner_challenge_credential(t.id('profile_id')), 1,
  'the bounded credential backfill creates generation one for an active learner');
select extensions.is(
  private.ensure_learner_challenge_credential(t.id('profile_id')), 1,
  'credential backfill is idempotent');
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
    where credential.profile_id = t.id('profile_id')
  ),
  'canonical ticket text decodes to the secret used by the indexed digest');
select t.remember('first_ticket', result ->> 'ticket')
from t.rows(
  'memberCourseA',
  $$select * from public.get_my_challenge_ticket()$$
) as result;
select t.is('memberCourseA',
  $$select t.ref('first_ticket') ~ '^ain1_[A-Za-z0-9_-]{43}$'$$, true,
  'the learner can explicitly retrieve only their canonical ticket');
select t.remember('rotated_ticket', result ->> 'ticket')
from t.rows(
  'memberCourseA',
  $$select * from public.rotate_my_challenge_ticket(1)$$
) as result;
select t.is('memberCourseA',
  $$select t.ref('rotated_ticket') <> t.ref('first_ticket')$$, true,
  'rotation replaces the credential secret');
select t.is('memberCourseA',
  $$select generation from public.rotate_my_challenge_ticket(1)$$, 2,
  'a retry of the immediately preceding rotation is idempotent');
select t.is('memberCourseA',
  $$select ticket from public.rotate_my_challenge_ticket(1)$$, t.ref('rotated_ticket'),
  'an idempotent rotation retry returns the same ticket');
select t.denied('memberCourseA',
  $$select * from public.rotate_my_challenge_ticket(3)$$, 'PT409',
  'challenge_ticket_generation_conflict',
  'a future or stale non-predecessor generation fails closed');

select t.publish_assignment('ingress-contract');
select t.remember('assignment_id', t.assignment_id('ingress-contract')::text);
select t.is('ainigma_publisher',
  $$select (private.publish_assignment_ingress_policy(t.id('assignment_id'), '{}'::jsonb)) is not distinct from (private.publish_assignment_ingress_policy(
    t.id('assignment_id'), '{}'::jsonb
  ))$$,
  true, 'republication reuses an identical immutable effective policy revision');
select t.denied('ainigma_publisher',
  format(
    'select private.publish_assignment_ingress_policy(%L::uuid, %L::jsonb)',
    t.ref('assignment_id'),
    '{"typo":1}'
  ),
  'PT400', 'invalid_ingress_policy', 'policy publication rejects unknown fields');

create role ainigma_instance_ingress_pgtap login;
grant ainigma_instance_worker to ainigma_instance_ingress_pgtap;
select t.remember('course_id', t.course_id('a')::text);
select t.is('ainigma_maintenance',
  $$select private.register_worker_host(
    t.id('ingress_worker_host'), 'ainigma_instance_ingress_pgtap', 'instance_worker',
    'ingress-test-worker', t.id('course_id')
  )$$,
  t.id('ingress_worker_host'), 'new instance workers require and retain an explicit offering scope');
select t.denied('ainigma_maintenance',
  $$select private.register_worker_ingress_endpoint(
    t.id('remote_endpoint'), t.id('ingress_worker_host'), t.id('remote_endpoint_generation'),
    'remote_mtls', null, null, 'worker.example.invalid', 443, 'spiffe://ainigma/worker/test', true
  )$$,
  'PT400', 'invalid_ingress_endpoint',
  'future remote routes cannot be enabled before mTLS transport exists');
select t.is('ainigma_maintenance',
  $$select private.register_worker_ingress_endpoint(
    t.id('endpoint'), t.id('ingress_worker_host'), t.id('endpoint_generation'), 'local_unix',
    '/run/ainigma-challenge/pgtap.sock', 621, null, null, null, false
  )$$,
  t.id('endpoint'), 'a local endpoint is registered disabled for staged rollout');
select t.is('ainigma_maintenance',
  $$select (private.set_worker_ingress_endpoint_enabled(
    t.id('endpoint'), t.id('endpoint_generation'), true
  )) is not distinct from (private.set_worker_ingress_endpoint_enabled(
    t.id('endpoint'), t.id('endpoint_generation'), true
  ))$$,
  true, 'endpoint enablement is generation-fenced and idempotent');
select extensions.ok(
  (
    select endpoint.enabled
    from private.worker_ingress_endpoints as endpoint
    where endpoint.endpoint_id = t.id('endpoint')
  ),
  'the reviewed endpoint becomes eligible without replacing its identity');
select t.denied('ainigma_maintenance',
  $$select private.set_worker_ingress_endpoint_enabled(
    t.id('endpoint'), t.id('stale_endpoint_generation'), false
  )$$,
  'PT409', 'ingress_endpoint_generation_conflict',
  'a stale generation cannot disable a replacement endpoint');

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
  'the ingress capability role cannot log in and has no administrative bypasses');

select * from extensions.finish();
rollback;