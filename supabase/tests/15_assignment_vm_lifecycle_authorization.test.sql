begin;

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance,
  ainigma_publisher, ainigma_artifact_builder, ainigma_vm_worker;
grant ainigma_function_owner, ainigma_maintenance, ainigma_artifact_builder to postgres;

select extensions.no_plan();

select extensions.has_table(
  'private',
  'assignment_vm_control_operations',
  'durable VM stop and restart control table exists'
);
select extensions.ok(
  (select relrowsecurity and relforcerowsecurity
   from pg_class
   where oid = 'private.assignment_vm_control_operations'::regclass),
  'VM control operations have forced RLS'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'private.assignment_vm_control_operations', 'SELECT')
    and not has_table_privilege('service_role', 'private.assignment_vm_control_operations', 'SELECT')
    and not has_table_privilege('ainigma_vm_worker', 'private.assignment_vm_control_operations', 'SELECT')
    and not has_table_privilege('ainigma_maintenance', 'private.assignment_vm_control_operations', 'INSERT'),
  'browser, service, worker, and maintenance roles cannot bypass VM control RPCs'
);
select extensions.ok(
  has_function_privilege('authenticated', 'public.get_my_assignment_instance(uuid)', 'EXECUTE')
    and has_function_privilege('authenticated', 'public.list_my_assignment_instances(text, text)', 'EXECUTE')
    and has_function_privilege('authenticated', 'public.request_assignment_instance_stop(uuid, text)', 'EXECUTE')
    and has_function_privilege('authenticated', 'public.request_assignment_instance_restart(uuid, text)', 'EXECUTE')
    and not has_function_privilege('anon', 'public.request_assignment_instance_stop(uuid, text)', 'EXECUTE')
    and not has_function_privilege('service_role', 'public.request_assignment_instance_restart(uuid, text)', 'EXECUTE'),
  'only authenticated learners receive the public instance control API'
);
select extensions.ok(
  has_function_privilege('ainigma_vm_worker', 'private.renew_assignment_vm_cleanup(uuid, uuid, integer)', 'EXECUTE')
    and has_function_privilege('ainigma_vm_worker', 'private.claim_assignment_vm_cleanup(uuid, uuid, integer)', 'EXECUTE')
    and has_function_privilege('ainigma_vm_worker', 'private.complete_assignment_vm_cleanup(uuid, uuid, uuid, uuid)', 'EXECUTE')
    and has_function_privilege('ainigma_vm_worker', 'private.fail_assignment_vm_cleanup(uuid, uuid, uuid, uuid, text)', 'EXECUTE')
    and not has_function_privilege('ainigma_artifact_builder', 'private.claim_assignment_vm_cleanup(uuid, uuid, integer)', 'EXECUTE')
    and not has_function_privilege('ainigma_maintenance', 'private.complete_assignment_vm_cleanup(uuid, uuid, uuid, uuid)', 'EXECUTE'),
  'only VM workers receive fenced cleanup RPCs'
);
select extensions.ok(
  has_function_privilege('ainigma_function_owner', 'private.assignment_vm_control_result(uuid, uuid)', 'EXECUTE')
    and not has_function_privilege('ainigma_vm_worker', 'private.assignment_vm_control_result(uuid, uuid)', 'EXECUTE')
    and not has_function_privilege('public', 'private.assignment_vm_control_result(uuid, uuid)', 'EXECUTE'),
  'learner-safe control projection remains function-owner-only'
);
select extensions.ok(
  pg_get_function_result('public.get_my_assignment_instance(uuid)'::regprocedure) !~* 'provider_instance_ref'
    and pg_get_function_result('public.get_my_assignment_instance(uuid)'::regprocedure) !~* 'lease_token'
    and pg_get_function_result('public.list_my_assignment_instances(text, text)'::regprocedure) !~* 'provider_instance_ref'
    and pg_get_function_result('public.list_my_assignment_instances(text, text)'::regprocedure) !~* 'lease_token',
  'learner instance projections do not expose provider identifiers or worker lease tokens'
);
select extensions.ok(
  (select prosecdef and proconfig @> array['search_path=""']::text[]
   from pg_proc
   where oid = 'public.request_assignment_instance_stop(uuid, text)'::regprocedure)
    and (select prosecdef and proconfig @> array['search_path=""']::text[]
         from pg_proc
         where oid = 'public.request_assignment_instance_restart(uuid, text)'::regprocedure)
    and (select prosecdef and proconfig @> array['search_path=""']::text[]
         from pg_proc
         where oid = 'private.complete_assignment_vm_cleanup(uuid, uuid, uuid, uuid)'::regprocedure),
  'public control and cleanup RPCs are security-definer functions with an empty search path'
);

set local role ainigma_maintenance;
select private.configure_assignment_vm_capacity(20, 2, 120, 2700, 7200, 900);
reset role;

select set_config(
  'ainigma_vm_lifecycle_test.pepper_secret_id',
  vault.create_secret(
    'vm-lifecycle-test-pepper',
    'ainigma-vm-lifecycle-test',
    'temporary VM lifecycle authorization test secret',
    null
  )::text,
  true
);
set local role ainigma_maintenance;
select set_config(
  'ainigma_vm_lifecycle_test.pepper_key_id',
  private.register_assignment_verifier_pepper(
    current_setting('ainigma_vm_lifecycle_test.pepper_secret_id')::uuid
  )::text,
  true
);
reset role;

set local role ainigma_publisher;
select set_config(
  'ainigma_vm_lifecycle_test.definition_id',
  private.register_assignment_definition('test-course-a', 'vm-lifecycle-one')::text,
  true
);
select set_config(
  'ainigma_vm_lifecycle_test.version_id',
  private.register_assignment_version(
    current_setting('ainigma_vm_lifecycle_test.definition_id')::uuid,
    '1.2.3',
    'vm',
    array['vm:provision']::private.assignment_capability[],
    '{"os":"linux"}'::jsonb,
    null
  )::text,
  true
);
select set_config(
  'ainigma_vm_lifecycle_test.subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_vm_lifecycle_test.version_id')::uuid,
    'answer',
    'learner_answer',
    5,
    true,
    'exact-v1',
    'generated',
    128
  )::text,
  true
);
select extensions.is(
  private.publish_course_release_assignments(
    '60000000-0000-0000-0000-000000000001',
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'vm-lifecycle-one',
        'assignment_version', '1.2.3'
      )
    )
  ),
  1,
  'publisher maps the lifecycle fixture into the immutable release'
);
select extensions.is(
  private.publish_course_offering_assignments(
    'test-course-a-local',
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'vm-lifecycle-one',
        'group_key', 'week-1',
        'submission_deadline', '2099-01-01T00:00:00Z'
      )
    )
  ),
  1,
  'publisher creates the offering-specific lifecycle assignment identity'
);
reset role;

select set_config(
  'ainigma_vm_lifecycle_test.assignment_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'vm-lifecycle-one'
  ),
  true
);
select set_config(
  'ainigma_vm_lifecycle_test.profile_one_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = '50000000-0000-0000-0000-000000000002'
  ),
  true
);
select set_config(
  'ainigma_vm_lifecycle_test.profile_two_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = '50000000-0000-0000-0000-000000000007'
  ),
  true
);

-- Create the first ready running instance through the public learner request
-- and the already-tested builder/provisioning worker contracts.
set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
select set_config(
  'ainigma_vm_lifecycle_test.generation_one_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_vm_lifecycle_test.assignment_id')::uuid,
      '1.2.3',
      'vm-lifecycle-generation-one'
    )
  ),
  true
);
reset role;

select set_config(
  'ainigma_vm_lifecycle_test.builder_operation_one_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_vm_lifecycle_test.generation_one_id')::uuid
      and operation_kind = 'build_assignment_artifact'
  ),
  true
);
set local role ainigma_function_owner;
insert into private.worker_hosts (
  worker_host_id,
  database_login_role,
  worker_kind,
  host_label
)
values (
  '70000000-0000-0000-0000-000000000013'::uuid,
  'synthetic-lifecycle-builder',
  'artifact_builder',
  'test-lifecycle-builder'
);
update private.assignment_generation_operations as operation
set status = 'completed',
    worker_host_id = '70000000-0000-0000-0000-000000000013'::uuid,
    process_generation = '70000000-0000-0000-0000-000000000113'::uuid,
    lease_token = '70000000-0000-0000-0000-000000000213'::uuid,
    lease_expires_at = clock_timestamp() + interval '10 minutes',
    attempt_count = 1,
    claimed_at = clock_timestamp(),
    completed_at = clock_timestamp()
where operation.operation_id = current_setting('ainigma_vm_lifecycle_test.builder_operation_one_id')::uuid;
insert into private.assignment_verifiers (
  verifier_kind,
  assignment_version_id,
  assignment_definition_id,
  assignment_key,
  subpart_id,
  subpart_key,
  generation_id,
  profile_id,
  assignment_id,
  course_id,
  pepper_key_id,
  algorithm,
  expected_digest
)
select
  'generated',
  generation.assignment_version_id,
  generation.assignment_definition_id,
  generation.assignment_key,
  subpart.id,
  subpart.subpart_key,
  generation.generation_id,
  generation.profile_id,
  generation.assignment_id,
  generation.course_id,
  current_setting('ainigma_vm_lifecycle_test.pepper_key_id')::uuid,
  'hmac-sha256-v1',
  private.assignment_hmac_digest(
    current_setting('ainigma_vm_lifecycle_test.pepper_key_id')::uuid,
    'vm-lifecycle-answer-one'
  )
from private.assignment_generations as generation
join private.assignment_version_subparts as subpart
  on subpart.assignment_version_id = generation.assignment_version_id
 and subpart.assignment_definition_id = generation.assignment_definition_id
 and subpart.assignment_key = generation.assignment_key
where generation.generation_id = current_setting('ainigma_vm_lifecycle_test.generation_one_id')::uuid
  and subpart.subpart_key = 'answer';
insert into private.assignment_generation_artifacts (
  generation_id,
  profile_id,
  assignment_id,
  course_id,
  operation_id,
  operation_kind,
  artifact_ref,
  artifact_digest
)
select
  generation.generation_id,
  generation.profile_id,
  generation.assignment_id,
  generation.course_id,
  current_setting('ainigma_vm_lifecycle_test.builder_operation_one_id')::uuid,
  'build_assignment_artifact',
  'artifact://vm-lifecycle-one/1.2.3/one',
  repeat('a', 64)
from private.assignment_generations as generation
where generation.generation_id = current_setting('ainigma_vm_lifecycle_test.generation_one_id')::uuid;
select set_config(
  'ainigma_vm_lifecycle_test.vm_operation_one_id',
  private.enqueue_assignment_operation(
    current_setting('ainigma_vm_lifecycle_test.generation_one_id')::uuid,
    'provision_vm'
  )::text,
  true
);
reset role;

-- This fixture intentionally binds the synthetic worker to session_user
-- postgres, as test 14 does; registration itself rejects privileged logins,
-- so the direct row is only a same-session test harness convenience.
set local role ainigma_function_owner;
insert into private.worker_hosts (
  worker_host_id,
  database_login_role,
  worker_kind,
  host_label
)
values (
  '70000000-0000-0000-0000-000000000012'::uuid,
  'postgres',
  'vm_worker',
  'test-lifecycle-vm-worker'
);
reset role;
set local role ainigma_maintenance;
select private.register_worker_assignment_support(
  '70000000-0000-0000-0000-000000000012'::uuid,
  'vm',
  '^1.0.0',
  array['vm:provision']::private.assignment_capability[],
  '{"os":"linux"}'::jsonb
);
reset role;
set local role ainigma_vm_worker;
select private.start_worker_process('70000000-0000-0000-0000-000000000112'::uuid);
select
  set_config('ainigma_vm_lifecycle_test.instance_one_id', claimed.instance_id::text, true),
  set_config('ainigma_vm_lifecycle_test.provision_token_one', claimed.provision_lease_token::text, true),
  set_config('ainigma_vm_lifecycle_test.runtime_token_one', claimed.runtime_lease_token::text, true),
  set_config('ainigma_vm_lifecycle_test.incarnation_one', claimed.instance_incarnation::text, true)
from private.claim_assignment_vm_provision(
  current_setting('ainigma_vm_lifecycle_test.vm_operation_one_id')::uuid,
  '70000000-0000-0000-0000-000000000112'::uuid,
  300
) as claimed;
select extensions.is(
  (
    select operation_status || '/' || generation_status || '/' || instance_state
    from private.complete_assignment_vm_provision(
      current_setting('ainigma_vm_lifecycle_test.vm_operation_one_id')::uuid,
      current_setting('ainigma_vm_lifecycle_test.provision_token_one')::uuid,
      current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
      current_setting('ainigma_vm_lifecycle_test.incarnation_one')::uuid,
      'provider-lifecycle-one'
    )
  ),
  'completed/ready/running',
  'the lifecycle fixture starts with one ready current VM'
);
reset role;

set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
select extensions.is(
  (
    select state || '/' || desired_state || '/' || observed_state || '/' || cleanup_state
    from public.get_my_assignment_instance(
      current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid
    )
  ),
  'running/running/running/not_needed',
  'an authorized learner receives only the safe current VM state'
);
select extensions.is(
  (
    select count(*)::text || '/' || min(assignment_key) || '/' || min(state)
    from public.list_my_assignment_instances('test-course-a-local', 'vm-lifecycle-one')
  ),
  '1/vm-lifecycle-one/running',
  'an authorized learner can list only their offering instance history'
);
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000003', true);
select extensions.throws_ok(
  $$select * from public.get_my_assignment_instance(
    current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid
  )$$,
  'PT404',
  'vm_instance_not_found',
  'an authenticated learner cannot read another learner''s VM instance'
);
select extensions.throws_ok(
  $$select * from public.list_my_assignment_instances('test-course-b-local', null)$$,
  'PT404',
  'course_not_found',
  'an authenticated learner cannot enumerate an offering they do not belong to'
);
select extensions.throws_ok(
  $$select * from public.request_assignment_instance_stop(
    current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
    'lifecycle-unauthorized-stop'
  )$$,
  'PT404',
  'vm_instance_not_found',
  'an authenticated learner cannot stop another learner''s VM instance'
);
reset role;

-- Restarting a running VM creates a pending successor and a durable cleanup
-- intent. The old generation remains current until the successor is ready.
set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
select
  set_config('ainigma_vm_lifecycle_test.restart_control_one_id', result.control_operation_id::text, true),
  set_config('ainigma_vm_lifecycle_test.successor_one_id', result.successor_generation_id::text, true)
from public.request_assignment_instance_restart(
  current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
  'lifecycle-restart-one'
) as result;
select extensions.is(
  (
    select control_status || '/' || control_kind || '/' || instance_state
      || '/' || desired_state || '/' || observed_state || '/' || cleanup_state
      || '/' || coalesce(successor_generation_status, 'none')
    from public.request_assignment_instance_restart(
      current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
      'lifecycle-restart-one'
    )
  ),
  'queued/restart/stopping/stop_requested/unknown/pending/pending',
  'a running restart is durable, idempotent, and leaves its successor pending'
);
select extensions.throws_ok(
  $$select * from public.request_assignment_instance_restart(
    current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
    'lifecycle-restart-two'
  )$$,
  'PT409',
  'vm_restart_already_pending',
  'a second restart cannot overlap the first cleanup intent'
);
reset role;
select extensions.ok(
  (
    select status = 'pending'
      and slot = 'pending'
    from private.assignment_generations
    where generation_id = current_setting('ainigma_vm_lifecycle_test.successor_one_id')::uuid
  )
    and (
      select status = 'queued'
        and control_kind = 'restart'
      from private.assignment_vm_control_operations
      where control_operation_id = current_setting('ainigma_vm_lifecycle_test.restart_control_one_id')::uuid
    ),
  'restart keeps the successor pending and the original generation current'
);
set local role ainigma_vm_worker;
select extensions.throws_ok(
  $$select * from private.heartbeat_assignment_vm_instance(
    current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
    current_setting('ainigma_vm_lifecycle_test.incarnation_one')::uuid,
    current_setting('ainigma_vm_lifecycle_test.runtime_token_one')::uuid,
    'running'
  )$$,
  'PT409',
  'vm_instance_lease_conflict',
  'the old VM worker lease cannot heartbeat after restart requests cleanup'
);
reset role;

-- A stop dominates both the restart control and its unready successor.
set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
select
  set_config('ainigma_vm_lifecycle_test.stop_control_one_id', result.control_operation_id::text, true)
from public.request_assignment_instance_stop(
  current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
  'lifecycle-stop-one'
) as result;
select extensions.is(
  (
    select control_status || '/' || control_kind || '/' || instance_state
      || '/' || desired_state || '/' || observed_state || '/' || cleanup_state
      || '/' || coalesce(successor_generation_status, 'none')
    from public.request_assignment_instance_stop(
      current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
      'lifecycle-stop-one'
    )
  ),
  'queued/stop/stopping/stop_requested/unknown/pending/none',
  'a stop request is idempotent and dominates a pending restart'
);
select extensions.throws_ok(
  $$select * from public.request_assignment_instance_restart(
    current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
    'lifecycle-stop-one'
  )$$,
  'PT409',
  'vm_control_idempotency_conflict',
  'a stop idempotency key cannot be reused for restart'
);
reset role;
select extensions.ok(
  (
    select status = 'cancelled'
      and control_kind = 'restart'
      and terminal_reason = 'superseded by stop request'
    from private.assignment_vm_control_operations
    where control_operation_id = current_setting('ainigma_vm_lifecycle_test.restart_control_one_id')::uuid
  )
    and (
      select status = 'cancelled'
        and slot is null
        and terminal_reason = 'stop requested'
      from private.assignment_generations
      where generation_id = current_setting('ainigma_vm_lifecycle_test.successor_one_id')::uuid
    )
    and (
      select status = 'ready'
        and slot = 'current'
      from private.assignment_generations
      where generation_id = current_setting('ainigma_vm_lifecycle_test.generation_one_id')::uuid
    ),
  'stop cancellation is fenced and does not supersede the still-ready current generation'
);

set local role ainigma_vm_worker;
select extensions.throws_ok(
  $$select * from private.claim_assignment_vm_cleanup(
    current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
    '70000000-0000-0000-0000-000000000199'::uuid,
    300
  )$$,
  'PT409',
  'worker_process_fenced',
  'a stale worker process cannot claim VM cleanup'
);
reset role;
-- Bind this session to a different host; SET ROLE alone cannot change
-- session_user. Neither knowledge of the operation nor a process token grants
-- authority over the original host's physical resources.
update private.worker_hosts set database_login_role = 'lifecycle-original-host'
where worker_host_id = '70000000-0000-0000-0000-000000000012';
insert into private.worker_hosts (
  worker_host_id, database_login_role, worker_kind, host_label,
  current_process_generation
) values (
  '70000000-0000-0000-0000-000000000099', 'postgres', 'vm_worker',
  'other-cleanup-host', '70000000-0000-0000-0000-000000000199'
);
set local role ainigma_vm_worker;
select extensions.throws_ok(
  $$select * from private.claim_assignment_vm_cleanup(
    current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
    '70000000-0000-0000-0000-000000000199', 300
  )$$,
  'PT404', 'vm_control_operation_not_found',
  'a different host cannot claim cleanup for the owning host'
);
reset role;
update private.worker_hosts set database_login_role = 'lifecycle-other-host'
where worker_host_id = '70000000-0000-0000-0000-000000000099';
update private.worker_hosts set database_login_role = 'postgres'
where worker_host_id = '70000000-0000-0000-0000-000000000012';
set local role ainigma_vm_worker;
select
  set_config('ainigma_vm_lifecycle_test.cleanup_token_one', claimed.lease_token::text, true)
from private.claim_assignment_vm_cleanup(
  current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
  '70000000-0000-0000-0000-000000000112'::uuid,
  300
) as claimed;
select extensions.ok(
  current_setting('ainigma_vm_lifecycle_test.cleanup_token_one') <> '',
  'the cleanup worker receives an opaque control lease'
);
select extensions.is(
  (
    select lease_token::text
    from private.claim_assignment_vm_cleanup(
      current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
      '70000000-0000-0000-0000-000000000112'::uuid,
      300
    )
  ),
  current_setting('ainigma_vm_lifecycle_test.cleanup_token_one'),
  'a duplicate cleanup claim by the same live process returns the original lease'
);
reset role;
update private.worker_hosts set database_login_role = 'lifecycle-original-host'
where worker_host_id = '70000000-0000-0000-0000-000000000012';
update private.worker_hosts set database_login_role = 'postgres'
where worker_host_id = '70000000-0000-0000-0000-000000000099';
set local role ainigma_vm_worker;
select extensions.throws_ok($$select private.renew_assignment_vm_cleanup(
  current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
  current_setting('ainigma_vm_lifecycle_test.cleanup_token_one')::uuid, 300)$$,
  'PT404', 'vm_control_operation_not_found', 'another host cannot renew even with the real cleanup token');
select extensions.throws_ok($$select private.complete_assignment_vm_cleanup(
  current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
  current_setting('ainigma_vm_lifecycle_test.cleanup_token_one')::uuid,
  current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
  current_setting('ainigma_vm_lifecycle_test.incarnation_one')::uuid)$$,
  'PT404', 'vm_control_operation_not_found', 'another host cannot confirm physical cleanup');
select extensions.throws_ok($$select private.fail_assignment_vm_cleanup(
  current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
  current_setting('ainigma_vm_lifecycle_test.cleanup_token_one')::uuid,
  current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
  current_setting('ainigma_vm_lifecycle_test.incarnation_one')::uuid, 'not my VM')$$,
  'PT404', 'vm_control_operation_not_found', 'another host cannot fail the owning host cleanup');
reset role;
update private.worker_hosts set database_login_role = 'lifecycle-other-host'
where worker_host_id = '70000000-0000-0000-0000-000000000099';
update private.worker_hosts set database_login_role = 'postgres'
where worker_host_id = '70000000-0000-0000-0000-000000000012';
set local role ainigma_vm_worker;
select extensions.throws_ok(
  $$select private.renew_assignment_vm_cleanup(
    current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
    '70000000-0000-0000-0000-000000000299'::uuid,
    300
  )$$,
  'PT409',
  'vm_cleanup_lease_conflict',
  'a wrong cleanup lease token cannot renew cleanup'
);
select extensions.ok(
  private.renew_assignment_vm_cleanup(
    current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
    current_setting('ainigma_vm_lifecycle_test.cleanup_token_one')::uuid,
    300
  ) > clock_timestamp(),
  'the owning cleanup worker can renew its cleanup lease'
);
select extensions.throws_ok(
  $$select * from private.complete_assignment_vm_cleanup(
    current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
    current_setting('ainigma_vm_lifecycle_test.cleanup_token_one')::uuid,
    current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
    '70000000-0000-0000-0000-000000000299'::uuid
  )$$,
  'PT409',
  'vm_instance_not_found',
  'cleanup completion is fenced to the exact instance incarnation'
);
select extensions.is(
  (
    select control_status || '/' || instance_state || '/' || cleanup_state
    from private.complete_assignment_vm_cleanup(
      current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
      current_setting('ainigma_vm_lifecycle_test.cleanup_token_one')::uuid,
      current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
      current_setting('ainigma_vm_lifecycle_test.incarnation_one')::uuid
    )
  ),
  'completed/stopped/confirmed',
  'a fenced cleanup completion releases the physical VM reservation'
);
select extensions.is(
  (
    select control_status || '/' || instance_state || '/' || cleanup_state
    from private.complete_assignment_vm_cleanup(
      current_setting('ainigma_vm_lifecycle_test.stop_control_one_id')::uuid,
      current_setting('ainigma_vm_lifecycle_test.cleanup_token_one')::uuid,
      current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
      current_setting('ainigma_vm_lifecycle_test.incarnation_one')::uuid
    )
  ),
  'completed/stopped/confirmed',
  'a matching cleanup completion retry returns the recorded outcome'
);
reset role;
select extensions.ok(
  (
    select state = 'stopped'
      and desired_state = 'stopped'
      and observed_state = 'stopped'
      and cleanup_state = 'confirmed'
      and provider_instance_ref = 'provider-lifecycle-one'
    from private.assignment_vm_instances
    where instance_id = current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid
  )
    and (
      select count(*) = 0
      from private.assignment_vm_instances
      where profile_id = current_setting('ainigma_vm_lifecycle_test.profile_one_id')::uuid
        and state in ('provisioning', 'running', 'stopping', 'unknown', 'cleanup_pending')
    ),
  'cleanup confirmation leaves no open reservation for the learner'
);

-- A stopped instance can create a successor without a cleanup worker. A later
-- stop still cancels that successor and records a completed no-op stop.
set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
select
  set_config('ainigma_vm_lifecycle_test.restart_control_two_id', result.control_operation_id::text, true),
  set_config('ainigma_vm_lifecycle_test.successor_two_id', result.successor_generation_id::text, true)
from public.request_assignment_instance_restart(
  current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
  'lifecycle-restart-stopped'
) as result;
select extensions.is(
  (
    select control_status || '/' || control_kind || '/' || instance_state
      || '/' || desired_state || '/' || observed_state || '/' || cleanup_state
      || '/' || coalesce(successor_generation_status, 'none')
    from public.request_assignment_instance_restart(
      current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
      'lifecycle-restart-stopped'
    )
  ),
  'completed/restart/stopped/stopped/stopped/confirmed/pending',
  'a stopped restart records a no-op cleanup outcome and a pending successor'
);
select extensions.throws_ok(
  $$select * from public.request_assignment_instance_stop(
    current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
    'lifecycle-restart-stopped'
  )$$,
  'PT409',
  'vm_control_idempotency_conflict',
  'the stopped restart key cannot be reused for stop'
);
select
  set_config('ainigma_vm_lifecycle_test.stop_control_two_id', result.control_operation_id::text, true)
from public.request_assignment_instance_stop(
  current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
  'lifecycle-stop-after-restart'
) as result;
select extensions.is(
  (
    select control_status || '/' || control_kind || '/' || instance_state
      || '/' || desired_state || '/' || observed_state || '/' || cleanup_state
      || '/' || coalesce(successor_generation_status, 'none')
    from public.request_assignment_instance_stop(
      current_setting('ainigma_vm_lifecycle_test.instance_one_id')::uuid,
      'lifecycle-stop-after-restart'
    )
  ),
  'completed/stop/stopped/stopped/stopped/confirmed/none',
  'stop dominates a pending stopped-instance successor without reopening the VM'
);
reset role;
select extensions.ok(
  (
    select status = 'cancelled'
      and slot is null
      and terminal_reason = 'stop requested'
    from private.assignment_generations
    where generation_id = current_setting('ainigma_vm_lifecycle_test.successor_two_id')::uuid
  )
    and (
      select status = 'completed'
        and control_kind = 'restart'
      from private.assignment_vm_control_operations
      where control_operation_id = current_setting('ainigma_vm_lifecycle_test.restart_control_two_id')::uuid
    )
    and (
      select status = 'completed'
        and control_kind = 'stop'
        and worker_host_id is null
      from private.assignment_vm_control_operations
      where control_operation_id = current_setting('ainigma_vm_lifecycle_test.stop_control_two_id')::uuid
    ),
  'the final stop leaves both the successor cancellation and no-op outcome durable'
);

-- A second learner exercises cleanup failure without sharing the first
-- learner''s reservation or pending-generation lock.
set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000007', true);
select set_config(
  'ainigma_vm_lifecycle_test.generation_two_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_vm_lifecycle_test.assignment_id')::uuid,
      '1.2.3',
      'vm-lifecycle-generation-two'
    )
  ),
  true
);
reset role;
select set_config(
  'ainigma_vm_lifecycle_test.builder_operation_two_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_vm_lifecycle_test.generation_two_id')::uuid
      and operation_kind = 'build_assignment_artifact'
  ),
  true
);
set local role ainigma_function_owner;
update private.assignment_generation_operations as operation
set status = 'completed',
    worker_host_id = '70000000-0000-0000-0000-000000000013'::uuid,
    process_generation = '70000000-0000-0000-0000-000000000114'::uuid,
    lease_token = '70000000-0000-0000-0000-000000000214'::uuid,
    lease_expires_at = clock_timestamp() + interval '10 minutes',
    attempt_count = 1,
    claimed_at = clock_timestamp(),
    completed_at = clock_timestamp()
where operation.operation_id = current_setting('ainigma_vm_lifecycle_test.builder_operation_two_id')::uuid;
insert into private.assignment_verifiers (
  verifier_kind,
  assignment_version_id,
  assignment_definition_id,
  assignment_key,
  subpart_id,
  subpart_key,
  generation_id,
  profile_id,
  assignment_id,
  course_id,
  pepper_key_id,
  algorithm,
  expected_digest
)
select
  'generated',
  generation.assignment_version_id,
  generation.assignment_definition_id,
  generation.assignment_key,
  subpart.id,
  subpart.subpart_key,
  generation.generation_id,
  generation.profile_id,
  generation.assignment_id,
  generation.course_id,
  current_setting('ainigma_vm_lifecycle_test.pepper_key_id')::uuid,
  'hmac-sha256-v1',
  private.assignment_hmac_digest(
    current_setting('ainigma_vm_lifecycle_test.pepper_key_id')::uuid,
    'vm-lifecycle-answer-two'
  )
from private.assignment_generations as generation
join private.assignment_version_subparts as subpart
  on subpart.assignment_version_id = generation.assignment_version_id
 and subpart.assignment_definition_id = generation.assignment_definition_id
 and subpart.assignment_key = generation.assignment_key
where generation.generation_id = current_setting('ainigma_vm_lifecycle_test.generation_two_id')::uuid
  and subpart.subpart_key = 'answer';
insert into private.assignment_generation_artifacts (
  generation_id,
  profile_id,
  assignment_id,
  course_id,
  operation_id,
  operation_kind,
  artifact_ref,
  artifact_digest
)
select
  generation.generation_id,
  generation.profile_id,
  generation.assignment_id,
  generation.course_id,
  current_setting('ainigma_vm_lifecycle_test.builder_operation_two_id')::uuid,
  'build_assignment_artifact',
  'artifact://vm-lifecycle-one/1.2.3/two',
  repeat('b', 64)
from private.assignment_generations as generation
where generation.generation_id = current_setting('ainigma_vm_lifecycle_test.generation_two_id')::uuid;
select set_config(
  'ainigma_vm_lifecycle_test.vm_operation_two_id',
  private.enqueue_assignment_operation(
    current_setting('ainigma_vm_lifecycle_test.generation_two_id')::uuid,
    'provision_vm'
  )::text,
  true
);
reset role;
set local role ainigma_vm_worker;
select
  set_config('ainigma_vm_lifecycle_test.instance_two_id', claimed.instance_id::text, true),
  set_config('ainigma_vm_lifecycle_test.provision_token_two', claimed.provision_lease_token::text, true),
  set_config('ainigma_vm_lifecycle_test.incarnation_two', claimed.instance_incarnation::text, true)
from private.claim_assignment_vm_provision(
  current_setting('ainigma_vm_lifecycle_test.vm_operation_two_id')::uuid,
  '70000000-0000-0000-0000-000000000112'::uuid,
  300
) as claimed;
select private.complete_assignment_vm_provision(
  current_setting('ainigma_vm_lifecycle_test.vm_operation_two_id')::uuid,
  current_setting('ainigma_vm_lifecycle_test.provision_token_two')::uuid,
  current_setting('ainigma_vm_lifecycle_test.instance_two_id')::uuid,
  current_setting('ainigma_vm_lifecycle_test.incarnation_two')::uuid,
  'provider-lifecycle-two'
);
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000007', true);
select
  set_config('ainigma_vm_lifecycle_test.stop_control_three_id', result.control_operation_id::text, true)
from public.request_assignment_instance_stop(
  current_setting('ainigma_vm_lifecycle_test.instance_two_id')::uuid,
  'lifecycle-stop-failure'
) as result;
reset role;
set local role ainigma_vm_worker;
select
  set_config('ainigma_vm_lifecycle_test.cleanup_token_two', claimed.lease_token::text, true)
from private.claim_assignment_vm_cleanup(
  current_setting('ainigma_vm_lifecycle_test.stop_control_three_id')::uuid,
  '70000000-0000-0000-0000-000000000112'::uuid,
  300
) as claimed;
select extensions.is(
  (
    select control_status || '/' || instance_state || '/' || cleanup_state
    from private.fail_assignment_vm_cleanup(
      current_setting('ainigma_vm_lifecycle_test.stop_control_three_id')::uuid,
      current_setting('ainigma_vm_lifecycle_test.cleanup_token_two')::uuid,
      current_setting('ainigma_vm_lifecycle_test.instance_two_id')::uuid,
      current_setting('ainigma_vm_lifecycle_test.incarnation_two')::uuid,
      'provider termination timeout'
    )
  ),
  'failed/cleanup_pending/pending',
  'cleanup failure preserves an explicit physical reservation and failed control'
);
select extensions.is(
  (
    select control_status || '/' || instance_state || '/' || cleanup_state
    from private.fail_assignment_vm_cleanup(
      current_setting('ainigma_vm_lifecycle_test.stop_control_three_id')::uuid,
      current_setting('ainigma_vm_lifecycle_test.cleanup_token_two')::uuid,
      current_setting('ainigma_vm_lifecycle_test.instance_two_id')::uuid,
      current_setting('ainigma_vm_lifecycle_test.incarnation_two')::uuid,
      'provider termination timeout'
    )
  ),
  'failed/cleanup_pending/pending',
  'a matching cleanup failure retry returns the recorded outcome'
);
reset role;
select extensions.ok(
  (
    select status = 'failed'
      and terminal_reason = 'provider termination timeout'
    from private.assignment_vm_control_operations
    where control_operation_id = current_setting('ainigma_vm_lifecycle_test.stop_control_three_id')::uuid
  )
    and (
      select state = 'cleanup_pending'
        and desired_state = 'cleanup_requested'
        and observed_state = 'unknown'
        and cleanup_state = 'pending'
        and failure_reason = 'provider termination timeout'
      from private.assignment_vm_instances
      where instance_id = current_setting('ainigma_vm_lifecycle_test.instance_two_id')::uuid
    ),
  'cleanup failure cannot release an unconfirmed provider reservation'
);

select extensions.finish();
rollback;
