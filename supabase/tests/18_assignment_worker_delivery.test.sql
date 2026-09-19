begin;
\ir fixtures/seed_identities.inc
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_publisher, ainigma_maintenance, ainigma_artifact_builder, ainigma_vm_worker;
grant ainigma_maintenance, ainigma_artifact_builder, ainigma_vm_worker to postgres;
select extensions.no_plan();
select set_config('delivery.pepper', private.register_assignment_verifier_pepper(
  vault.create_secret('delivery-test-pepper', null, 'Delivery regression', null))::text, true);
set local role ainigma_publisher;
select set_config('delivery.vm_version', private.register_assignment_version(
  private.register_assignment_definition('test-course-a', 'delivery-vm'), '1.0.0', 'vm', 5)::text, true);
select private.register_assignment_version_subpart(current_setting('delivery.vm_version')::uuid,
  'answer', 'learner_answer', 5, true, 'trim-v1', 'generated', 128);
select set_config('delivery.static_version', private.register_assignment_version(
  private.register_assignment_definition('test-course-a', 'delivery-static'), '1.0.0', 'static', 5)::text, true);
select private.register_assignment_version_subpart(current_setting('delivery.static_version')::uuid,
  'answer', 'learner_answer', 5, true, 'trim-v1', 'shared', 128);
select private.register_shared_assignment_verifier(current_setting('delivery.static_version')::uuid,
  'answer', 'right', current_setting('delivery.pepper')::uuid);
select set_config('delivery.other_version', private.register_assignment_version(
  private.register_assignment_definition('test-course-a', 'delivery-other'), '1.0.0', 'static', 0)::text, true);
select private.register_assignment_version(
  private.register_assignment_definition('test-course-a', 'delivery-other-vm'), '1.0.0', 'vm', 0);
select private.publish_course_release_assignments(pg_temp.test_course_release_id('test-course-a-local'),
  '[{"assignment_key":"delivery-vm","assignment_version":"1.0.0"},
    {"assignment_key":"delivery-static","assignment_version":"1.0.0"},
    {"assignment_key":"delivery-other","assignment_version":"1.0.0"},
    {"assignment_key":"delivery-other-vm","assignment_version":"1.0.0"}]');
select private.publish_course_offering_assignments('test-course-a-local',
  '[{"assignment_key":"delivery-vm","group_key":"delivery","submission_deadline":"2099-01-01T00:00:00Z"},
    {"assignment_key":"delivery-static","group_key":"delivery"},
    {"assignment_key":"delivery-other","group_key":"delivery"},
    {"assignment_key":"delivery-other-vm","group_key":"delivery"}]');
select pg_temp.test_reset_authentication();
select set_config('delivery.assignment', (select id::text from private.assignments where assignment_key = 'delivery-vm'), true);
select set_config('delivery.static', (select id::text from private.assignments where assignment_key = 'delivery-static'), true);
select set_config('delivery.other', (select id::text from private.assignments where assignment_key = 'delivery-other'), true);
select set_config('delivery.other_vm', (select id::text from private.assignments where assignment_key = 'delivery-other-vm'), true);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select set_config('delivery.generation', (select generation_id::text from public.request_assignment_generation(
  current_setting('delivery.assignment')::uuid, '1.0.0', 'delivery-first')), true);
select pg_temp.test_reset_authentication();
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
select pg_temp.test_reset_authentication();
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
select pg_temp.test_reset_authentication();
select extensions.is((select count(*)::integer from pgmq.q_build_assignment_artifact
  where message->>'operation_id' = current_setting('delivery.build_op')), 1, 'rolled-back completion retains its delivery');
select extensions.is((select status::text from private.assignment_generation_operations
  where operation_id = current_setting('delivery.build_op')::uuid), 'claimed', 'rolled-back completion retains its domain lease');
set local role ainigma_artifact_builder;
select private.complete_assignment_artifact_build(current_setting('delivery.build_op')::uuid,
  current_setting('delivery.build_token')::uuid, 'private-image://vm-image', repeat('b',64));
select pg_temp.test_reset_authentication();
select extensions.is((select count(*)::integer from pgmq.q_build_assignment_artifact
  where message->>'operation_id' = current_setting('delivery.build_op')), 0, 'builder completion removes the live delivery');
select extensions.is((select count(*)::integer from pgmq.a_build_assignment_artifact
  where message->>'operation_id' = current_setting('delivery.build_op')), 1, 'builder completion archives its delivery');
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is((select count(*)::integer from public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid)),
  0, 'unready VM outputs are not exposed');
select pg_temp.test_reset_authentication();
update private.worker_hosts set database_login_role = 'delivery-builder-login'
where worker_host_id = '71000000-0000-0000-0000-000000000001';
insert into private.worker_hosts (worker_host_id, database_login_role, worker_kind, course_id, host_label)
values (
  '71000000-0000-0000-0000-000000000002',
  'postgres',
  'vm_worker',
  (select id from public.courses where offering_key = 'test-course-a-local'),
  'delivery-vm'
);
select private.register_worker_assignment_support('71000000-0000-0000-0000-000000000002', 'vm', '1.0.0');
set local role ainigma_vm_worker;
select private.start_worker_process('71000000-0000-0000-0000-000000000102');
select set_config('delivery.vm_op', operation_id::text, true),
  set_config('delivery.vm_token', claim->>'provision_lease_token', true),
  set_config('delivery.vm_token_old', claim->>'provision_lease_token', true),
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
select pg_temp.test_reset_authentication();
select extensions.ok((select vt > clock_timestamp() from pgmq.q_provision_vm
  where message->>'operation_id' = current_setting('delivery.vm_op')), 'domain renewal extends PGMQ visibility');
-- A replacement process on the same worker host fences the predecessor and
-- recovers its still-invisible delivery immediately. It must not wait for the
-- predecessor's five-minute PGMQ visibility timeout.
set local role ainigma_vm_worker;
select private.start_worker_process('71000000-0000-0000-0000-000000000103');
select set_config('delivery.vm_token', claim->>'provision_lease_token', true)
from private.claim_next_assignment_work(
  '71000000-0000-0000-0000-000000000103', 'provision_vm'
);
select extensions.ok(
  current_setting('delivery.vm_token') <> current_setting('delivery.vm_token_old'),
  'a new host-local process generation immediately reclaims the fenced provision delivery'
);
select extensions.throws_ok(
  $$select private.renew_assignment_vm_provision(
    current_setting('delivery.vm_op')::uuid,
    current_setting('delivery.vm_token_old')::uuid,
    300
  )$$,
  'PT409', 'assignment_operation_lease_conflict',
  'the predecessor lease token is fenced after recovery'
);
select pg_temp.test_reset_authentication();
set local role ainigma_vm_worker;
select private.complete_assignment_vm_provision(current_setting('delivery.vm_op')::uuid,
  current_setting('delivery.vm_token')::uuid, current_setting('delivery.instance')::uuid,
  current_setting('delivery.incarnation')::uuid, 'provider-delivery');
select pg_temp.test_reset_authentication();
select extensions.is((select count(*)::integer from pgmq.a_provision_vm
  where message->>'operation_id' = current_setting('delivery.vm_op')), 1, 'readiness archives the VM delivery atomically');
select extensions.ok(exists (
  select 1
  from private.assignment_vm_control_operations as control
  join pgmq.q_cleanup_vm as message
    on message.message->>'control_operation_id' = control.control_operation_id::text
  where control.instance_id = current_setting('delivery.instance')::uuid
    and control.status = 'queued'
    and message.vt > clock_timestamp()
), 'readiness creates one delayed durable cleanup event');
select set_config('delivery.activity_event', (
  select activity.event_id::text
  from private.learner_activity_events as activity
  where activity.generation_id = current_setting('delivery.generation')::uuid
), true);
select extensions.ok(
  current_setting('delivery.activity_event') <> '',
  'VM readiness records one durable learner activity event'
);
select extensions.ok(
  exists (
    select 1
    from realtime.messages as message
    where message.topic = 'user:' || pg_temp.test_auth_user_id('memberCourseA')::text
      and message.extension = 'broadcast'
      and message.event = 'activity_changed'
      and message.private
      and (message.payload ->> 'event_id')::bigint = current_setting('delivery.activity_event')::bigint
  ),
  'VM readiness emits a private Database Broadcast wake-up signal'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (
    select activity.activity_kind::text || '/' || activity.is_cleared::text
    from public.list_my_activity(null, 50) as activity
    where activity.event_id = current_setting('delivery.activity_event')::bigint
  ),
  'vm_ready/false',
  'the owning learner sees the uncleared VM-ready activity'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseB'));
select extensions.is(
  (
    select count(*)::integer
    from public.list_my_activity(null, 50) as activity
    where activity.event_id = current_setting('delivery.activity_event')::bigint
  ),
  0,
  'another learner cannot read the activity event'
);
select extensions.throws_ok(
  $$select public.clear_my_activity(current_setting('delivery.activity_event')::bigint)$$,
  'PT404', 'activity_not_found',
  'another learner cannot clear the activity event'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  public.clear_my_activity(current_setting('delivery.activity_event')::bigint),
  current_setting('delivery.activity_event')::bigint,
  'the owning learner advances the durable clear cursor'
);
select extensions.ok(
  (
    select activity.is_cleared
    from public.list_my_activity(null, 50) as activity
    where activity.event_id = current_setting('delivery.activity_event')::bigint
  ),
  'clearing hides the notification without deleting activity history'
);
select extensions.is(
  public.clear_my_activity(current_setting('delivery.activity_event')::bigint),
  current_setting('delivery.activity_event')::bigint,
  'clearing the same cursor is idempotent'
);
select pg_temp.test_reset_authentication();
update private.assignment_vm_instances
set expires_at = clock_timestamp()
where instance_id = current_setting('delivery.instance')::uuid;
select set_config('delivery.expiry_control', control_operation_id::text, true)
from private.assignment_vm_control_operations
where instance_id = current_setting('delivery.instance')::uuid and status = 'queued';
set local role ainigma_vm_worker;
select set_config('delivery.expiry_token', lease_token::text, true)
from private.claim_assignment_vm_cleanup(
  current_setting('delivery.expiry_control')::uuid,
  '71000000-0000-0000-0000-000000000103'
);
select pg_temp.test_reset_authentication();
select extensions.is((select state::text from private.assignment_vm_instances
  where instance_id = current_setting('delivery.instance')::uuid), 'cleanup_pending',
  'a due delayed cleanup event atomically starts cleanup');
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is((select count(*)::integer from public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid)),
  2, 'owner can list committed outputs after readiness');
select extensions.ok((select bool_and(not (to_jsonb(output) ? 'object_ref'))
  from public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid) as output), 'learner API never exposes storage locators');
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseB'));
select extensions.throws_ok($$select public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid)$$,
  'PT404', 'assignment_not_found', 'nonmember cannot read these outputs');
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select set_config('delivery.stop', (select control_operation_id::text from public.request_assignment_instance_stop(
  current_setting('delivery.instance')::uuid, 'delivery-stop')), true);
select pg_temp.test_reset_authentication();
set local role ainigma_vm_worker;
select set_config('delivery.cleanup_token', claim->>'lease_token', true)
from private.claim_next_assignment_work('71000000-0000-0000-0000-000000000103', 'cleanup_vm');
select private.complete_assignment_vm_cleanup(current_setting('delivery.stop')::uuid,
  current_setting('delivery.cleanup_token')::uuid, current_setting('delivery.instance')::uuid,
  current_setting('delivery.incarnation')::uuid);
select pg_temp.test_reset_authentication();
select extensions.is((select count(*)::integer from pgmq.a_cleanup_vm
  where message->>'control_operation_id' = current_setting('delivery.stop')), 1, 'cleanup completion archives host-scoped work');

-- Real limiter behavior: no resets between these calls or across regeneration.
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select public.request_assignment_generation(current_setting('delivery.static')::uuid, '1.0.0', 'rate-one');
select public.submit_assignment_answer(current_setting('delivery.static')::uuid, 'wrong', 'answer-one');
select public.submit_assignment_answer(current_setting('delivery.static')::uuid, 'wrong', 'answer-two');
select public.request_assignment_generation(current_setting('delivery.static')::uuid, '1.0.0', 'rate-two');
select extensions.throws_ok($$select public.submit_assignment_answer(current_setting('delivery.static')::uuid,
  'wrong', 'answer-three')$$, 'PT429', 'assignment_request_rate_limited', 'regeneration cannot reset the two-per-minute submission budget');
select extensions.lives_ok($$select public.submit_assignment_answer(current_setting('delivery.static')::uuid,
  'wrong', 'answer-one')$$, 'matching replay succeeds while rate limited');
select pg_temp.test_reset_authentication();
update private.assignment_request_limits set recent_requests = array[clock_timestamp() - interval '2 minutes']
where scope_key = 'submission:' || current_setting('delivery.static');
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.lives_ok($$select public.submit_assignment_answer(current_setting('delivery.static')::uuid,
  'wrong', 'answer-three')$$, 'submission budget recovers after its rolling window');
select pg_temp.test_reset_authentication();
delete from private.assignment_request_limits where scope_key = 'generation';
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select public.request_assignment_generation(current_setting('delivery.static')::uuid, '1.0.0', 'six-start-' || n)
from generate_series(1,6) as n;
select extensions.throws_ok($$select public.request_assignment_generation(current_setting('delivery.other')::uuid,
  '1.0.0', 'seven-start')$$, 'PT429', 'assignment_request_rate_limited', 'six-per-hour generation budget spans assignments');
select extensions.lives_ok($$select public.request_assignment_generation(current_setting('delivery.static')::uuid,
  '1.0.0', 'six-start-1')$$, 'generation replay does not consume another start');
select * from extensions.finish();
rollback;
