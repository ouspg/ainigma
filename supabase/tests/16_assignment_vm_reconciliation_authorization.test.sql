begin;

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance,
  ainigma_publisher, ainigma_vm_worker;
grant ainigma_function_owner, ainigma_maintenance to postgres;

select extensions.no_plan();

select extensions.ok(
  has_function_privilege(
    'ainigma_maintenance',
    'private.reconcile_assignment_vm_instances(integer)',
    'EXECUTE'
  )
    and not has_function_privilege(
      'authenticated',
      'private.reconcile_assignment_vm_instances(integer)',
      'EXECUTE'
    )
    and not has_function_privilege(
      'ainigma_vm_worker',
      'private.reconcile_assignment_vm_instances(integer)',
      'EXECUTE'
    )
    and not has_function_privilege(
      'service_role',
      'private.reconcile_assignment_vm_instances(integer)',
      'EXECUTE'
    ),
  'only maintenance can invoke the bounded VM reconciliation RPC'
);
select extensions.ok(
  (select prosecdef and proconfig @> array['search_path=""']::text[]
   from pg_proc
   where oid = 'private.reconcile_assignment_vm_instances(integer)'::regprocedure),
  'reconciliation is a security-definer function with an empty search path'
);
select extensions.is(
  (
    select count(*)::text
    from cron.job
    where jobname = 'reconcile-assignment-vm-instances'
  ),
  '1',
  'one bounded VM reconciliation cron job is installed'
);
select extensions.throws_ok(
  $$select private.reconcile_assignment_vm_instances(0)$$,
  'PT400',
  'invalid_vm_reconciliation_batch_size',
  'reconciliation rejects an unbounded or empty batch'
);

set local role ainigma_maintenance;
select private.configure_assignment_vm_capacity(20, 2, 120, 2700, 7200, 900);
reset role;

-- Two offerings keep the three reconciliation fixtures on distinct learner
-- reservations while retaining the normal published-assignment foreign keys.
set local role ainigma_publisher;
select set_config(
  'ainigma_vm_reconcile_test.definition_a_id',
  private.register_assignment_definition('test-course-a', 'vm-reconcile-a')::text,
  true
);
select set_config(
  'ainigma_vm_reconcile_test.version_a_id',
  private.register_assignment_version(
    current_setting('ainigma_vm_reconcile_test.definition_a_id')::uuid,
    '1.2.3',
    'vm',
    '{}'::private.assignment_capability[],
    '{"os":"linux"}'::jsonb,
    null
  )::text,
  true
);
select set_config(
  'ainigma_vm_reconcile_test.definition_b_id',
  private.register_assignment_definition('test-course-b', 'vm-reconcile-b')::text,
  true
);
select set_config(
  'ainigma_vm_reconcile_test.version_b_id',
  private.register_assignment_version(
    current_setting('ainigma_vm_reconcile_test.definition_b_id')::uuid,
    '1.2.3',
    'vm',
    '{}'::private.assignment_capability[],
    '{"os":"linux"}'::jsonb,
    null
  )::text,
  true
);
select extensions.is(
  private.publish_course_release_assignments(
    '60000000-0000-0000-0000-000000000001',
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'vm-reconcile-a',
        'assignment_version', '1.2.3'
      )
    )
  )
  + private.publish_course_release_assignments(
    '60000000-0000-0000-0000-000000000002',
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'vm-reconcile-b',
        'assignment_version', '1.2.3'
      )
    )
  ),
  2,
  'publisher maps both reconciliation contracts into their releases'
);
select extensions.is(
  private.publish_course_offering_assignments(
    'test-course-a-local',
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'vm-reconcile-a',
        'group_key', 'week-1',
        'submission_deadline', '2099-01-01T00:00:00Z'
      )
    )
  )
  + private.publish_course_offering_assignments(
    'test-course-b-local',
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'vm-reconcile-b',
        'group_key', 'week-1',
        'submission_deadline', '2099-01-01T00:00:00Z'
      )
    )
  ),
  2,
  'publisher creates both offering-specific reconciliation identities'
);
reset role;

select set_config(
  'ainigma_vm_reconcile_test.assignment_a_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'vm-reconcile-a'
  ),
  true
);
select set_config(
  'ainigma_vm_reconcile_test.assignment_b_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'vm-reconcile-b'
  ),
  true
);
select set_config(
  'ainigma_vm_reconcile_test.course_a_id',
  (
    select assignment.course_id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'vm-reconcile-a'
  ),
  true
);
select set_config(
  'ainigma_vm_reconcile_test.course_b_id',
  (
    select assignment.course_id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'vm-reconcile-b'
  ),
  true
);
select set_config(
  'ainigma_vm_reconcile_test.profile_one_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = '50000000-0000-0000-0000-000000000002'
  ),
  true
);
select set_config(
  'ainigma_vm_reconcile_test.profile_two_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = '50000000-0000-0000-0000-000000000007'
  ),
  true
);
select set_config(
  'ainigma_vm_reconcile_test.profile_three_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = '50000000-0000-0000-0000-000000000006'
  ),
  true
);

set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
select set_config(
  'ainigma_vm_reconcile_test.generation_one_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_vm_reconcile_test.assignment_a_id')::uuid,
      '1.2.3',
      'vm-reconcile-generation-one'
    )
  ),
  true
);
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000007', true);
select set_config(
  'ainigma_vm_reconcile_test.generation_two_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_vm_reconcile_test.assignment_a_id')::uuid,
      '1.2.3',
      'vm-reconcile-generation-two'
    )
  ),
  true
);
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000006', true);
select set_config(
  'ainigma_vm_reconcile_test.generation_three_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_vm_reconcile_test.assignment_b_id')::uuid,
      '1.2.3',
      'vm-reconcile-generation-three'
    )
  ),
  true
);
reset role;

select set_config(
  'ainigma_vm_reconcile_test.builder_operation_one_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_vm_reconcile_test.generation_one_id')::uuid
      and operation_kind = 'build_assignment_artifact'
  ),
  true
);
select set_config(
  'ainigma_vm_reconcile_test.builder_operation_two_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_vm_reconcile_test.generation_two_id')::uuid
      and operation_kind = 'build_assignment_artifact'
  ),
  true
);
select set_config(
  'ainigma_vm_reconcile_test.builder_operation_three_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_vm_reconcile_test.generation_three_id')::uuid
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
  '80000000-0000-0000-0000-000000000001'::uuid,
  'synthetic-reconcile-worker',
  'vm_worker',
  'test-reconcile-worker'
);

update private.assignment_generation_operations as operation
set status = 'completed',
    worker_host_id = '80000000-0000-0000-0000-000000000001'::uuid,
    process_generation = '80000000-0000-0000-0000-000000000101'::uuid,
    lease_token = '80000000-0000-0000-0000-000000000201'::uuid,
    lease_expires_at = clock_timestamp() - interval '5 minutes',
    attempt_count = 1,
    claimed_at = clock_timestamp() - interval '10 minutes',
    completed_at = clock_timestamp() - interval '9 minutes'
where operation.operation_id in (
  current_setting('ainigma_vm_reconcile_test.builder_operation_one_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.builder_operation_two_id')::uuid
);
update private.assignment_generations as generation
set status = 'ready',
    slot = 'current',
    ready_at = clock_timestamp() - interval '8 minutes'
where generation.generation_id in (
  current_setting('ainigma_vm_reconcile_test.generation_one_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.generation_two_id')::uuid
);

update private.assignment_generation_operations as operation
set status = 'completed',
    worker_host_id = '80000000-0000-0000-0000-000000000001'::uuid,
    process_generation = '80000000-0000-0000-0000-000000000103'::uuid,
    lease_token = '80000000-0000-0000-0000-000000000203'::uuid,
    lease_expires_at = clock_timestamp() - interval '5 minutes',
    attempt_count = 1,
    claimed_at = clock_timestamp() - interval '10 minutes',
    completed_at = clock_timestamp() - interval '9 minutes'
where operation.operation_id = current_setting('ainigma_vm_reconcile_test.builder_operation_three_id')::uuid;

insert into private.assignment_generation_operations (
  operation_id,
  generation_id,
  profile_id,
  assignment_id,
  course_id,
  operation_kind,
  status,
  worker_host_id,
  process_generation,
  lease_token,
  lease_expires_at,
  attempt_count,
  claimed_at,
  completed_at
)
values
(
  '80000000-0000-0000-0000-000000000011'::uuid,
  current_setting('ainigma_vm_reconcile_test.generation_one_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.profile_one_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.assignment_a_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.course_a_id')::uuid,
  'provision_vm',
  'completed',
  '80000000-0000-0000-0000-000000000001'::uuid,
  '80000000-0000-0000-0000-000000000111'::uuid,
  '80000000-0000-0000-0000-000000000211'::uuid,
  clock_timestamp() - interval '2 hours',
  1,
  clock_timestamp() - interval '2 hours',
  clock_timestamp() - interval '2 hours'
),
(
  '80000000-0000-0000-0000-000000000012'::uuid,
  current_setting('ainigma_vm_reconcile_test.generation_two_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.profile_two_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.assignment_a_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.course_a_id')::uuid,
  'provision_vm',
  'completed',
  '80000000-0000-0000-0000-000000000001'::uuid,
  '80000000-0000-0000-0000-000000000112'::uuid,
  '80000000-0000-0000-0000-000000000212'::uuid,
  clock_timestamp() - interval '20 minutes',
  1,
  clock_timestamp() - interval '20 minutes',
  clock_timestamp() - interval '19 minutes'
),
(
  '80000000-0000-0000-0000-000000000013'::uuid,
  current_setting('ainigma_vm_reconcile_test.generation_three_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.profile_three_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.assignment_b_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.course_b_id')::uuid,
  'provision_vm',
  'claimed',
  '80000000-0000-0000-0000-000000000001'::uuid,
  '80000000-0000-0000-0000-000000000113'::uuid,
  '80000000-0000-0000-0000-000000000213'::uuid,
  clock_timestamp() - interval '1 minute',
  1,
  clock_timestamp() - interval '5 minutes',
  null
);

insert into private.assignment_vm_instances (
  instance_id,
  generation_id,
  profile_id,
  assignment_id,
  course_id,
  operation_id,
  operation_kind,
  worker_host_id,
  process_generation,
  provision_lease_token,
  runtime_lease_token,
  instance_incarnation,
  state,
  desired_state,
  observed_state,
  cleanup_state,
  provider_instance_ref,
  authorized_at,
  provisioning_deadline_at,
  expires_at,
  ready_at,
  last_heartbeat_at
)
values
(
  '81000000-0000-0000-0000-000000000011'::uuid,
  current_setting('ainigma_vm_reconcile_test.generation_one_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.profile_one_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.assignment_a_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.course_a_id')::uuid,
  '80000000-0000-0000-0000-000000000011'::uuid,
  'provision_vm',
  '80000000-0000-0000-0000-000000000001'::uuid,
  '80000000-0000-0000-0000-000000000111'::uuid,
  '80000000-0000-0000-0000-000000000211'::uuid,
  '80000000-0000-0000-0000-000000000311'::uuid,
  '81000000-0000-0000-0000-000000000111'::uuid,
  'running',
  'running',
  'running',
  'not_needed',
  'provider-reconcile-expired',
  clock_timestamp() - interval '2 hours',
  clock_timestamp() - interval '100 minutes',
  clock_timestamp() - interval '1 hour',
  clock_timestamp() - interval '90 minutes',
  clock_timestamp() - interval '60 minutes'
),
(
  '81000000-0000-0000-0000-000000000012'::uuid,
  current_setting('ainigma_vm_reconcile_test.generation_two_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.profile_two_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.assignment_a_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.course_a_id')::uuid,
  '80000000-0000-0000-0000-000000000012'::uuid,
  'provision_vm',
  '80000000-0000-0000-0000-000000000001'::uuid,
  '80000000-0000-0000-0000-000000000112'::uuid,
  '80000000-0000-0000-0000-000000000212'::uuid,
  '80000000-0000-0000-0000-000000000312'::uuid,
  '81000000-0000-0000-0000-000000000112'::uuid,
  'running',
  'running',
  'running',
  'not_needed',
  'provider-reconcile-stale',
  clock_timestamp() - interval '30 minutes',
  clock_timestamp() - interval '25 minutes',
  clock_timestamp() + interval '1 hour',
  clock_timestamp() - interval '20 minutes',
  clock_timestamp() - interval '10 minutes'
),
(
  '81000000-0000-0000-0000-000000000013'::uuid,
  current_setting('ainigma_vm_reconcile_test.generation_three_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.profile_three_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.assignment_b_id')::uuid,
  current_setting('ainigma_vm_reconcile_test.course_b_id')::uuid,
  '80000000-0000-0000-0000-000000000013'::uuid,
  'provision_vm',
  '80000000-0000-0000-0000-000000000001'::uuid,
  '80000000-0000-0000-0000-000000000113'::uuid,
  '80000000-0000-0000-0000-000000000213'::uuid,
  '80000000-0000-0000-0000-000000000313'::uuid,
  '81000000-0000-0000-0000-000000000113'::uuid,
  'provisioning',
  'running',
  'provisioning',
  'not_needed',
  null,
  clock_timestamp() - interval '5 minutes',
  clock_timestamp() - interval '1 minute',
  clock_timestamp() + interval '1 hour',
  null,
  null
);
reset role;

set local role ainigma_maintenance;
select extensions.is(
  private.reconcile_assignment_vm_instances(1),
  1,
  'a bounded sweep processes one expired instance when limited to one row'
);
reset role;
select extensions.ok(
  (
    select state = 'cleanup_pending'
      and desired_state = 'cleanup_requested'
      and observed_state = 'unknown'
      and cleanup_state = 'pending'
    from private.assignment_vm_instances
    where instance_id = '81000000-0000-0000-0000-000000000011'::uuid
  )
    and (
      select count(*) = 1
        and bool_and(control_kind = 'stop' and status = 'queued')
        and bool_and(last_enqueued_at is not null)
      from private.assignment_vm_control_operations
      where instance_id = '81000000-0000-0000-0000-000000000011'::uuid
    ),
  'expired execution is fenced and receives one durably enqueued stop control'
);

-- Simulate a missing delivery marker. The durable control is enough to make
-- re-enqueueing safe because the worker claim is idempotent and fenced.
set local role ainigma_function_owner;
update private.assignment_vm_control_operations
set last_enqueued_at = null
where instance_id = '81000000-0000-0000-0000-000000000011'::uuid;
reset role;
set local role ainigma_maintenance;
select extensions.is(
  private.reconcile_assignment_vm_instances(1),
  1,
  'a second bounded sweep can repair a missing cleanup delivery marker'
);
reset role;
select extensions.ok(
  (
    select last_enqueued_at is not null
      and status = 'queued'
    from private.assignment_vm_control_operations
    where instance_id = '81000000-0000-0000-0000-000000000011'::uuid
  ),
  'reconciliation re-enqueues an existing queued control without creating a duplicate'
);

set local role ainigma_maintenance;
select extensions.ok(
  private.reconcile_assignment_vm_instances(100) >= 2,
  'an unrestricted bounded sweep processes the remaining expired, stale, and provisioning fixtures'
);
reset role;
select extensions.ok(
  (
    select state = 'unknown'
      and desired_state = 'running'
      and observed_state = 'unknown'
      and cleanup_state = 'not_needed'
    from private.assignment_vm_instances
    where instance_id = '81000000-0000-0000-0000-000000000012'::uuid
  )
    and not exists (
      select 1
      from private.assignment_vm_control_operations
      where instance_id = '81000000-0000-0000-0000-000000000012'::uuid
    ),
  'a stale heartbeat changes only observation and keeps the physical reservation held'
);
select extensions.ok(
  (
    select status = 'cancelled'
      and slot is null
      and terminal_reason = 'vm provisioning expired'
    from private.assignment_generations
    where generation_id = current_setting('ainigma_vm_reconcile_test.generation_three_id')::uuid
  )
    and (
      select status = 'cancelled'
        and terminal_reason = 'vm provisioning expired'
      from private.assignment_generation_operations
      where operation_id = '80000000-0000-0000-0000-000000000013'::uuid
    )
    and (
      select state = 'cleanup_pending'
        and desired_state = 'cleanup_requested'
        and cleanup_state = 'pending'
      from private.assignment_vm_instances
      where instance_id = '81000000-0000-0000-0000-000000000013'::uuid
    )
    and (
      select count(*) = 1
        and bool_and(control_kind = 'stop' and status = 'queued')
        and bool_and(last_enqueued_at is not null)
      from private.assignment_vm_control_operations
      where instance_id = '81000000-0000-0000-0000-000000000013'::uuid
    ),
  'an expired provisioning candidate is cancelled while its unconfirmed resource remains reserved for cleanup'
);

-- Turn the first control into a durable failed cleanup outcome, then let the
-- maintenance sweep create exactly one retry intent for the same incarnation.
set local role ainigma_function_owner;
update private.assignment_vm_control_operations as control
set status = 'failed',
    worker_host_id = '80000000-0000-0000-0000-000000000001'::uuid,
    process_generation = '80000000-0000-0000-0000-000000000121'::uuid,
    lease_token = '80000000-0000-0000-0000-000000000221'::uuid,
    lease_expires_at = clock_timestamp() - interval '1 minute',
    attempt_count = 1,
    claimed_at = clock_timestamp() - interval '10 minutes',
    failed_at = clock_timestamp() - interval '1 minute',
    terminal_reason = 'provider cleanup timeout'
where control.instance_id = '81000000-0000-0000-0000-000000000011'::uuid
  and control.status = 'queued';
reset role;
set local role ainigma_maintenance;
select extensions.ok(
  private.reconcile_assignment_vm_instances(100) >= 1,
  'reconciliation retries an unfinished cleanup after a failed worker outcome'
);
reset role;
select extensions.ok(
  (
    select count(*) = 2
    from private.assignment_vm_control_operations
    where instance_id = '81000000-0000-0000-0000-000000000011'::uuid
  )
    and (
      select status = 'queued'
        and control_kind = 'stop'
        and request_idempotency_key::text like 'reconcile-%'
        and last_enqueued_at is not null
      from private.assignment_vm_control_operations
      where instance_id = '81000000-0000-0000-0000-000000000011'::uuid
        and status = 'queued'
    ),
  'failed cleanup gets one new fenced stop retry while the original failure remains durable'
);
select extensions.ok(
  (
    select state = 'cleanup_pending'
      and cleanup_state = 'pending'
      and failure_reason = 'vm execution window expired'
    from private.assignment_vm_instances
    where instance_id = '81000000-0000-0000-0000-000000000011'::uuid
  ),
  'reconciliation never releases a resource before a worker confirms cleanup'
);

select extensions.finish();
rollback;
