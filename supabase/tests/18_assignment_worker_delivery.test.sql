begin;
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_publisher, ainigma_maintenance, ainigma_artifact_builder, ainigma_vm_worker;
grant ainigma_maintenance, ainigma_artifact_builder, ainigma_vm_worker to postgres;
select extensions.no_plan();
select set_config('delivery.pepper', private.register_assignment_verifier_pepper(
  vault.create_secret('delivery-test-pepper', null, 'Delivery regression', null))::text, true);
set local role ainigma_publisher;
select set_config('delivery.vm_version', private.register_assignment_version(
  private.register_assignment_definition('test-course-a', 'delivery-vm'), '1.0.0', 'vm')::text, true);
select private.register_assignment_version_subpart(current_setting('delivery.vm_version')::uuid,
  'answer', 'learner_answer', 5, true, 'trim-v1', 'generated', 128);
select set_config('delivery.static_version', private.register_assignment_version(
  private.register_assignment_definition('test-course-a', 'delivery-static'), '1.0.0', 'static')::text, true);
select private.register_assignment_version_subpart(current_setting('delivery.static_version')::uuid,
  'answer', 'learner_answer', 5, true, 'trim-v1', 'shared', 128);
select private.register_shared_assignment_verifier(current_setting('delivery.static_version')::uuid,
  'answer', 'right', current_setting('delivery.pepper')::uuid);
select set_config('delivery.other_version', private.register_assignment_version(
  private.register_assignment_definition('test-course-a', 'delivery-other'), '1.0.0', 'static')::text, true);
select private.register_assignment_version(
  private.register_assignment_definition('test-course-a', 'delivery-other-vm'), '1.0.0', 'vm');
select private.publish_course_release_assignments('60000000-0000-0000-0000-000000000001',
  '[{"assignment_key":"delivery-vm","assignment_version":"1.0.0"},
    {"assignment_key":"delivery-static","assignment_version":"1.0.0"},
    {"assignment_key":"delivery-other","assignment_version":"1.0.0"},
    {"assignment_key":"delivery-other-vm","assignment_version":"1.0.0"}]');
select private.publish_course_offering_assignments('test-course-a-local',
  '[{"assignment_key":"delivery-vm","group_key":"delivery","submission_deadline":"2099-01-01T00:00:00Z"},
    {"assignment_key":"delivery-static","group_key":"delivery"},
    {"assignment_key":"delivery-other","group_key":"delivery"},
    {"assignment_key":"delivery-other-vm","group_key":"delivery"}]');
reset role;
select set_config('delivery.assignment', (select id::text from private.assignments where assignment_key = 'delivery-vm'), true);
select set_config('delivery.static', (select id::text from private.assignments where assignment_key = 'delivery-static'), true);
select set_config('delivery.other', (select id::text from private.assignments where assignment_key = 'delivery-other'), true);
select set_config('delivery.other_vm', (select id::text from private.assignments where assignment_key = 'delivery-other-vm'), true);
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
set local role authenticated;
select set_config('delivery.generation', (select generation_id::text from public.request_assignment_generation(
  current_setting('delivery.assignment')::uuid, '1.0.0', 'delivery-first')), true);
reset role;
insert into private.worker_hosts (worker_host_id, database_login_role, worker_kind, host_label)
values ('71000000-0000-0000-0000-000000000001', 'postgres', 'artifact_builder', 'delivery-builder');
set local role ainigma_artifact_builder;
select private.start_worker_process('71000000-0000-0000-0000-000000000101');
select extensions.is((select count(*)::integer from private.claim_next_assignment_work(
  '71000000-0000-0000-0000-000000000101', 'build_assignment_artifact')), 0,
  'unsupported work is not delivered or consumed');
select extensions.throws_ok($$select private.claim_next_assignment_work(
  '71000000-0000-0000-0000-000000000101', 'provision_vm')$$,
  'PT403', 'worker_capability_required', 'builder cannot dequeue VM provisioning');
reset role;
select private.register_worker_assignment_support('71000000-0000-0000-0000-000000000001', 'vm', '1.0.0');
set local role ainigma_artifact_builder;
select set_config('delivery.build_op', operation_id::text, true),
  set_config('delivery.build_token', claim->>'lease_token', true)
from private.claim_next_assignment_work('71000000-0000-0000-0000-000000000101', 'build_assignment_artifact');
select extensions.ok(current_setting('delivery.build_op') <> '', 'compatible builder discovers and claims queued work');
select extensions.ok((select source_ref is not null and image_ref is null
  from private.get_assignment_work_input(current_setting('delivery.build_op')::uuid, current_setting('delivery.build_token')::uuid)),
  'builder loads compiler source from the pinned release');
select private.register_generated_assignment_verifier(current_setting('delivery.build_op')::uuid,
  current_setting('delivery.build_token')::uuid, 'answer', 'unique-flag', current_setting('delivery.pepper')::uuid);
select private.register_assignment_generation_output(current_setting('delivery.build_op')::uuid,
  current_setting('delivery.build_token')::uuid, 'binary', 'download', 'private-object://unique.bin', repeat('a',64), 123);
select private.register_assignment_generation_output(current_setting('delivery.build_op')::uuid,
  current_setting('delivery.build_token')::uuid, 'parameters', 'instruction_data', null, null, null, '{"port":1234}');
select extensions.lives_ok($$select private.register_assignment_generation_output(current_setting('delivery.build_op')::uuid,
  current_setting('delivery.build_token')::uuid, 'parameters', 'instruction_data', null, null, null, '{"port":1234}')$$,
  'identical output registration is idempotent');
select extensions.throws_ok($$select private.register_assignment_generation_output(current_setting('delivery.build_op')::uuid,
  current_setting('delivery.build_token')::uuid, 'parameters', 'instruction_data', null, null, null, '{"port":9999}')$$,
  'PT409', 'assignment_output_conflict', 'published output metadata cannot be replaced');
select extensions.throws_ok($$do $probe$ begin
  perform private.complete_assignment_artifact_build(current_setting('delivery.build_op')::uuid,
    current_setting('delivery.build_token')::uuid, 'private-image://vm-image', repeat('b',64));
  raise exception 'rollback completion';
end $probe$;$$, 'P0001', 'rollback completion', 'completion can roll back with its transaction');
reset role;
select extensions.is((select count(*)::integer from pgmq.q_build_assignment_artifact
  where message->>'operation_id' = current_setting('delivery.build_op')), 1, 'rolled-back completion retains its delivery');
select extensions.is((select status::text from private.assignment_generation_operations
  where operation_id = current_setting('delivery.build_op')::uuid), 'claimed', 'rolled-back completion retains its domain lease');
set local role ainigma_artifact_builder;
select private.complete_assignment_artifact_build(current_setting('delivery.build_op')::uuid,
  current_setting('delivery.build_token')::uuid, 'private-image://vm-image', repeat('b',64));
reset role;
select extensions.is((select count(*)::integer from pgmq.q_build_assignment_artifact
  where message->>'operation_id' = current_setting('delivery.build_op')), 0, 'builder completion removes the live delivery');
select extensions.is((select count(*)::integer from pgmq.a_build_assignment_artifact
  where message->>'operation_id' = current_setting('delivery.build_op')), 1, 'builder completion archives its delivery');
set local role authenticated;
select extensions.is((select count(*)::integer from public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid)),
  0, 'unready VM outputs are not exposed');
reset role;
update private.worker_hosts set database_login_role = 'delivery-builder-login'
where worker_host_id = '71000000-0000-0000-0000-000000000001';
insert into private.worker_hosts (worker_host_id, database_login_role, worker_kind, host_label)
values ('71000000-0000-0000-0000-000000000002', 'postgres', 'vm_worker', 'delivery-vm');
select private.register_worker_assignment_support('71000000-0000-0000-0000-000000000002', 'vm', '1.0.0');
set local role ainigma_vm_worker;
select private.start_worker_process('71000000-0000-0000-0000-000000000102');
select set_config('delivery.vm_op', operation_id::text, true),
  set_config('delivery.vm_token', claim->>'provision_lease_token', true),
  set_config('delivery.instance', claim->>'instance_id', true),
  set_config('delivery.incarnation', claim->>'instance_incarnation', true)
from private.claim_next_assignment_work('71000000-0000-0000-0000-000000000102', 'provision_vm');
select extensions.is((select image_ref from private.get_assignment_work_input(
  current_setting('delivery.vm_op')::uuid, current_setting('delivery.vm_token')::uuid)),
  'private-image://vm-image', 'VM worker consumes the committed builder image');
select extensions.throws_ok($$select private.get_assignment_work_input(
  current_setting('delivery.build_op')::uuid, current_setting('delivery.build_token')::uuid)$$,
  'PT404', 'assignment_work_not_found', 'VM worker cannot use a builder lease');
select extensions.ok(not has_function_privilege(current_user,
  'private.register_generated_assignment_verifier(uuid,uuid,text,text,uuid)', 'EXECUTE'), 'VM worker cannot register flags');
select private.renew_assignment_vm_provision(current_setting('delivery.vm_op')::uuid,
  current_setting('delivery.vm_token')::uuid, 300);
reset role;
select extensions.ok((select vt > clock_timestamp() from pgmq.q_provision_vm
  where message->>'operation_id' = current_setting('delivery.vm_op')), 'domain renewal extends PGMQ visibility');
set local role ainigma_vm_worker;
select private.complete_assignment_vm_provision(current_setting('delivery.vm_op')::uuid,
  current_setting('delivery.vm_token')::uuid, current_setting('delivery.instance')::uuid,
  current_setting('delivery.incarnation')::uuid, 'provider-delivery');
reset role;
select extensions.is((select count(*)::integer from pgmq.a_provision_vm
  where message->>'operation_id' = current_setting('delivery.vm_op')), 1, 'readiness archives the VM delivery atomically');
set local role authenticated;
select extensions.is((select count(*)::integer from public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid)),
  2, 'owner can list committed outputs after readiness');
select extensions.ok((select bool_and(not (to_jsonb(output) ? 'object_ref'))
  from public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid) as output), 'learner API never exposes storage locators');
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000006', true);
select extensions.throws_ok($$select public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid)$$,
  'PT404', 'assignment_not_found', 'nonmember cannot read these outputs');
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
select set_config('delivery.stop', (select control_operation_id::text from public.request_assignment_instance_stop(
  current_setting('delivery.instance')::uuid, 'delivery-stop')), true);
reset role;
set local role ainigma_vm_worker;
select set_config('delivery.cleanup_token', claim->>'lease_token', true)
from private.claim_next_assignment_work('71000000-0000-0000-0000-000000000102', 'cleanup_vm');
select private.complete_assignment_vm_cleanup(current_setting('delivery.stop')::uuid,
  current_setting('delivery.cleanup_token')::uuid, current_setting('delivery.instance')::uuid,
  current_setting('delivery.incarnation')::uuid);
reset role;
select extensions.is((select count(*)::integer from pgmq.a_cleanup_vm
  where message->>'control_operation_id' = current_setting('delivery.stop')), 1, 'cleanup completion archives host-scoped work');

-- Real limiter behavior: no resets between these calls or across regeneration.
set local role authenticated;
select public.request_assignment_generation(current_setting('delivery.static')::uuid, '1.0.0', 'rate-one');
select public.submit_assignment_answer(current_setting('delivery.static')::uuid, 'wrong', 'answer-one');
select public.submit_assignment_answer(current_setting('delivery.static')::uuid, 'wrong', 'answer-two');
select public.request_assignment_generation(current_setting('delivery.static')::uuid, '1.0.0', 'rate-two');
select extensions.throws_ok($$select public.submit_assignment_answer(current_setting('delivery.static')::uuid,
  'wrong', 'answer-three')$$, 'PT429', 'assignment_request_rate_limited', 'regeneration cannot reset the two-per-minute submission budget');
select extensions.lives_ok($$select public.submit_assignment_answer(current_setting('delivery.static')::uuid,
  'wrong', 'answer-one')$$, 'matching replay succeeds while rate limited');
reset role;
update private.assignment_request_limits set recent_requests = array[clock_timestamp() - interval '2 minutes']
where scope_key = 'submission:' || current_setting('delivery.static');
set local role authenticated;
select extensions.lives_ok($$select public.submit_assignment_answer(current_setting('delivery.static')::uuid,
  'wrong', 'answer-three')$$, 'submission budget recovers after its rolling window');
reset role;
delete from private.assignment_request_limits where scope_key = 'generation';
set local role authenticated;
select public.request_assignment_generation(current_setting('delivery.static')::uuid, '1.0.0', 'six-start-' || n)
from generate_series(1,6) as n;
select extensions.throws_ok($$select public.request_assignment_generation(current_setting('delivery.other')::uuid,
  '1.0.0', 'seven-start')$$, 'PT429', 'assignment_request_rate_limited', 'six-per-hour generation budget spans assignments');
select extensions.lives_ok($$select public.request_assignment_generation(current_setting('delivery.static')::uuid,
  '1.0.0', 'six-start-1')$$, 'generation replay does not consume another start');
reset role;

-- Missing deliveries and abandoned pre-instance work cannot hold the slot forever.
delete from private.assignment_request_limits where scope_key = 'generation';
set local role authenticated;
select set_config('delivery.pending', (select generation_id::text from public.request_assignment_generation(
  current_setting('delivery.other_vm')::uuid, '1.0.0', 'stuck-candidate')), true);
select public.request_assignment_instance_stop(current_setting('delivery.instance')::uuid, 'stop-old-again');
reset role;
select extensions.is((select status::text from private.assignment_generations
  where generation_id = current_setting('delivery.pending')::uuid), 'pending', 'stopping an old instance preserves another assignment pending generation');
select pgmq.archive('build_assignment_artifact', msg_id) from pgmq.q_build_assignment_artifact
where message->>'generation_id' = current_setting('delivery.pending');
select private.reconcile_assignment_generation_work(100);
select extensions.ok(exists (select 1 from pgmq.q_build_assignment_artifact as message
  join private.assignment_generation_operations as operation on operation.operation_id::text = message.message->>'operation_id'
  where operation.generation_id = current_setting('delivery.pending')::uuid), 'sweep restores a missing delivery');
update private.assignment_generation_operations set requested_at = clock_timestamp() - interval '16 minutes'
where generation_id = current_setting('delivery.pending')::uuid;
select private.reconcile_assignment_generation_work(100);
select extensions.is((select status::text from private.assignment_generations where generation_id = current_setting('delivery.pending')::uuid),
  'cancelled', 'bounded queue wait clears an abandoned candidate without an instance');
select extensions.is((select slot::text from private.assignment_generations where generation_id = current_setting('delivery.generation')::uuid),
  'current', 'abandoned replacement leaves the current generation unchanged');
set local role authenticated;
select set_config('delivery.retry_generation', (select generation_id::text from public.request_assignment_generation(
  current_setting('delivery.other_vm')::uuid, '1.0.0', 'retry-candidate')), true);
reset role;
update private.worker_hosts set database_login_role = 'delivery-vm-login'
where worker_host_id = '71000000-0000-0000-0000-000000000002';
update private.worker_hosts set database_login_role = 'postgres'
where worker_host_id = '71000000-0000-0000-0000-000000000001';
set local role ainigma_artifact_builder;
select set_config('delivery.retry_op', operation_id::text, true),
  set_config('delivery.old_token', claim->>'lease_token', true)
from private.claim_next_assignment_work('71000000-0000-0000-0000-000000000101', 'build_assignment_artifact');
reset role;
update private.assignment_generation_operations set lease_expires_at = clock_timestamp() - interval '1 second'
where operation_id = current_setting('delivery.retry_op')::uuid;
select private.reconcile_assignment_generation_work(100);
select extensions.is((select status::text from private.assignment_generation_operations
  where operation_id = current_setting('delivery.retry_op')::uuid), 'queued', 'expired pre-instance claim is retryable');
set local role ainigma_artifact_builder;
select private.claim_assignment_artifact_build(current_setting('delivery.retry_op')::uuid,
  '71000000-0000-0000-0000-000000000101');
select extensions.throws_ok($$select private.get_assignment_work_input(current_setting('delivery.retry_op')::uuid,
  current_setting('delivery.old_token')::uuid)$$, 'PT404', 'assignment_work_not_found', 'reclaimed work fences the old lease');
reset role;
update private.assignment_generation_operations set lease_expires_at = clock_timestamp() - interval '1 second', attempt_count = 3
where operation_id = current_setting('delivery.retry_op')::uuid;
select private.reconcile_assignment_generation_work(100);
select extensions.is((select status::text from private.assignment_generations
  where generation_id = current_setting('delivery.retry_generation')::uuid), 'cancelled', 'exhausted abandoned claims release the pending slot');
select * from extensions.finish();
rollback;
