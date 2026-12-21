begin;
\ir fixtures/toolkit.sql
select extensions.no_plan();

select t.remember(name, gen_random_uuid()::text)
from unnest(array['sandbox', 'process', 'legacy', 'builder', 'endpoint', 'revision',
  'ingress', 'relay', 'session']) as name;

create role managed_sandbox_test login;
create role managed_legacy_test login;
select t.denied('ainigma_maintenance', $$select private.register_managed_worker_host(
  t.id('sandbox'), 'managed_sandbox_test', 'sandbox', 'worker-test')$$,
  'PT400', 'worker_login_role_capability_missing', 'track registration requires a worker login');
grant ainigma_instance_worker to managed_sandbox_test, managed_legacy_test;
select t.denied('ainigma_instance_worker', $$select private.register_managed_worker_host(
  t.id('sandbox'), 'managed_sandbox_test', 'sandbox', 'worker-test')$$,
  '42501', null, 'a sandbox cannot grant itself access to a track');
select t.denied('ainigma_maintenance', $$select private.register_worker_host(
  t.id('sandbox'), 'managed_sandbox_test', 'instance_worker', 'sandbox')$$,
  'PT400', 'invalid_worker_offering_scope', 'the original registration still requires one offering');
select t.denied('ainigma_maintenance', $$select private.register_managed_worker_host(
  t.id('sandbox'), 'managed_sandbox_test', 'sandbox', null)$$,
  'PT400', 'track_key_required', 'a missing track never grants wildcard access');
select t.is('ainigma_maintenance', $$select private.register_managed_worker_host(
  t.id('sandbox'), 'managed_sandbox_test', 'sandbox', 'worker-test')$$,
  t.id('sandbox'), 'maintenance can authorize a sandbox before publishing a track');
select t.is('ainigma_maintenance', $$select private.register_managed_worker_host(
  t.id('sandbox'), 'managed_sandbox_test', 'sandbox', 'worker-test')$$,
  t.id('sandbox'), 'an identical registration is retryable');
select t.denied('ainigma_maintenance', $$select private.register_managed_worker_host(
  t.id('sandbox'), 'managed_sandbox_test', 'sandbox', 'other-track')$$,
  'PT409', 'worker_registration_conflict', 'registration cannot change the approved track');
select t.denied('ainigma_maintenance', $$select private.bind_instance_worker_offering(
  t.id('sandbox'), t.offering_id('a'))$$,
  'PT409', 'worker_offering_binding_conflict', 'the legacy transition cannot rebind a managed worker');
select t.denied('ainigma_maintenance', $$select private.register_worker_host(
  t.id('sandbox'), 'managed_sandbox_test', 'instance_worker', 'sandbox', t.offering_id('a'))$$,
  'PT409', 'worker_registration_conflict', 'offering registration cannot replace managed scope');
select extensions.throws_ok($$update private.managed_worker_hosts set track_key = 'other-track'
  where worker_host_id = t.id('sandbox')$$, '55000', 'private.managed_worker_hosts is append-only',
  'durable sandbox scope is immutable');
insert into private.worker_hosts(worker_host_id, database_login_role, worker_kind, host_label)
values (t.id('legacy'), 'managed_legacy_test', 'instance_worker', 'legacy');
select t.denied('ainigma_maintenance', $$select private.register_managed_worker_host(
  t.id('legacy'), 'managed_legacy_test', 'legacy', 'worker-test')$$,
  'PT409', 'worker_registration_conflict', 'an unbound legacy host cannot acquire managed authority');
select t.denied('ainigma_maintenance', $$select private.register_worker_ingress_endpoint(
  t.id('endpoint'), t.id('legacy'), t.id('revision'), 'local_unix', '/run/test.sock', 701)$$,
  'PT404', 'instance_worker_not_found', 'an unbound legacy host cannot register a route');
select t.is('ainigma_maintenance', $$select private.register_worker_ingress_endpoint(
  t.id('endpoint'), t.id('sandbox'), t.id('revision'), 'local_unix',
  '/run/test.sock', 701, null, null, null, true)$$, t.id('endpoint'),
  'the authorized sandbox can receive ingress before an offering exists');
select t.act('ainigma_maintenance',
  $$select private.register_worker_task_support(t.id('sandbox'), 'instance')$$);

-- One pgTAP connection represents the worker logins, as in core_30. Runtime
-- calls always resolve the registered host via session_user and check leases.
update private.worker_hosts set database_login_role = session_user where worker_host_id = t.id('sandbox');
select t.is('ainigma_instance_worker', $$select private.start_worker_process(t.id('process'))$$,
  t.id('sandbox'), 'the sandbox starts before publication');
select t.returns('ainigma_instance_worker', $$select * from private.claim_next_task_work(
  t.id('process'), 'provision_instance')$$, '[]', 'a new track needs no placeholder work');

select t.register_pepper();
update private.worker_hosts set database_login_role = 'managed_sandbox_test' where worker_host_id = t.id('sandbox');
insert into private.worker_hosts(worker_host_id, database_login_role, worker_kind, host_label)
values (t.id('builder'), session_user, 'artifact_builder', 'builder');

-- Each offering gets its own release, participant, generation and completed
-- build. Only the builder's exact snapshot registration is deployment-specific.
create function t.queue_sandbox(
  p_name text, p_track text, p_managed boolean, p_source boolean,
  p_version text default '1.0.0', p_service jsonb default null, p_limits jsonb default null
)
returns void language plpgsql set search_path = ''
as $function$
declare
  v_offering uuid := private.provision_live_offering(p_name, p_track, p_name, t.user_id('staff'));
  v_digest text := encode(sha256(convert_to(p_name, 'UTF8')), 'hex');
  v_release uuid := private.register_track_release(p_track, v_digest, v_digest,
    case when p_source then 'source://sha256/' || v_digest else 'artifact://test' end);
  v_task private.tasks;
  v_profile uuid;
  v_generation uuid;
  v_operation uuid;
  v_process uuid := gen_random_uuid();
  v_lease uuid;
  v_image text := encode(sha256(convert_to(p_name || '-image', 'UTF8')), 'hex');
  v_contract jsonb := jsonb_build_object('task_version', p_version) ||
    '{"task_key":"sandbox-test","backend":"instance","category_key":"http",
    "submission_deadline":"2099-01-01T00:00:00Z","points":{"numerator":100,"denominator":1},
    "stages":[{"stage_key":"flag","stage_type":"generated_answer","is_required":true,
      "weight":1,"normalizer":"exact-v1","verifier_kind":"generated","max_answer_bytes":256}]}'::jsonb;
begin
  if p_managed then perform private.pin_managed_offering(v_offering); end if;
  if p_service is not null then
    v_contract := v_contract || jsonb_build_object('service', p_service);
  end if;
  if p_limits is not null then
    v_contract := v_contract || jsonb_build_object('sandbox_limits', p_limits);
  end if;
  perform private.publish_task_release(p_track || '-' || p_name, v_release,
    jsonb_build_array(v_contract), null);
  select task.* into strict v_task from private.tasks as task where task.offering_id = v_offering;
  if p_managed then
    v_profile := private.enroll_managed_participant(v_offering, clock_timestamp() + interval '10 minutes');
    v_generation := private.request_managed_task_generation(
      v_profile, v_task.id, v_task.task_version_id, 'request-' || p_name);
  else
    v_profile := t.profile('memberCourseA');
    perform private.add_offering_membership(v_offering, v_profile, 'participant', t.profile('staff'), 'fixture');
    v_generation := t.value('memberCourseA', format(
      'select generation_id from public.request_task_generation(%L, %L, %L)',
      v_task.id, p_version, 'request-' || p_name))::uuid;
  end if;
  perform private.register_worker_task_support(t.id('builder'), 'instance', '{}',
    case when p_source then jsonb_build_object('source_track', p_track) else '{}'::jsonb end);
  perform private.start_worker_process(v_process);
  if p_source then
    insert into private.worker_release_registrations(worker_host_id, process_generation, release_digest)
    values (t.id('builder'), v_process, v_digest);
  end if;
  select operation_id into strict v_operation from private.task_generation_operations
  where generation_id = v_generation and operation_kind = 'build_task_artifact';
  select lease_token into strict v_lease from private.claim_task_artifact_build(v_operation, v_process);
  perform private.register_generated_task_verifier(v_operation, v_lease, 'flag', 'answer-' || p_name, t.id('pepper'));
  perform private.complete_task_artifact_build(v_operation, v_lease, 'sha256:' || v_image, v_image);
  perform t.remember(p_name || '-generation', v_generation::text);
  perform t.remember(p_name || '-offering', v_offering::text);
  perform t.remember(p_name || '-release', v_release::text);
  perform t.remember(p_name || '-operation', operation_id::text)
  from private.task_generation_operations
  where generation_id = v_generation and operation_kind = 'provision_instance';
end
$function$;

select private.register_track('other-track');
select t.queue_sandbox('other', 'other-track', true, true);
select t.remember('course-service', '{"port":2222,"readiness":{"type":"ssh"}}');
select t.queue_sandbox('course', 'worker-test', false, true, '1.0.1', t.ref('course-service')::jsonb, '{"cpus":2}');
select t.queue_sandbox('artifact', 'worker-test', true, false);
select t.remember('managed-service', '{"port":65535,"readiness":{"type":"tcp"}}');
select t.queue_sandbox('first', 'worker-test', true, true, '1.0.2', t.ref('managed-service')::jsonb, '{"memory_mib":768}');
select t.queue_sandbox('second', 'worker-test', true, true, '1.0.2', t.ref('managed-service')::jsonb, '{"memory_mib":768}');
update private.worker_hosts set database_login_role = 'test_builder' where worker_host_id = t.id('builder');

-- Neither a compatibility label nor a missing offering is an authorization.
update private.worker_hosts set database_login_role = session_user where worker_host_id = t.id('legacy');
select private.register_worker_task_support(t.id('legacy'), 'instance', '{}', '{"source_track":"worker-test"}');
select t.act('ainigma_instance_worker', $$select private.start_worker_process(t.id('process'))$$);
select t.returns('ainigma_instance_worker', $$select * from private.claim_next_task_work(
  t.id('process'), 'provision_instance')$$, '[]', 'legacy workers cannot discover managed work');
select t.denied('ainigma_instance_worker', $$select * from private.claim_task_instance_provision(
  t.id('first-operation'), t.id('process'))$$,
  'PT403', 'worker_offering_mismatch', 'a compatible legacy worker cannot claim a known operation');
savepoint course_service;
select t.act('ainigma_maintenance', $$select private.bind_instance_worker_offering(
  t.id('legacy'), t.id('course-offering'))$$);
select t.returns('ainigma_instance_worker', $$select operation_id, claim->'service' as service, claim->'sandbox_limits' as limits
  from private.claim_next_task_work(t.id('process'), 'provision_instance')$$,
  jsonb_build_object('operation_id', t.id('course-operation'), 'service', t.ref('course-service')::jsonb,
    'limits', '{"cpus":2}'::jsonb),
  'a course claim carries its SSH service and CPU limit while leaving memory to the worker');
rollback to savepoint course_service;
select t.act('ainigma_maintenance', $$select private.bind_instance_worker_offering(
  t.id('legacy'), t.offering_id('a'))$$);
select t.denied('ainigma_instance_worker', $$select * from private.claim_task_instance_provision(
  t.id('first-operation'), t.id('process'))$$,
  'PT403', 'worker_offering_mismatch', 'binding one offering never grants managed track scope');
update private.worker_hosts set database_login_role = 'managed_legacy_test' where worker_host_id = t.id('legacy');
update private.worker_hosts set database_login_role = session_user where worker_host_id = t.id('sandbox');
select t.denied('ainigma_instance_worker', format(
  'select * from private.claim_task_instance_provision(%L, %L)', t.id(name || '-operation'), t.id('process')),
  'PT403', 'worker_offering_mismatch', 'direct claim refuses ' || reason)
from (values ('other', 'another track'), ('course', 'a rolling offering on this track'),
             ('artifact', 'a managed offering without a source release')) as denied(name, reason);

select t.returns('ainigma_instance_worker', $$select * from private.claim_next_task_work(
  t.id('process'), 'provision_instance')$$, '[]', 'a scoped sandbox without a serving route skips queued work');
insert into private.ingress_hosts(ingress_host_id, database_login_role, expected_peer_uid, host_label)
values (t.id('ingress'), session_user, 700, 'ingress-test');
select t.act('ainigma_ingress', $$select private.start_ingress_process(t.id('relay'))$$);
select private.bind_ingress_worker_endpoint(t.id('ingress'), t.id('endpoint'));
select t.act('ainigma_ingress', $$select private.heartbeat_ingress_process(t.id('relay'))$$);
select t.act('ainigma_instance_worker', $$select private.heartbeat_worker_process(t.id('process'))$$);
select t.remember('operation', work->>'operation_id'),
  t.remember('lease', work#>>'{claim,provision_lease_token}'),
  t.remember('instance', work#>>'{claim,instance_id}'),
  t.remember('incarnation', work#>>'{claim,instance_incarnation}'),
  t.remember('first-claimed-service', coalesce(work#>'{claim,service}', 'null'::jsonb)::text),
  t.remember('first-claimed-limits', (work#>'{claim,sandbox_limits}')::text)
from t.rows('ainigma_instance_worker', $$select * from private.claim_next_task_work(
  t.id('process'), 'provision_instance')$$) as work;
select extensions.is(t.id('operation'), t.id('first-operation'), 'delivery skips incompatible offerings');
select extensions.is(t.ref('first-claimed-service')::jsonb, t.ref('managed-service')::jsonb,
  'a scoped worker receives the TCP service pinned to its claimed generation');
select extensions.is(t.ref('first-claimed-limits')::jsonb, '{"memory_mib":768}'::jsonb,
  'a scoped claim carries its own pinned memory limit and inherits CPU settings');
select t.is('ainigma_instance_worker', $$select deadline_epoch is not null from private.get_task_instance_input(
  t.id('operation'), t.id('lease'))$$, true, 'the scoped lease reads its managed image and deadline');
select t.lives('ainigma_instance_worker', $$select private.renew_task_instance_provision(
  t.id('operation'), t.id('lease'))$$, 'the scoped provision can renew');

-- Simulate inconsistent provenance without changing the authenticated login,
-- the valid lease or the version mapped in both source releases.
savepoint wrong_release;
update private.task_generations set track_release_id = t.id('second-release')
where generation_id = t.id('first-generation');
select t.denied('ainigma_instance_worker', $$select * from private.get_task_instance_input(
  t.id('operation'), t.id('lease'))$$,
  'PT404', 'task_work_not_found', 'input must come from the release pinned to the offering');
select t.denied('ainigma_instance_worker', $$select private.renew_task_instance_provision(
  t.id('operation'), t.id('lease'))$$,
  'PT403', 'worker_offering_mismatch', 'renewal checks the pinned release');
select t.denied('ainigma_instance_worker', $$select private.complete_task_instance_provision(
  t.id('operation'), t.id('lease'), t.id('instance'), t.id('incarnation'), 'sandbox-one')$$,
  'PT403', 'worker_offering_mismatch', 'completion checks the pinned release');
select t.denied('ainigma_instance_worker', $$select private.fail_task_instance_provision(
  t.id('operation'), t.id('lease'), t.id('instance'), t.id('incarnation'), 'unavailable')$$,
  'PT403', 'worker_offering_mismatch', 'a misrouted worker cannot fail the generation');
rollback to savepoint wrong_release;
select t.act('ainigma_instance_worker', $$select private.complete_task_instance_provision(
  t.id('operation'), t.id('lease'), t.id('instance'), t.id('incarnation'), 'sandbox-one')$$);
select t.returns('ainigma_instance_worker', $$select operation_id, claim->'service' as service
  from private.claim_next_task_work(t.id('process'), 'provision_instance')$$,
  jsonb_build_object('operation_id', t.id('second-operation'), 'service', t.ref('managed-service')::jsonb),
  'one running process claims a second pinned offering without re-registration');
select t.denied('ainigma_publisher',
  $$select private.publish_track_release_tasks(t.id('artifact-release'),
    '[{"task_key":"sandbox-test","task_version":"1.0.0","service":{"port":65535,"readiness":{"type":"tcp"}}}]')$$,
  'PT409', 'release_task_mapping_conflict', 'a published legacy mapping cannot gain a service on retry');
select t.returns('ainigma_instance_worker', $$select * from private.claim_next_task_work(
  t.id('process'), 'provision_instance')$$, '[]', 'unrelated work remains queued');

select t.remember('digest', encode(sha256(
  decode(translate(substr(issued.ticket, 6), '-_', '+/') || '=', 'base64')
), 'hex'))
from private.task_instances as instance
cross join lateral private.issue_managed_ingress_ticket(
  instance.profile_id, instance.task_id, gen_random_uuid(), clock_timestamp() + interval '1 minute') as issued
where instance.instance_id = t.id('instance');
savepoint wrong_route;
update private.task_generations set track_release_id = t.id('second-release')
where generation_id = t.id('first-generation');
select t.is('ainigma_ingress', $$select result_code from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), t.id('session'), t.id('relay'), t.id('instance'))$$,
  'route_unavailable', 'routing checks the worker scope before reserving a session');
rollback to savepoint wrong_route;
select t.is('ainigma_ingress', $$select endpoint_id from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), t.id('session'), t.id('relay'), t.id('instance'))$$,
  t.id('endpoint'), 'managed admission routes to the worker owning this incarnation');
savepoint wrong_claim;
update private.task_generations set track_release_id = t.id('second-release')
where generation_id = t.id('first-generation');
select t.denied('ainigma_instance_worker', $$select * from private.claim_worker_ingress_session(
  t.id('session'), t.id('process'))$$,
  'PT403', 'ingress_session_worker_mismatch', 'the worker rechecks scope after admission');
rollback to savepoint wrong_claim;
select t.is('ainigma_instance_worker', $$select claimed from private.claim_worker_ingress_session(
  t.id('session'), t.id('process'))$$, true, 'the scoped worker accepts the managed session');

select private.close_managed_participant(offering_id, profile_id)
from private.task_instances where instance_id = t.id('instance');
savepoint wrong_cleanup;
update private.task_generations set track_release_id = t.id('second-release')
where generation_id = t.id('first-generation');
select t.returns('ainigma_instance_worker', $$select * from private.claim_next_task_work(
  t.id('process'), 'cleanup_instance')$$, '[]', 'ownership alone cannot claim out-of-scope cleanup');
rollback to savepoint wrong_cleanup;
select t.remember('cleanup', work->>'operation_id'), t.remember('cleanup-lease', work#>>'{claim,lease_token}')
from t.rows('ainigma_instance_worker', $$select * from private.claim_next_task_work(
  t.id('process'), 'cleanup_instance')$$) as work;
select t.lives('ainigma_instance_worker', $$select private.renew_task_instance_cleanup(
  t.id('cleanup'), t.id('cleanup-lease'))$$, 'the owner can renew cleanup after membership closes');
select t.is('ainigma_instance_worker', $$select instance_state from private.complete_task_instance_cleanup(
  t.id('cleanup'), t.id('cleanup-lease'), t.id('instance'), t.id('incarnation'))$$,
  'stopped', 'the scoped worker can finish cleanup after membership closes');

select * from extensions.finish();
rollback;
