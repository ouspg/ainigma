begin;
\ir fixtures/seed_identities.inc
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_publisher, ainigma_maintenance,
  ainigma_artifact_builder, ainigma_artifact_storage_uploader, ainigma_vm_worker;
grant ainigma_maintenance, ainigma_artifact_builder, ainigma_vm_worker to postgres;
select extensions.no_plan();
select extensions.ok(
  has_function_privilege('authenticated', 'public.get_my_assignment_download(uuid)', 'EXECUTE')
    and not has_function_privilege('anon', 'public.get_my_assignment_download(uuid)', 'EXECUTE')
    and not has_function_privilege('service_role', 'public.get_my_assignment_download(uuid)', 'EXECUTE'),
  'only authenticated learner sessions can resolve download locators'
);
select extensions.ok(
  has_function_privilege('authenticated', 'public.get_my_assignment_lab_status(uuid)', 'EXECUTE')
    and not has_function_privilege('anon', 'public.get_my_assignment_lab_status(uuid)', 'EXECUTE')
    and not has_function_privilege('service_role', 'public.get_my_assignment_lab_status(uuid)', 'EXECUTE'),
  'only authenticated learner sessions can read lab lifecycle status'
);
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
select private.register_assignment_version(
  private.register_assignment_definition('test-course-a', 'delivery-download'), '1.0.0', 'artifact', 0);
select private.publish_course_release_assignments(pg_temp.test_course_release_id('test-course-a-local'),
  '[{"assignment_key":"delivery-vm","assignment_version":"1.0.0"},
    {"assignment_key":"delivery-static","assignment_version":"1.0.0"},
    {"assignment_key":"delivery-other","assignment_version":"1.0.0"},
    {"assignment_key":"delivery-other-vm","assignment_version":"1.0.0"},
    {"assignment_key":"delivery-download","assignment_version":"1.0.0"}]');
select private.publish_course_offering_assignments('test-course-a-local',
  '[{"assignment_key":"delivery-vm","group_key":"delivery","submission_deadline":"2099-01-01T00:00:00Z"},
    {"assignment_key":"delivery-static","group_key":"delivery"},
    {"assignment_key":"delivery-other","group_key":"delivery"},
    {"assignment_key":"delivery-other-vm","group_key":"delivery"},
    {"assignment_key":"delivery-download","group_key":"delivery"}]');
select pg_temp.test_reset_authentication();
select set_config('delivery.assignment', (select id::text from private.assignments where assignment_key = 'delivery-vm'), true);
select set_config('delivery.static', (select id::text from private.assignments where assignment_key = 'delivery-static'), true);
select set_config('delivery.other', (select id::text from private.assignments where assignment_key = 'delivery-other'), true);
select set_config('delivery.other_vm', (select id::text from private.assignments where assignment_key = 'delivery-other-vm'), true);
select set_config('delivery.download_assignment', (select id::text from private.assignments where assignment_key = 'delivery-download'), true);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (select lab_state::text from public.get_my_assignment_lab_status(current_setting('delivery.assignment')::uuid)),
  'not_started',
  'learner lab status starts without an infrastructure instance'
);
select set_config('delivery.generation', (select generation_id::text from public.request_assignment_generation(
  current_setting('delivery.assignment')::uuid, '1.0.0', 'delivery-first')), true);
select extensions.is(
  (select lab_state::text from public.get_my_assignment_lab_status(current_setting('delivery.assignment')::uuid)),
  'building',
  'queued artifact work is exposed as preparing lab files'
);
select set_config('delivery.download_generation', (select generation_id::text from public.request_assignment_generation(
  current_setting('delivery.download_assignment')::uuid, '1.0.0', 'delivery-download-only')), true);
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
select private.register_worker_assignment_support('71000000-0000-0000-0000-000000000001', 'artifact', '1.0.0');
set local role ainigma_artifact_builder;
select set_config('delivery.build_op', operation_id::text, true),
  set_config('delivery.build_token', claim->>'lease_token', true)
from private.claim_next_assignment_work('71000000-0000-0000-0000-000000000101', 'build_assignment_artifact');
select extensions.ok(current_setting('delivery.build_op') <> '', 'compatible builder discovers and claims queued work');
select extensions.ok((select source_ref is not null and image_ref is null
  from private.get_assignment_work_input(current_setting('delivery.build_op')::uuid, current_setting('delivery.build_token')::uuid)),
  'builder loads compiler source from the pinned release');
select extensions.throws_ok($$select private.register_assignment_generation_output(
  current_setting('delivery.build_op')::uuid, current_setting('delivery.build_token')::uuid,
  'wrong-path', 'download', 'another/generation/object', repeat('a',64), 1)$$,
  'PT400', 'invalid_assignment_download_object_ref',
  'builder cannot register a noncanonical or cross-generation object');
select pg_temp.test_reset_authentication();
set local role ainigma_artifact_storage_uploader;
select set_config('request.jwt.claims', jsonb_build_object(
  'role', 'ainigma_artifact_storage_uploader', 'worker_login', 'postgres'
)::text, true);
select extensions.ok(private.can_upload_assignment_download_object(
  'assignment-downloads', current_setting('delivery.generation') || '/binary/' || repeat('a',64)
), 'scoped Storage worker may upload for its actively claimed generation');
select extensions.ok(not private.can_upload_assignment_download_object(
  'assignment-downloads', current_setting('delivery.download_generation') || '/binary/' || repeat('a',64)
), 'Storage worker cannot upload for a generation it has not claimed');
select set_config('request.jwt.claims', jsonb_build_object(
  'role', 'ainigma_artifact_storage_uploader', 'worker_login', 'another-builder'
)::text, true);
select extensions.ok(not private.can_upload_assignment_download_object(
  'assignment-downloads', current_setting('delivery.generation') || '/binary/' || repeat('a',64)
), 'signed worker identity must match the host that owns the build lease');
select pg_temp.test_reset_authentication();
set local role ainigma_artifact_builder;
-- STORAGE_E2E_BUILD_CLAIM_READY
select private.register_generated_assignment_verifier(current_setting('delivery.build_op')::uuid,
  current_setting('delivery.build_token')::uuid, 'answer', 'unique-flag', current_setting('delivery.pepper')::uuid);
select set_config('delivery.download_output', private.register_assignment_generation_output(
  current_setting('delivery.build_op')::uuid, current_setting('delivery.build_token')::uuid,
  'binary', 'download', private.assignment_download_object_name(
    current_setting('delivery.generation')::uuid, 'binary', repeat('a',64)
  ), repeat('a',64), 123)::text, true);
select set_config('delivery.second_download_output', private.register_assignment_generation_output(
  current_setting('delivery.build_op')::uuid, current_setting('delivery.build_token')::uuid,
  'starter', 'download', private.assignment_download_object_name(
    current_setting('delivery.generation')::uuid, 'starter', repeat('c',64)
  ), repeat('c',64), 456)::text, true);
select set_config('delivery.instruction_output', private.register_assignment_generation_output(
  current_setting('delivery.build_op')::uuid, current_setting('delivery.build_token')::uuid,
  'parameters', 'instruction_data', null, null, null, '{"port":1234}')::text, true);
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
select set_config('delivery.download_build_op', operation_id::text, true),
  set_config('delivery.download_build_token', claim->>'lease_token', true)
from private.claim_next_assignment_work(
  '71000000-0000-0000-0000-000000000101', 'build_assignment_artifact'
);
select extensions.is(
  (select generation_id::text from private.get_assignment_work_input(
    current_setting('delivery.download_build_op')::uuid,
    current_setting('delivery.download_build_token')::uuid
  )),
  current_setting('delivery.download_generation'),
  'the second build claim is the download-only generation'
);
select extensions.throws_ok($$select private.complete_assignment_artifact_build(
  current_setting('delivery.download_build_op')::uuid,
  current_setting('delivery.download_build_token')::uuid,
  'artifact://download-only', repeat('e',64))$$,
  'PT409', 'assignment_download_output_required',
  'download-only generation cannot complete with zero downloads');
select set_config('delivery.download_only_first', private.register_assignment_generation_output(
  current_setting('delivery.download_build_op')::uuid,
  current_setting('delivery.download_build_token')::uuid,
  'archive', 'download', private.assignment_download_object_name(
    current_setting('delivery.download_generation')::uuid, 'archive', repeat('e',64)
  ), repeat('e',64), 100)::text, true);
select set_config('delivery.download_only_second', private.register_assignment_generation_output(
  current_setting('delivery.download_build_op')::uuid,
  current_setting('delivery.download_build_token')::uuid,
  'notes', 'download', private.assignment_download_object_name(
    current_setting('delivery.download_generation')::uuid, 'notes', repeat('f',64)
  ), repeat('f',64), 200)::text, true);
select private.complete_assignment_artifact_build(
  current_setting('delivery.download_build_op')::uuid,
  current_setting('delivery.download_build_token')::uuid,
  'artifact://download-only', repeat('e',64)
);
select pg_temp.test_reset_authentication();
select extensions.is((select count(*)::integer from pgmq.q_build_assignment_artifact
  where message->>'operation_id' = current_setting('delivery.build_op')), 0, 'builder completion removes the live delivery');
select extensions.is((select count(*)::integer from pgmq.a_build_assignment_artifact
  where message->>'operation_id' = current_setting('delivery.build_op')), 1, 'builder completion archives its delivery');
set local role ainigma_artifact_storage_uploader;
select set_config('request.jwt.claims', jsonb_build_object(
  'role', 'ainigma_artifact_storage_uploader', 'worker_login', 'postgres'
)::text, true);
select extensions.ok(not private.can_upload_assignment_download_object(
  'assignment-downloads', current_setting('delivery.generation') || '/binary/' || repeat('a',64)
), 'Storage upload authority ends when the build lease is completed');
set local role ainigma_artifact_builder;
select extensions.throws_ok($$select private.register_assignment_generation_output(
  current_setting('delivery.build_op')::uuid, current_setting('delivery.build_token')::uuid,
  'late-download', 'download', 'private-object://late.bin', repeat('d',64), 1)$$,
  'PT404', 'assignment_work_not_found', 'build completion seals the worker-declared output set');
select pg_temp.test_reset_authentication();
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (select lab_state::text from public.get_my_assignment_lab_status(current_setting('delivery.assignment')::uuid)),
  'waiting_for_capacity',
  'a built VM generation waiting for a worker is exposed as waiting for capacity'
);
select extensions.is((select count(*)::integer from public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid)),
  0, 'outputs remain hidden until the instance is ready');
select extensions.throws_ok($$select * from public.get_my_assignment_download(
  current_setting('delivery.download_output')::uuid)$$,
  'PT404', 'assignment_output_not_found', 'the first download cannot be resolved before instance readiness');
select extensions.throws_ok($$select * from public.get_my_assignment_download(
  current_setting('delivery.second_download_output')::uuid)$$,
  'PT404', 'assignment_output_not_found', 'the second download cannot be resolved before instance readiness');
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
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (select lab_state::text from public.get_my_assignment_lab_status(current_setting('delivery.assignment')::uuid)),
  'provisioning',
  'a claimed VM operation is exposed as starting the lab environment'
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
  (select lab_state::text from public.get_my_assignment_lab_status(current_setting('delivery.assignment')::uuid)),
  'ready',
  'a ready VM is exposed as ready to connect'
);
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
select extensions.is(
  (select lab_state::text from public.get_my_assignment_lab_status(current_setting('delivery.assignment')::uuid)),
  'stopping',
  'cleanup in progress is exposed without offering a conflicting restart'
);
select set_config('storage.operation', 'storage.object.get_authenticated', true);
select extensions.is((select count(*)::integer from public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid)),
  3, 'owner can list every committed output after instance readiness');
select extensions.is((select count(*)::integer from public.get_my_assignment_outputs(
  current_setting('delivery.assignment')::uuid) where output_kind = 'download'),
  2, 'one instance generation can expose multiple downloadable outputs');
select extensions.ok((select bool_and(not (to_jsonb(output) ? 'object_ref'))
  from public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid) as output), 'learner API never exposes storage locators');
select extensions.is((select object_ref from public.get_my_assignment_download(
  current_setting('delivery.download_output')::uuid)),
  current_setting('delivery.generation') || '/binary/' || repeat('a',64),
  'owner can resolve the first downloadable output after readiness');
select extensions.is((select object_ref from public.get_my_assignment_download(
  current_setting('delivery.second_download_output')::uuid)),
  current_setting('delivery.generation') || '/starter/' || repeat('c',64),
  'owner can resolve the second downloadable output after readiness');
select extensions.is((select count(*)::integer from public.get_my_assignment_outputs(
  current_setting('delivery.download_assignment')::uuid) where output_kind = 'download'), 2,
  'a download-only generation exposes all of its downloadable outputs without an instance');
select extensions.throws_ok($$select * from public.get_my_assignment_download(
  current_setting('delivery.instruction_output')::uuid)$$,
  'PT404', 'assignment_output_not_found', 'instruction data cannot be resolved as a download');
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseB'));
select set_config('storage.operation', 'storage.object.get_authenticated', true);
select extensions.throws_ok(
  $$select public.get_my_assignment_lab_status(current_setting('delivery.assignment')::uuid)$$,
  'PT404', 'assignment_not_found',
  'another learner cannot read this lab lifecycle'
);
select extensions.throws_ok($$select public.get_my_assignment_outputs(current_setting('delivery.assignment')::uuid)$$,
  'PT404', 'assignment_not_found', 'nonmember cannot read these outputs');
select extensions.throws_ok($$select * from public.get_my_assignment_download(
  current_setting('delivery.download_output')::uuid)$$,
  'PT404', 'assignment_output_not_found', 'another learner cannot resolve the download');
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
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (select lab_state::text from public.get_my_assignment_lab_status(current_setting('delivery.assignment')::uuid)),
  'stopped',
  'a cleaned-up VM allows the UI to offer a new lab'
);
select pg_temp.test_reset_authentication();

-- The domain intentionally permits only one live instance per learner. Test
-- the instance-only shape after the combined instance has been stopped.
update private.worker_hosts set database_login_role = 'delivery-vm-login'
where worker_host_id = '71000000-0000-0000-0000-000000000002';
update private.worker_hosts set database_login_role = 'postgres'
where worker_host_id = '71000000-0000-0000-0000-000000000001';
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select set_config('delivery.instance_only_generation', (select generation_id::text
  from public.request_assignment_generation(
    current_setting('delivery.other_vm')::uuid, '1.0.0', 'delivery-instance-only'
  )), true);
select pg_temp.test_reset_authentication();
set local role ainigma_artifact_builder;
select set_config('delivery.instance_only_build_op', operation_id::text, true),
  set_config('delivery.instance_only_build_token', claim->>'lease_token', true)
from private.claim_next_assignment_work(
  '71000000-0000-0000-0000-000000000101', 'build_assignment_artifact'
);
select extensions.is(
  (select generation_id::text from private.get_assignment_work_input(
    current_setting('delivery.instance_only_build_op')::uuid,
    current_setting('delivery.instance_only_build_token')::uuid
  )),
  current_setting('delivery.instance_only_generation'),
  'builder claims an instance-only generation with no downloads'
);
select private.complete_assignment_artifact_build(
  current_setting('delivery.instance_only_build_op')::uuid,
  current_setting('delivery.instance_only_build_token')::uuid,
  'private-image://instance-only', repeat('d',64)
);
select pg_temp.test_reset_authentication();
update private.worker_hosts set database_login_role = 'delivery-builder-login'
where worker_host_id = '71000000-0000-0000-0000-000000000001';
update private.worker_hosts set database_login_role = 'postgres'
where worker_host_id = '71000000-0000-0000-0000-000000000002';
set local role ainigma_vm_worker;
select set_config('delivery.instance_only_vm_op', operation_id::text, true),
  set_config('delivery.instance_only_vm_token', claim->>'provision_lease_token', true),
  set_config('delivery.instance_only_instance', claim->>'instance_id', true),
  set_config('delivery.instance_only_incarnation', claim->>'instance_incarnation', true)
from private.claim_next_assignment_work(
  '71000000-0000-0000-0000-000000000103', 'provision_vm'
);
select extensions.is(
  (select generation_id::text from private.get_assignment_work_input(
    current_setting('delivery.instance_only_vm_op')::uuid,
    current_setting('delivery.instance_only_vm_token')::uuid
  )),
  current_setting('delivery.instance_only_generation'),
  'instance worker receives the instance-only generation'
);
select private.complete_assignment_vm_provision(
  current_setting('delivery.instance_only_vm_op')::uuid,
  current_setting('delivery.instance_only_vm_token')::uuid,
  current_setting('delivery.instance_only_instance')::uuid,
  current_setting('delivery.instance_only_incarnation')::uuid,
  'provider-instance-only'
);
select pg_temp.test_reset_authentication();
select extensions.is((select count(*)::integer from pgmq.a_provision_vm
  where message->>'operation_id' = current_setting('delivery.instance_only_vm_op')), 1,
  'instance-only readiness archives its provisioning delivery atomically');
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is((select count(*)::integer from public.get_my_assignment_outputs(
  current_setting('delivery.other_vm')::uuid)), 0,
  'an instance-only generation becomes ready with no downloadable outputs');
select pg_temp.test_reset_authentication();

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
