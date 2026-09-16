begin;

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance,
  ainigma_publisher, ainigma_artifact_builder, ainigma_vm_worker;
grant ainigma_function_owner, ainigma_maintenance to postgres;

select extensions.no_plan();

select extensions.has_table(
  'private',
  'assignment_vm_capacity',
  'VM capacity configuration table exists'
);
select extensions.has_table(
  'private',
  'assignment_vm_instances',
  'VM instance reservation table exists'
);
select extensions.ok(
  (select relrowsecurity and relforcerowsecurity
   from pg_class
   where oid = 'private.assignment_vm_capacity'::regclass),
  'VM capacity configuration has forced RLS'
);
select extensions.ok(
  (select relrowsecurity and relforcerowsecurity
   from pg_class
   where oid = 'private.assignment_vm_instances'::regclass),
  'VM instances have forced RLS'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'private.assignment_vm_capacity', 'SELECT')
    and not has_table_privilege('service_role', 'private.assignment_vm_instances', 'SELECT')
    and not has_table_privilege('ainigma_vm_worker', 'private.assignment_vm_instances', 'SELECT')
    and not has_table_privilege('ainigma_artifact_builder', 'private.assignment_vm_instances', 'INSERT')
    and not has_table_privilege('ainigma_maintenance', 'private.assignment_vm_capacity', 'UPDATE'),
  'browser, service, worker, builder, and maintenance roles have no direct VM table authority'
);
select extensions.ok(
  has_function_privilege(
    'ainigma_vm_worker',
    'private.start_worker_process(uuid)',
    'EXECUTE'
  )
    and has_function_privilege(
      'ainigma_vm_worker',
      'private.claim_assignment_vm_provision(uuid, uuid, integer)',
      'EXECUTE'
    )
    and has_function_privilege(
      'ainigma_vm_worker',
      'private.renew_assignment_vm_provision(uuid, uuid, integer)',
      'EXECUTE'
    )
    and has_function_privilege(
      'ainigma_vm_worker',
      'private.complete_assignment_vm_provision(uuid, uuid, uuid, uuid, text)',
      'EXECUTE'
    )
    and has_function_privilege(
      'ainigma_vm_worker',
      'private.fail_assignment_vm_provision(uuid, uuid, uuid, uuid, text)',
      'EXECUTE'
    )
    and has_function_privilege(
      'ainigma_vm_worker',
      'private.heartbeat_assignment_vm_instance(uuid, uuid, uuid, private.assignment_vm_observed_state)',
      'EXECUTE'
    ),
  'VM workers receive only process and fenced VM lifecycle RPCs'
);
select extensions.ok(
  has_function_privilege(
    'ainigma_maintenance',
    'private.configure_assignment_vm_capacity(integer, integer, integer, integer, integer, integer)',
    'EXECUTE'
  )
    and not has_function_privilege(
      'ainigma_vm_worker',
      'private.configure_assignment_vm_capacity(integer, integer, integer, integer, integer, integer)',
      'EXECUTE'
    )
    and not has_function_privilege(
      'ainigma_artifact_builder',
      'private.claim_assignment_vm_provision(uuid, uuid, integer)',
      'EXECUTE'
    )
    and not has_function_privilege(
      'authenticated',
      'private.heartbeat_assignment_vm_instance(uuid, uuid, uuid, private.assignment_vm_observed_state)',
      'EXECUTE'
    ),
  'maintenance owns capacity configuration while builders and browser callers cannot invoke VM RPCs'
);
select extensions.ok(
  not has_function_privilege(
    'public',
    'private.claim_assignment_vm_provision(uuid, uuid, integer)',
    'EXECUTE'
  )
    and not has_function_privilege(
      'service_role',
      'private.complete_assignment_vm_provision(uuid, uuid, uuid, uuid, text)',
      'EXECUTE'
    ),
  'default and service-role execution are revoked for VM lifecycle RPCs'
);

set local role ainigma_maintenance;
select private.configure_assignment_vm_capacity(20, 2, 120, 2700, 7200, 900);
reset role;
select extensions.is(
  (
    select global_resource_limit::text || '/' || max_concurrent_provisioning::text
      || '/' || provisioning_timeout_seconds::text || '/' || max_lifetime_seconds::text
      || '/' || max_absolute_lifetime_seconds::text || '/' || capacity_wait_seconds::text
    from private.assignment_vm_capacity
    where capacity_key
  ),
  '20/2/120/2700/7200/900',
  'VM capacity starts with the shellcoding defaults'
);
set local role ainigma_maintenance;
select extensions.throws_ok(
  $$select private.configure_assignment_vm_capacity(20, 2, 29, 2700, 7200, 900)$$,
  'PT400',
  'invalid_vm_capacity_configuration',
  'maintenance cannot configure a provisioning timeout below the bounded minimum'
);
reset role;

select set_config(
  'ainigma_vm_test.pepper_secret_id',
  vault.create_secret(
    'vm-test-pepper',
    'ainigma-vm-test',
    'temporary VM authorization test secret',
    null
  )::text,
  true
);
set local role ainigma_maintenance;
select set_config(
  'ainigma_vm_test.pepper_key_id',
  private.register_assignment_verifier_pepper(
    current_setting('ainigma_vm_test.pepper_secret_id')::uuid
  )::text,
  true
);
reset role;

set local role ainigma_publisher;
select set_config(
  'ainigma_vm_test.definition_one_id',
  private.register_assignment_definition('test-course-a', 'vm-orchestration-one')::text,
  true
);
select set_config(
  'ainigma_vm_test.version_one_id',
  private.register_assignment_version(
    current_setting('ainigma_vm_test.definition_one_id')::uuid,
    '1.2.3',
    'vm',
    array['vm:provision']::private.assignment_capability[],
    '{"os":"linux"}'::jsonb,
    null
  )::text,
  true
);
select set_config(
  'ainigma_vm_test.subpart_one_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_vm_test.version_one_id')::uuid,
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
select set_config(
  'ainigma_vm_test.definition_two_id',
  private.register_assignment_definition('test-course-a', 'vm-orchestration-two')::text,
  true
);
select set_config(
  'ainigma_vm_test.version_two_id',
  private.register_assignment_version(
    current_setting('ainigma_vm_test.definition_two_id')::uuid,
    '1.2.3',
    'vm',
    array['vm:provision']::private.assignment_capability[],
    '{"os":"linux"}'::jsonb,
    null
  )::text,
  true
);
select set_config(
  'ainigma_vm_test.subpart_two_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_vm_test.version_two_id')::uuid,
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
select extensions.ok(
  current_setting('ainigma_vm_test.definition_one_id') <> ''
    and current_setting('ainigma_vm_test.version_one_id') <> ''
    and current_setting('ainigma_vm_test.subpart_one_id') <> ''
    and current_setting('ainigma_vm_test.definition_two_id') <> ''
    and current_setting('ainigma_vm_test.version_two_id') <> ''
    and current_setting('ainigma_vm_test.subpart_two_id') <> '',
  'publisher creates two VM assignment contracts for cross-assignment reservation tests'
);
select extensions.is(
  private.publish_course_release_assignments(
    '60000000-0000-0000-0000-000000000001',
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'vm-orchestration-one',
        'assignment_version', '1.2.3'
      ),
      jsonb_build_object(
        'assignment_key', 'vm-orchestration-two',
        'assignment_version', '1.2.3'
      )
    )
  ),
  2,
  'publisher maps both VM contracts into the immutable release'
);
select extensions.is(
  private.publish_course_offering_assignments(
    'test-course-a-local',
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'vm-orchestration-one',
        'group_key', 'week-1',
        'submission_deadline', '2099-01-01T00:00:00Z'
      ),
      jsonb_build_object(
        'assignment_key', 'vm-orchestration-two',
        'group_key', 'week-1',
        'submission_deadline', '2099-01-01T00:00:00Z'
      )
    )
  ),
  2,
  'publisher creates two offering-specific VM assignment identities'
);
reset role;

select set_config(
  'ainigma_vm_test.assignment_one_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'vm-orchestration-one'
  ),
  true
);
select set_config(
  'ainigma_vm_test.assignment_two_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'vm-orchestration-two'
  ),
  true
);
select set_config(
  'ainigma_vm_test.profile_one_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = '50000000-0000-0000-0000-000000000002'
  ),
  true
);
select set_config(
  'ainigma_vm_test.profile_two_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = '50000000-0000-0000-0000-000000000007'
  ),
  true
);

set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
select set_config(
  'ainigma_vm_test.generation_one_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_vm_test.assignment_one_id')::uuid,
      '1.2.3',
      'vm-generation-one'
    )
  ),
  true
);
select extensions.is(
  (
    select pending_status
    from public.get_my_assignment_generation(
      current_setting('ainigma_vm_test.assignment_one_id')::uuid
    )
  ),
  'pending',
  'the learner VM request starts as a pending candidate'
);
reset role;

select set_config(
  'ainigma_vm_test.builder_operation_one_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_vm_test.generation_one_id')::uuid
      and operation_kind = 'build_assignment_artifact'
  ),
  true
);
select extensions.is(
  (
    select status::text || '/' || operation_kind::text
    from private.assignment_generation_operations
    where operation_id = current_setting('ainigma_vm_test.builder_operation_one_id')::uuid
  ),
  'queued/build_assignment_artifact',
  'the VM request first creates a durable artifact-builder operation'
);

-- The builder fixture is committed directly by the function owner so this
-- test can exercise VM-worker authority in one psql session. Builder fencing
-- and verifier registration are covered independently by test 13.
set local role ainigma_function_owner;
insert into private.worker_hosts (
  worker_host_id,
  database_login_role,
  worker_kind,
  host_label
)
values (
  '70000000-0000-0000-0000-000000000003'::uuid,
  'synthetic-builder',
  'artifact_builder',
  'test-synthetic-builder'
);
update private.assignment_generation_operations as operation
set status = 'completed',
    worker_host_id = '70000000-0000-0000-0000-000000000003'::uuid,
    process_generation = '70000000-0000-0000-0000-000000000103'::uuid,
    lease_token = '70000000-0000-0000-0000-000000000203'::uuid,
    lease_expires_at = clock_timestamp() + interval '10 minutes',
    attempt_count = 1,
    claimed_at = clock_timestamp(),
    completed_at = clock_timestamp()
where operation.operation_id = current_setting('ainigma_vm_test.builder_operation_one_id')::uuid;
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
  current_setting('ainigma_vm_test.pepper_key_id')::uuid,
  'hmac-sha256-v1',
  private.assignment_hmac_digest(
    current_setting('ainigma_vm_test.pepper_key_id')::uuid,
    'vm-answer-one'
  )
from private.assignment_generations as generation
join private.assignment_version_subparts as subpart
  on subpart.assignment_version_id = generation.assignment_version_id
 and subpart.assignment_definition_id = generation.assignment_definition_id
 and subpart.assignment_key = generation.assignment_key
where generation.generation_id = current_setting('ainigma_vm_test.generation_one_id')::uuid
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
  current_setting('ainigma_vm_test.builder_operation_one_id')::uuid,
  'build_assignment_artifact',
  'artifact://vm-orchestration-one/1.2.3',
  repeat('a', 64)
from private.assignment_generations as generation
where generation.generation_id = current_setting('ainigma_vm_test.generation_one_id')::uuid;
select extensions.ok(
  private.assignment_generation_vm_prerequisites_complete(
    current_setting('ainigma_vm_test.generation_one_id')::uuid
  ),
  'VM placement prerequisites require completed builder provenance and verifier material'
);
select set_config(
  'ainigma_vm_test.vm_operation_one_id',
  private.enqueue_assignment_operation(
    current_setting('ainigma_vm_test.generation_one_id')::uuid,
    'provision_vm'
  )::text,
  true
);
reset role;
select extensions.is(
  (
    select status::text || '/' || operation_kind::text
    from private.assignment_generation_operations
    where operation_id = current_setting('ainigma_vm_test.vm_operation_one_id')::uuid
  ),
  'queued/provision_vm',
  'completed builder prerequisites create exactly one queued VM operation'
);

set local role ainigma_maintenance;
select extensions.throws_ok(
  $$select private.register_worker_host(
    '70000000-0000-0000-0000-000000000002'::uuid,
    'postgres',
    'vm_worker',
    'test-vm-worker'
  )$$,
  'PT400',
  'worker_login_role_not_eligible',
  'VM registration rejects the privileged bootstrap login'
);
reset role;
set local role ainigma_function_owner;
insert into private.worker_hosts (
  worker_host_id,
  database_login_role,
  worker_kind,
  host_label
)
values (
  '70000000-0000-0000-0000-000000000002'::uuid,
  'postgres',
  'vm_worker',
  'test-vm-worker'
);
reset role;
set local role ainigma_maintenance;
select private.register_worker_assignment_support(
  '70000000-0000-0000-0000-000000000002'::uuid,
  'vm',
  '^1.0.0',
  array['vm:provision']::private.assignment_capability[],
  '{"os":"linux"}'::jsonb
);
reset role;

set local role ainigma_vm_worker;
select extensions.is(
  private.start_worker_process(
    '70000000-0000-0000-0000-000000000101'::uuid
  )::text,
  '70000000-0000-0000-0000-000000000002',
  'the registered VM worker starts a session-fenced process'
);
select extensions.throws_ok(
  $$select * from private.claim_assignment_vm_provision(
    current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
    '70000000-0000-0000-0000-000000000199'::uuid,
    300
  )$$,
  'PT409',
  'worker_process_fenced',
  'a stale process generation cannot claim VM work'
);
select
  set_config('ainigma_vm_test.instance_one_id', claimed.instance_id::text, true),
  set_config('ainigma_vm_test.provision_token_one', claimed.provision_lease_token::text, true),
  set_config('ainigma_vm_test.runtime_token_one', claimed.runtime_lease_token::text, true),
  set_config('ainigma_vm_test.incarnation_one', claimed.instance_incarnation::text, true),
  set_config('ainigma_vm_test.provisioning_deadline_one', claimed.provisioning_deadline_at::text, true),
  set_config('ainigma_vm_test.expires_one', claimed.expires_at::text, true)
from private.claim_assignment_vm_provision(
  current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
  '70000000-0000-0000-0000-000000000101'::uuid,
  300
) as claimed;
reset role;
select extensions.ok(
  current_setting('ainigma_vm_test.instance_one_id') <> ''
    and current_setting('ainigma_vm_test.provision_token_one') <> ''
    and current_setting('ainigma_vm_test.runtime_token_one') <> ''
    and current_setting('ainigma_vm_test.incarnation_one') <> '',
  'a compatible VM worker receives one instance incarnation and two opaque lease tokens'
);
select extensions.is(
  (
    select status::text || '/' || attempt_count::text
    from private.assignment_generation_operations
    where operation_id = current_setting('ainigma_vm_test.vm_operation_one_id')::uuid
  ),
  'claimed/1',
  'VM placement claims the operation exactly once'
);
select extensions.ok(
  (
    select state = 'provisioning'
      and desired_state = 'running'
      and observed_state = 'provisioning'
      and cleanup_state = 'not_needed'
      and provider_instance_ref is null
      and expires_at > clock_timestamp() + interval '44 minutes'
      and expires_at <= clock_timestamp() + interval '45 minutes' + interval '2 seconds'
      and provisioning_deadline_at > clock_timestamp() + interval '118 seconds'
      and provisioning_deadline_at <= clock_timestamp() + interval '121 seconds'
    from private.assignment_vm_instances
    where instance_id = current_setting('ainigma_vm_test.instance_one_id')::uuid
  ),
  'placement starts the runtime lifetime at authorization and bounds provisioning to 120 seconds'
);
set local role ainigma_vm_worker;
select extensions.is(
  (
    select instance_id::text || '/' || provision_lease_token::text
      || '/' || runtime_lease_token::text
    from private.claim_assignment_vm_provision(
      current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
      '70000000-0000-0000-0000-000000000101'::uuid,
      300
    )
  ),
  current_setting('ainigma_vm_test.instance_one_id') || '/'
    || current_setting('ainigma_vm_test.provision_token_one') || '/'
    || current_setting('ainigma_vm_test.runtime_token_one'),
  'a duplicate claim by the same live process returns the original reservation'
);
select extensions.ok(
  private.renew_assignment_vm_provision(
    current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
    current_setting('ainigma_vm_test.provision_token_one')::uuid,
    300
  ) > clock_timestamp(),
  'the owning VM worker can renew its provisioning lease'
);
select extensions.throws_ok(
  $$select private.renew_assignment_vm_provision(
    current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
    '70000000-0000-0000-0000-000000000299'::uuid,
    300
  )$$,
  'PT409',
  'assignment_operation_lease_conflict',
  'a wrong provisioning lease token cannot renew VM work'
);
select extensions.throws_ok(
  $$select * from private.complete_assignment_vm_provision(
    current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
    current_setting('ainigma_vm_test.provision_token_one')::uuid,
    current_setting('ainigma_vm_test.instance_one_id')::uuid,
    current_setting('ainigma_vm_test.incarnation_one')::uuid,
    ' provider-one '
  )$$,
  'PT400',
  'invalid_provider_instance_ref',
  'VM readiness rejects uncanonical provider identifiers'
);
reset role;
-- throws_ok rolls back the attempted transition together with the rejected
-- completion, leaving the original fixture available for the success path.
select extensions.throws_ok($test$
  do $body$
  begin
    perform private.transition_course_membership(
      (select course_id from private.assignments where id = current_setting('ainigma_vm_test.assignment_one_id')::uuid),
      current_setting('ainigma_vm_test.profile_one_id')::uuid,
      'learner', 'revoked',
      (select profile_id from private.auth_user_links where auth_user_id = '50000000-0000-0000-0000-000000000001'),
      'revocation readiness regression');
    set local role ainigma_vm_worker;
    perform private.complete_assignment_vm_provision(
      current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
      current_setting('ainigma_vm_test.provision_token_one')::uuid,
      current_setting('ainigma_vm_test.instance_one_id')::uuid,
      current_setting('ainigma_vm_test.incarnation_one')::uuid, 'provider-one');
  end
  $body$;
$test$, 'PT403', 'assignment_membership_inactive',
  'revocation between claim and completion prevents VM readiness');
select extensions.throws_ok($test$
  do $body$
  begin
    delete from private.worker_assignment_support where assignment_backend = 'vm';
    set local role ainigma_vm_worker;
    perform private.complete_assignment_vm_provision(
      current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
      current_setting('ainigma_vm_test.provision_token_one')::uuid,
      current_setting('ainigma_vm_test.instance_one_id')::uuid,
      current_setting('ainigma_vm_test.incarnation_one')::uuid, 'provider-one');
  end
  $body$;
$test$, 'PT409', 'worker_assignment_compatibility_mismatch',
  'revoked worker support cannot complete provisioning');
set local role ainigma_vm_worker;
select extensions.is(
  (
    select operation_status || '/' || generation_status || '/' || slot || '/' || instance_state
    from private.complete_assignment_vm_provision(
      current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
      current_setting('ainigma_vm_test.provision_token_one')::uuid,
      current_setting('ainigma_vm_test.instance_one_id')::uuid,
      current_setting('ainigma_vm_test.incarnation_one')::uuid,
      'provider-one'
    )
  ),
  'completed/ready/current/running',
  'VM readiness atomically completes the operation and promotes the generation'
);
reset role;
select extensions.ok(
  (
    select generation.status = 'ready'
      and generation.slot = 'current'
      and operation.status = 'completed'
      and instance.state = 'running'
      and instance.observed_state = 'running'
      and instance.provider_instance_ref = 'provider-one'
      and instance.ready_at is not null
    from private.assignment_generations as generation
    join private.assignment_generation_operations as operation
      on operation.generation_id = generation.generation_id
     and operation.profile_id = generation.profile_id
     and operation.assignment_id = generation.assignment_id
     and operation.course_id = generation.course_id
     and operation.operation_kind = 'provision_vm'
    join private.assignment_vm_instances as instance
      on instance.generation_id = generation.generation_id
     and instance.profile_id = generation.profile_id
     and instance.assignment_id = generation.assignment_id
     and instance.course_id = generation.course_id
    where generation.generation_id = current_setting('ainigma_vm_test.generation_one_id')::uuid
  ),
  'readiness leaves one exact running instance and a ready current generation'
);
set local role ainigma_vm_worker;
select extensions.is(
  (
    select operation_status || '/' || generation_status || '/' || slot || '/' || provider_instance_ref
    from private.complete_assignment_vm_provision(
      current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
      current_setting('ainigma_vm_test.provision_token_one')::uuid,
      current_setting('ainigma_vm_test.instance_one_id')::uuid,
      current_setting('ainigma_vm_test.incarnation_one')::uuid,
      'provider-one'
    )
  ),
  'completed/ready/current/provider-one',
  'a matching readiness retry returns the recorded outcome without a second instance'
);
select extensions.throws_ok(
  $$select * from private.complete_assignment_vm_provision(
    current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
    current_setting('ainigma_vm_test.provision_token_one')::uuid,
    current_setting('ainigma_vm_test.instance_one_id')::uuid,
    current_setting('ainigma_vm_test.incarnation_one')::uuid,
    'provider-other'
  )$$,
  'PT409',
  'vm_completion_conflict',
  'a completed VM operation cannot be rebound to another provider resource'
);
select extensions.is(
  (
    select instance_state || '/' || observed_state
    from private.heartbeat_assignment_vm_instance(
      current_setting('ainigma_vm_test.instance_one_id')::uuid,
      current_setting('ainigma_vm_test.incarnation_one')::uuid,
      current_setting('ainigma_vm_test.runtime_token_one')::uuid,
      'unknown'
    )
  ),
  'unknown/unknown',
  'a valid runtime heartbeat can retain an unknown resource observation'
);
select extensions.is(
  (
    select instance_state || '/' || observed_state
    from private.heartbeat_assignment_vm_instance(
      current_setting('ainigma_vm_test.instance_one_id')::uuid,
      current_setting('ainigma_vm_test.incarnation_one')::uuid,
      current_setting('ainigma_vm_test.runtime_token_one')::uuid,
      'running'
    )
  ),
  'running/running',
  'a later runtime heartbeat can restore the running observation'
);
select extensions.throws_ok(
  $$select * from private.heartbeat_assignment_vm_instance(
    current_setting('ainigma_vm_test.instance_one_id')::uuid,
    current_setting('ainigma_vm_test.incarnation_one')::uuid,
    '70000000-0000-0000-0000-000000000299'::uuid,
    'running'
  )$$,
  'PT409',
  'vm_instance_lease_conflict',
  'a wrong runtime lease token cannot report VM observations'
);
select extensions.throws_ok(
  $$select * from private.heartbeat_assignment_vm_instance(
    current_setting('ainigma_vm_test.instance_one_id')::uuid,
    current_setting('ainigma_vm_test.incarnation_one')::uuid,
    current_setting('ainigma_vm_test.runtime_token_one')::uuid,
    'provisioning'
  )$$,
  'PT400',
  'invalid_vm_heartbeat_state',
  'runtime heartbeats cannot smuggle a provisioning observation'
);
reset role;

-- A second learner exercises failure fencing without sharing the first
-- learner’s open runtime reservation.
set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000007', true);
select set_config(
  'ainigma_vm_test.generation_two_learner_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_vm_test.assignment_one_id')::uuid,
      '1.2.3',
      'vm-generation-two-learner'
    )
  ),
  true
);
reset role;
select set_config(
  'ainigma_vm_test.builder_operation_two_learner_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_vm_test.generation_two_learner_id')::uuid
      and operation_kind = 'build_assignment_artifact'
  ),
  true
);
set local role ainigma_function_owner;
update private.assignment_generation_operations as operation
set status = 'completed',
    worker_host_id = '70000000-0000-0000-0000-000000000003'::uuid,
    process_generation = '70000000-0000-0000-0000-000000000104'::uuid,
    lease_token = '70000000-0000-0000-0000-000000000204'::uuid,
    lease_expires_at = clock_timestamp() + interval '10 minutes',
    attempt_count = 1,
    claimed_at = clock_timestamp(),
    completed_at = clock_timestamp()
where operation.operation_id = current_setting('ainigma_vm_test.builder_operation_two_learner_id')::uuid;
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
  current_setting('ainigma_vm_test.pepper_key_id')::uuid,
  'hmac-sha256-v1',
  private.assignment_hmac_digest(
    current_setting('ainigma_vm_test.pepper_key_id')::uuid,
    'vm-answer-two-learner'
  )
from private.assignment_generations as generation
join private.assignment_version_subparts as subpart
  on subpart.assignment_version_id = generation.assignment_version_id
 and subpart.assignment_definition_id = generation.assignment_definition_id
 and subpart.assignment_key = generation.assignment_key
where generation.generation_id = current_setting('ainigma_vm_test.generation_two_learner_id')::uuid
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
  current_setting('ainigma_vm_test.builder_operation_two_learner_id')::uuid,
  'build_assignment_artifact',
  'artifact://vm-orchestration-one/1.2.3/learner-two',
  repeat('b', 64)
from private.assignment_generations as generation
where generation.generation_id = current_setting('ainigma_vm_test.generation_two_learner_id')::uuid;
select set_config(
  'ainigma_vm_test.vm_operation_two_learner_id',
  private.enqueue_assignment_operation(
    current_setting('ainigma_vm_test.generation_two_learner_id')::uuid,
    'provision_vm'
  )::text,
  true
);
select extensions.ok(
  private.assignment_generation_vm_prerequisites_complete(
    current_setting('ainigma_vm_test.generation_two_learner_id')::uuid
  ),
  'the failure fixture has the same committed VM prerequisites'
);
reset role;
set local role ainigma_vm_worker;
select
  set_config('ainigma_vm_test.instance_two_learner_id', claimed.instance_id::text, true),
  set_config('ainigma_vm_test.provision_token_two_learner', claimed.provision_lease_token::text, true),
  set_config('ainigma_vm_test.incarnation_two_learner', claimed.instance_incarnation::text, true)
from private.claim_assignment_vm_provision(
  current_setting('ainigma_vm_test.vm_operation_two_learner_id')::uuid,
  '70000000-0000-0000-0000-000000000101'::uuid,
  300
) as claimed;
select extensions.is(
  (
    select instance_state || '/' || cleanup_state
    from private.fail_assignment_vm_provision(
      current_setting('ainigma_vm_test.vm_operation_two_learner_id')::uuid,
      current_setting('ainigma_vm_test.provision_token_two_learner')::uuid,
      current_setting('ainigma_vm_test.instance_two_learner_id')::uuid,
      current_setting('ainigma_vm_test.incarnation_two_learner')::uuid,
      'provider timeout'
    )
  ),
  'cleanup_pending/pending',
  'VM failure fences the generation while retaining a cleanup reservation'
);
reset role;
select extensions.ok(
  (
    select operation.status = 'failed'
      and generation.status = 'failed'
      and generation.slot is null
      and instance.state = 'cleanup_pending'
      and instance.desired_state = 'cleanup_requested'
      and instance.observed_state = 'unknown'
      and instance.cleanup_state = 'pending'
      and instance.failure_reason = 'provider timeout'
    from private.assignment_generation_operations as operation
    join private.assignment_generations as generation
      on generation.generation_id = operation.generation_id
     and generation.profile_id = operation.profile_id
     and generation.assignment_id = operation.assignment_id
     and generation.course_id = operation.course_id
    join private.assignment_vm_instances as instance
      on instance.operation_id = operation.operation_id
     and instance.generation_id = operation.generation_id
     and instance.profile_id = operation.profile_id
     and instance.assignment_id = operation.assignment_id
     and instance.course_id = operation.course_id
    where operation.operation_id = current_setting('ainigma_vm_test.vm_operation_two_learner_id')::uuid
  ),
  'failed VM work preserves an explicit cleanup-pending physical reservation'
);
set local role ainigma_vm_worker;
select extensions.is(
  (
    select operation_status || '/' || generation_status || '/' || instance_state || '/' || cleanup_state
    from private.fail_assignment_vm_provision(
      current_setting('ainigma_vm_test.vm_operation_two_learner_id')::uuid,
      current_setting('ainigma_vm_test.provision_token_two_learner')::uuid,
      current_setting('ainigma_vm_test.instance_two_learner_id')::uuid,
      current_setting('ainigma_vm_test.incarnation_two_learner')::uuid,
      'provider timeout'
    )
  ),
  'failed/failed/cleanup_pending/pending',
  'a matching failure retry returns the recorded cleanup outcome'
);
reset role;

-- The first learner may not create a pending request in another assignment
-- while the first assignment’s VM is live, and may not create two VM requests
-- across assignments at once.
set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
select set_config(
  'ainigma_vm_test.generation_cross_assignment_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_vm_test.assignment_two_id')::uuid,
      '1.2.3',
      'vm-generation-cross-assignment'
    )
  ),
  true
);
select extensions.throws_ok(
  $$select * from public.request_assignment_generation(
    current_setting('ainigma_vm_test.assignment_one_id')::uuid,
    '1.2.3',
    'vm-generation-replacement-while-pending'
  )$$,
  'PT409',
  'vm_generation_already_pending',
  'one learner cannot queue a second VM generation across assignments'
);
reset role;
select extensions.is(
  (
    select count(*)::text
    from private.assignment_generations
    where profile_id = current_setting('ainigma_vm_test.profile_one_id')::uuid
      and backend = 'vm'
      and slot = 'pending'
  ),
  '1',
  'the pending VM uniqueness index leaves one pending generation for the learner'
);
set local role ainigma_function_owner;
select extensions.ok(
  exists (
    select 1
    from private.assignment_generations as generation
    where generation.generation_id = current_setting('ainigma_vm_test.generation_cross_assignment_id')::uuid
  ),
  'the cross-assignment VM request is durable before placement is denied'
);
select set_config(
  'ainigma_vm_test.cross_builder_operation_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_vm_test.generation_cross_assignment_id')::uuid
      and operation_kind = 'build_assignment_artifact'
  ),
  true
);
update private.assignment_generation_operations as operation
set status = 'completed',
    worker_host_id = '70000000-0000-0000-0000-000000000003'::uuid,
    process_generation = '70000000-0000-0000-0000-000000000105'::uuid,
    lease_token = '70000000-0000-0000-0000-000000000205'::uuid,
    lease_expires_at = clock_timestamp() + interval '10 minutes',
    attempt_count = 1,
    claimed_at = clock_timestamp(),
    completed_at = clock_timestamp()
where operation.operation_id = current_setting('ainigma_vm_test.cross_builder_operation_id')::uuid;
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
  current_setting('ainigma_vm_test.pepper_key_id')::uuid,
  'hmac-sha256-v1',
  private.assignment_hmac_digest(
    current_setting('ainigma_vm_test.pepper_key_id')::uuid,
    'vm-answer-cross-assignment'
  )
from private.assignment_generations as generation
join private.assignment_version_subparts as subpart
  on subpart.assignment_version_id = generation.assignment_version_id
 and subpart.assignment_definition_id = generation.assignment_definition_id
 and subpart.assignment_key = generation.assignment_key
where generation.generation_id = current_setting('ainigma_vm_test.generation_cross_assignment_id')::uuid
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
  current_setting('ainigma_vm_test.cross_builder_operation_id')::uuid,
  'build_assignment_artifact',
  'artifact://vm-orchestration-two/1.2.3',
  repeat('c', 64)
from private.assignment_generations as generation
where generation.generation_id = current_setting('ainigma_vm_test.generation_cross_assignment_id')::uuid;
select set_config(
  'ainigma_vm_test.cross_vm_operation_id',
  private.enqueue_assignment_operation(
    current_setting('ainigma_vm_test.generation_cross_assignment_id')::uuid,
    'provision_vm'
  )::text,
  true
);
reset role;
set local role ainigma_vm_worker;
select extensions.throws_ok(
  $$select * from private.claim_assignment_vm_provision(
    current_setting('ainigma_vm_test.cross_vm_operation_id')::uuid,
    '70000000-0000-0000-0000-000000000101'::uuid,
    300
  )$$,
  'PT409',
  'learner_vm_instance_exists',
  'a learner with a live VM cannot claim another assignment instance'
);
reset role;
select extensions.is(
  (
    select count(*)::text
    from private.assignment_vm_instances
    where profile_id = current_setting('ainigma_vm_test.profile_one_id')::uuid
      and state in ('provisioning', 'running', 'stopping', 'unknown', 'cleanup_pending')
  ),
  '1',
  'a denied cross-assignment claim does not create a second open VM instance'
);

select private.transition_course_membership(
  (select course_id from private.assignments where id = current_setting('ainigma_vm_test.assignment_one_id')::uuid),
  current_setting('ainigma_vm_test.profile_one_id')::uuid,
  'learner', 'revoked',
  (select profile_id from private.auth_user_links where auth_user_id = '50000000-0000-0000-0000-000000000001'),
  'running VM revocation regression');
select extensions.is((select state::text || '/' || cleanup_state::text
  from private.assignment_vm_instances where instance_id = current_setting('ainigma_vm_test.instance_one_id')::uuid),
  'cleanup_pending/pending', 'revocation durably requests cleanup of an already running VM');
select extensions.ok(not exists (select 1 from private.assignment_generations
  where profile_id = current_setting('ainigma_vm_test.profile_one_id')::uuid and slot = 'pending'),
  'revocation cancels pending replacements');
set local role ainigma_vm_worker;
select extensions.throws_ok($$select private.heartbeat_assignment_vm_instance(
  current_setting('ainigma_vm_test.instance_one_id')::uuid,
  current_setting('ainigma_vm_test.incarnation_one')::uuid,
  current_setting('ainigma_vm_test.runtime_token_one')::uuid, 'running')$$,
  'PT403', 'assignment_membership_inactive', 'revoked access cannot restore a VM with a heartbeat');
select extensions.throws_ok($$select private.complete_assignment_vm_provision(
  current_setting('ainigma_vm_test.vm_operation_one_id')::uuid,
  current_setting('ainigma_vm_test.provision_token_one')::uuid,
  current_setting('ainigma_vm_test.instance_one_id')::uuid,
  current_setting('ainigma_vm_test.incarnation_one')::uuid, 'provider-one')$$,
  'PT403', 'assignment_membership_inactive', 'revocation also fences completion replays');
reset role;
set local role ainigma_maintenance;
select private.reconcile_assignment_vm_instances(100);
reset role;
select extensions.ok(exists (select 1 from private.assignment_vm_control_operations
  where instance_id = current_setting('ainigma_vm_test.instance_one_id')::uuid
    and status = 'queued' and control_kind = 'stop'),
  'reconciliation queues cleanup even though the VM lifetime has not expired');
select set_config('ainigma_vm_test.revocation_control', (select control_operation_id::text
  from private.assignment_vm_control_operations
  where instance_id = current_setting('ainigma_vm_test.instance_one_id')::uuid and status = 'queued'), true);
set local role ainigma_vm_worker;
select extensions.lives_ok($$select private.claim_assignment_vm_cleanup(
  current_setting('ainigma_vm_test.revocation_control')::uuid,
  '70000000-0000-0000-0000-000000000101', 300)$$,
  'the owning host can still clean up after learner access is revoked');
reset role;
select * from extensions.finish();
rollback;
