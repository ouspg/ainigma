begin;
\ir fixtures/seed_identities.inc

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance,
  ainigma_publisher, ainigma_artifact_builder, ainigma_instance_worker;
grant ainigma_maintenance to postgres;
grant ainigma_artifact_builder to postgres;

select extensions.plan(64);

-- Builder replacement invariants are independent of learner permissions.
-- Seed operator-created candidates directly; this is not a learner API.
create function pg_temp.seed_artifact_replacement(p_key text)
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  insert into private.assignment_generations (
    profile_id, assignment_id, course_id, course_definition_key,
    course_definition_release_id, assignment_definition_id,
    assignment_version_id, assignment_key, backend, slot, status,
    request_idempotency_key
  )
  select profile_id, assignment_id, course_id, course_definition_key,
    course_definition_release_id, assignment_definition_id,
    assignment_version_id, assignment_key, backend, 'pending', 'pending', p_key
  from private.assignment_generations
  where generation_id = current_setting('ainigma_builder_test.artifact_generation_id')::uuid
  returning generation_id into v_id;
  perform private.enqueue_assignment_generation_operation(v_id);
  return v_id;
end
$$;

select extensions.has_table(
  'private',
  'assignment_generation_operations',
  'durable generation operations table exists'
);
select extensions.has_table(
  'private',
  'assignment_generation_artifacts',
  'generation artifact provenance table exists'
);
select extensions.ok(
  (select relrowsecurity and relforcerowsecurity
   from pg_class
   where oid = 'private.assignment_generation_operations'::regclass),
  'generation operations have forced RLS'
);
select extensions.ok(
  (select relrowsecurity and relforcerowsecurity
   from pg_class
   where oid = 'private.assignment_generation_artifacts'::regclass),
  'generation artifacts have forced RLS'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'private.assignment_generation_operations', 'SELECT')
    and not has_table_privilege('authenticated', 'private.assignment_generation_artifacts', 'SELECT'),
  'browser callers cannot read orchestration tables directly'
);
select extensions.ok(
  not has_table_privilege('service_role', 'private.assignment_generation_operations', 'SELECT')
    and not has_table_privilege('service_role', 'private.assignment_generation_artifacts', 'SELECT'),
  'service role cannot read orchestration tables directly'
);
select extensions.ok(
  not has_table_privilege('ainigma_artifact_builder', 'private.assignment_generation_operations', 'SELECT')
    and not has_table_privilege('ainigma_artifact_builder', 'private.assignment_generation_artifacts', 'INSERT'),
  'artifact builders cannot bypass orchestration RPCs with table access'
);
select extensions.ok(
  not has_table_privilege('ainigma_instance_worker', 'private.assignment_generation_operations', 'SELECT')
    and not has_table_privilege('ainigma_instance_worker', 'private.assignment_generation_artifacts', 'SELECT'),
  'instance workers cannot read builder operation or artifact tables directly'
);
select extensions.ok(
  has_function_privilege('ainigma_artifact_builder', 'private.claim_assignment_artifact_build(uuid, uuid, integer)', 'EXECUTE')
    and has_function_privilege('ainigma_artifact_builder', 'private.renew_assignment_artifact_build(uuid, uuid, integer)', 'EXECUTE')
    and has_function_privilege('ainigma_artifact_builder', 'private.register_generated_assignment_verifier(uuid, uuid, text, text, uuid)', 'EXECUTE')
    and has_function_privilege('ainigma_artifact_builder', 'private.complete_assignment_artifact_build(uuid, uuid, text, text)', 'EXECUTE')
    and has_function_privilege('ainigma_artifact_builder', 'private.fail_assignment_artifact_build(uuid, uuid, text)', 'EXECUTE'),
  'artifact builders receive only their five fenced RPCs'
);
select extensions.ok(
  not has_function_privilege('anon', 'private.claim_assignment_artifact_build(uuid, uuid, integer)', 'EXECUTE')
    and not has_function_privilege('authenticated', 'private.register_generated_assignment_verifier(uuid, uuid, text, text, uuid)', 'EXECUTE')
    and not has_function_privilege('ainigma_instance_worker', 'private.register_generated_assignment_verifier(uuid, uuid, text, text, uuid)', 'EXECUTE'),
  'anonymous, browser, and instance roles cannot call builder verifier APIs'
);
select extensions.ok(
  not has_function_privilege('ainigma_artifact_builder', 'private.enqueue_assignment_operation(uuid, private.assignment_generation_operation_kind)', 'EXECUTE')
    and not has_function_privilege('ainigma_artifact_builder', 'private.enqueue_assignment_generation_operation(uuid)', 'EXECUTE'),
  'artifact builders cannot enqueue arbitrary generation operations'
);
select extensions.ok(
  has_function_privilege('ainigma_function_owner', 'private.enqueue_assignment_operation(uuid, private.assignment_generation_operation_kind)', 'EXECUTE'),
  'only the trusted function owner can enqueue derived operations'
);

set local role ainigma_function_owner;
select extensions.ok(
  private.assignment_version_satisfies_range(
    '1.2.3+build-7'::private.assignment_semver,
    '^1.0.0'::private.assignment_semver_range
  )
    and private.assignment_version_satisfies_range(
      '1.2.3'::private.assignment_semver,
      '>=1.2.0 <2.0.0'::private.assignment_semver_range
    )
    and not private.assignment_version_satisfies_range(
      '2.0.0'::private.assignment_semver,
      '^1.0.0'::private.assignment_semver_range
    ),
  'worker SemVer compatibility handles exact cores, ranges, and build metadata'
);
select pg_temp.test_reset_authentication();

select set_config(
  'ainigma_builder_test.vault_secret_id',
  vault.create_secret(
    'builder-test-pepper',
    'ainigma-builder-test',
    'temporary test secret',
    null
  )::text,
  true
);
set local role ainigma_maintenance;
select set_config(
  'ainigma_builder_test.pepper_key_id',
  private.register_assignment_verifier_pepper(
    current_setting('ainigma_builder_test.vault_secret_id')::uuid
  )::text,
  true
);
select pg_temp.test_reset_authentication();

set local role ainigma_publisher;
select set_config(
  'ainigma_builder_test.artifact_definition_id',
  private.register_assignment_definition('test-course-a', 'builder-artifact-one')::text,
  true
);
select set_config(
  'ainigma_builder_test.artifact_version_id',
  private.register_assignment_version(
    current_setting('ainigma_builder_test.artifact_definition_id')::uuid,
    '1.2.3+build-7',
    'artifact',
    5,
    1,
    array['artifact:build']::private.assignment_capability[],
    '{"os":"linux"}'::jsonb,
    null
  )::text,
  true
);
select set_config(
  'ainigma_builder_test.artifact_subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_builder_test.artifact_version_id')::uuid,
    'answer',
    'learner_answer',
    5,
    true,
    'trim-v1',
    'generated',
    128
  )::text,
  true
);
select set_config(
  'ainigma_builder_test.indicator_subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_builder_test.artifact_version_id')::uuid,
    'indicator',
    'learner_answer',
    0,
    false,
    'exact-v1',
    'generated',
    128,
    'automatic',
    true
  )::text,
  true
);
select extensions.ok(
  current_setting('ainigma_builder_test.artifact_definition_id') <> ''
    and current_setting('ainigma_builder_test.artifact_version_id') <> ''
    and current_setting('ainigma_builder_test.artifact_subpart_id') <> '',
  'publisher creates the generated-verifier artifact fixture'
);
select pg_temp.test_reset_authentication();
select extensions.ok(
  (select allow_generated_answer_reuse
   from private.assignment_version_subparts
   where id = current_setting('ainigma_builder_test.indicator_subpart_id')::uuid)
  and not (select allow_generated_answer_reuse
           from private.assignment_version_subparts
           where id = current_setting('ainigma_builder_test.artifact_subpart_id')::uuid),
  'only the explicitly marked indicator permits answer reuse'
);
set local role ainigma_publisher;

select set_config(
  'ainigma_builder_test.instance_definition_id',
  private.register_assignment_definition('test-course-a', 'builder-instance-one')::text,
  true
);
select set_config(
  'ainigma_builder_test.instance_version_id',
  private.register_assignment_version(
    current_setting('ainigma_builder_test.instance_definition_id')::uuid,
    '1.2.3',
    'instance',
    5,
    1,
    array['artifact:build']::private.assignment_capability[],
    '{"os":"linux"}'::jsonb,
    null
  )::text,
  true
);
select set_config(
  'ainigma_builder_test.instance_subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_builder_test.instance_version_id')::uuid,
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
  current_setting('ainigma_builder_test.instance_definition_id') <> ''
    and current_setting('ainigma_builder_test.instance_version_id') <> ''
    and current_setting('ainigma_builder_test.instance_subpart_id') <> '',
  'publisher creates the instance artifact prerequisite fixture'
);

select extensions.is(
  private.publish_course_release_assignments(
    pg_temp.test_course_release_id('test-course-a-local'),
    jsonb_build_array(
      jsonb_build_object('assignment_key', 'builder-artifact-one', 'assignment_version', '1.2.3+build-7'),
      jsonb_build_object('assignment_key', 'builder-instance-one', 'assignment_version', '1.2.3')
    )
  ),
  2,
  'publisher maps both builder fixtures to the immutable release'
);
select extensions.is(
  private.publish_course_offering_assignments(
    'test-course-a-test-course-a-local',
    jsonb_build_array(
      jsonb_build_object('assignment_key', 'builder-artifact-one', 'group_key', 'week-1', 'submission_deadline', '2099-01-01T00:00:00Z'),
      jsonb_build_object('assignment_key', 'builder-instance-one', 'group_key', 'week-1', 'submission_deadline', '2099-01-01T00:00:00Z')
    )
  ),
  2,
  'publisher creates both offering-specific generation identities'
);
select pg_temp.test_reset_authentication();

select set_config(
  'ainigma_builder_test.artifact_assignment_id',
  (select assignment.id::text from private.assignments as assignment where assignment.assignment_key = 'builder-artifact-one'),
  true
);
select set_config(
  'ainigma_builder_test.instance_assignment_id',
  (select assignment.id::text from private.assignments as assignment where assignment.assignment_key = 'builder-instance-one'),
  true
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select set_config(
  'ainigma_builder_test.artifact_generation_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_builder_test.artifact_assignment_id')::uuid,
      '1.2.3+build-7',
      'builder-artifact-generation-1'
    )
  ),
  true
);
select extensions.is(
  (
    select pending_status
    from public.get_my_assignment_generation(
      current_setting('ainigma_builder_test.artifact_assignment_id')::uuid
    )
  ),
  'pending',
  'artifact generation starts as a pending candidate'
);
select pg_temp.test_reset_authentication();

select set_config(
  'ainigma_builder_test.artifact_operation_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_builder_test.artifact_generation_id')::uuid
      and operation_kind = 'build_assignment_artifact'
  ),
  true
);
select extensions.is(
  (
    select status::text || '/' || operation_kind::text
    from private.assignment_generation_operations
    where operation_id = current_setting('ainigma_builder_test.artifact_operation_id')::uuid
  ),
  'queued/build_assignment_artifact',
  'the generation request creates one queued builder operation'
);
select extensions.ok(
  exists (
    select 1
    from pgmq.q_build_assignment_artifact as message
    where message.message ->> 'operation_id' = current_setting('ainigma_builder_test.artifact_operation_id')
      and message.message ->> 'generation_id' = current_setting('ainigma_builder_test.artifact_generation_id')
      and message.message ->> 'assignment_version' = '1.2.3+build-7'
      and message.message ->> 'backend' = 'artifact'
  ),
  'the builder queue envelope contains only derived operation identity and contract metadata'
);

set local role ainigma_artifact_builder;
select extensions.throws_ok(
  $$select * from private.claim_assignment_artifact_build(
    current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
    '70000000-0000-0000-0000-000000000001'::uuid,
    300
  )$$,
  'PT404',
  'worker_host_not_registered',
  'an unregistered session-bound worker cannot claim work'
);
select pg_temp.test_reset_authentication();

-- The psql test harness cannot change session_user to a disposable LOGIN role
-- inside one connection. First verify that the operator registration RPC still
-- rejects the privileged bootstrap login, then install a synthetic host row for
-- this transaction. The builder RPCs still resolve it from session_user, and the
-- surrounding rollback removes the fixture.
set local role ainigma_maintenance;
select extensions.throws_ok(
  $$select private.register_worker_host(
    '70000000-0000-0000-0000-000000000001'::uuid,
    'postgres',
    'artifact_builder',
    'test-artifact-builder'
  )$$,
  'PT400',
  'worker_login_role_not_eligible',
  'worker registration rejects the privileged bootstrap login'
);
select pg_temp.test_reset_authentication();
set local role ainigma_function_owner;
insert into private.worker_hosts (
  worker_host_id,
  database_login_role,
  worker_kind,
  host_label
)
values (
  '70000000-0000-0000-0000-000000000001'::uuid,
  'postgres',
  'artifact_builder',
  'test-artifact-builder'
);
select extensions.is(
  (
    select worker_host_id::text
    from private.worker_hosts
    where worker_host_id = '70000000-0000-0000-0000-000000000001'::uuid
  ),
  '70000000-0000-0000-0000-000000000001',
  'the test binds the current session identity to a builder host fixture'
);
select private.register_worker_assignment_support(
  '70000000-0000-0000-0000-000000000001'::uuid,
  'artifact',
  '^1.0.0',
  array['artifact:build']::private.assignment_capability[],
  '{"os":"linux"}'::jsonb
);
select private.register_worker_assignment_support(
  '70000000-0000-0000-0000-000000000001'::uuid,
  'instance',
  '^1.0.0',
  array['artifact:build']::private.assignment_capability[],
  '{"os":"linux"}'::jsonb
);
select extensions.is(
  (
    select count(*)::integer
    from private.worker_assignment_support
    where worker_host_id = '70000000-0000-0000-0000-000000000001'::uuid
  ),
  2,
  'the builder host advertises separate artifact and instance backend compatibility'
);
select pg_temp.test_reset_authentication();

set local role ainigma_artifact_builder;
select extensions.is(
  private.start_worker_process('70000000-0000-0000-0000-000000000001'::uuid)::text,
  '70000000-0000-0000-0000-000000000001',
  'the registered builder starts a fenced process generation'
);
select extensions.throws_ok(
  $$select * from private.claim_assignment_artifact_build(
    current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
    '70000000-0000-0000-0000-000000000099'::uuid,
    300
  )$$,
  'PT409',
  'worker_process_fenced',
  'a stale process generation cannot claim a queued operation'
);
select set_config(
  'ainigma_builder_test.artifact_lease_token',
  (
    select lease_token::text
    from private.claim_assignment_artifact_build(
      current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
      '70000000-0000-0000-0000-000000000001'::uuid,
      300
    )
  ),
  true
);
select pg_temp.test_reset_authentication();
select extensions.ok(
  current_setting('ainigma_builder_test.artifact_lease_token') <> '',
  'a compatible active builder claims the operation with a lease token'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select attempt_count::integer
    from private.assignment_generation_operations
    where operation_id = current_setting('ainigma_builder_test.artifact_operation_id')::uuid
  ),
  1,
  'the first builder claim records one attempt'
);
set local role ainigma_artifact_builder;
select extensions.is(
  (
    select lease_token::text
    from private.claim_assignment_artifact_build(
      current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
      '70000000-0000-0000-0000-000000000001'::uuid,
      300
    )
  ),
  current_setting('ainigma_builder_test.artifact_lease_token'),
  'a duplicate claim by the same live process is idempotent'
);
select extensions.ok(
  private.renew_assignment_artifact_build(
    current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
    current_setting('ainigma_builder_test.artifact_lease_token')::uuid,
    300
  ) > clock_timestamp(),
  'the owning builder can renew its unexpired lease'
);
select extensions.throws_ok(
  $$select private.renew_assignment_artifact_build(
    current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
    '70000000-0000-0000-0000-000000000099'::uuid,
    300
  )$$,
  'PT409',
  'assignment_operation_lease_conflict',
  'a wrong lease token cannot renew builder work'
);
select set_config(
  'ainigma_builder_test.artifact_verifier_id',
  (
    select private.register_generated_assignment_verifier(
      current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
      current_setting('ainigma_builder_test.artifact_lease_token')::uuid,
      'answer',
      '  generated-answer  ',
      current_setting('ainigma_builder_test.pepper_key_id')::uuid
    )::text
  ),
  true
);
select private.register_generated_assignment_verifier(
  current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
  current_setting('ainigma_builder_test.artifact_lease_token')::uuid,
  'indicator', '/OpenAction',
  current_setting('ainigma_builder_test.pepper_key_id')::uuid
);
select pg_temp.test_reset_authentication();
select extensions.ok(
  exists (
    select 1
    from private.assignment_verifiers as verifier
    where verifier.verifier_id = current_setting('ainigma_builder_test.artifact_verifier_id')::uuid
      and verifier.verifier_kind = 'generated'
      and verifier.generation_id = current_setting('ainigma_builder_test.artifact_generation_id')::uuid
      and octet_length(verifier.expected_digest) = 32
  ),
  'generated verifier registration stores an exact scoped digest and no answer payload'
);
set local role ainigma_artifact_builder;
select extensions.is(
  private.register_generated_assignment_verifier(
    current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
    current_setting('ainigma_builder_test.artifact_lease_token')::uuid,
    'answer',
    'generated-answer',
    current_setting('ainigma_builder_test.pepper_key_id')::uuid
  )::text,
  current_setting('ainigma_builder_test.artifact_verifier_id'),
  'generated verifier registration is idempotent for the same digest'
);
select extensions.throws_ok(
  $$select private.register_generated_assignment_verifier(
    current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
    current_setting('ainigma_builder_test.artifact_lease_token')::uuid,
    'answer',
    'different-answer',
    current_setting('ainigma_builder_test.pepper_key_id')::uuid
  )$$,
  'PT409',
  'generated_verifier_conflict',
  'a generated subpart cannot be rebound to a different answer'
);
select pg_temp.test_reset_authentication();

select extensions.ok(
  not exists (
    select 1
    from information_schema.columns
    where table_schema = 'private'
      and table_name in ('assignment_verifiers', 'assignment_generation_artifacts')
      and column_name in ('expected_answer', 'submitted_answer', 'normalized_answer')
  ),
  'builder provenance and verifier tables contain no raw answer columns'
);

set local role ainigma_artifact_builder;
select extensions.throws_ok(
  $$select * from private.complete_assignment_artifact_build(
    current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
    current_setting('ainigma_builder_test.artifact_lease_token')::uuid,
    'artifact://builder-artifact-one/1.2.3+build-7',
    repeat('a', 64)
  )$$,
  'PT409',
  'assignment_download_output_required',
  'an artifact generation cannot become download-ready without a download output'
);
select extensions.ok(
  private.register_assignment_generation_output(
    current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
    current_setting('ainigma_builder_test.artifact_lease_token')::uuid,
    'assignment',
    'download',
    'assignment.zip',
    'application/zip',
    private.assignment_download_object_name(
      current_setting('ainigma_builder_test.artifact_generation_id')::uuid,
      'assignment',
      repeat('d', 64)
    ),
    repeat('d', 64),
    1024
  ) is not null,
  'the builder registers immutable download metadata before readiness'
);
select extensions.is(
  (
    select operation_status || '/' || generation_status || '/' || slot
    from private.complete_assignment_artifact_build(
      current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
      current_setting('ainigma_builder_test.artifact_lease_token')::uuid,
      'artifact://builder-artifact-one/1.2.3+build-7',
      repeat('a', 64)
    )
  ),
  'completed/ready/current',
  'artifact completion commits provenance and promotes a ready current generation'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select status::text
    from private.assignment_generation_operations
    where operation_id = current_setting('ainigma_builder_test.artifact_operation_id')::uuid
  ),
  'completed',
  'artifact completion records the durable operation outcome'
);
select extensions.ok(
  exists (
    select 1
    from private.assignment_generations as generation
    where generation.generation_id = current_setting('ainigma_builder_test.artifact_generation_id')::uuid
      and generation.status = 'ready'
      and generation.slot = 'current'
  )
    and exists (
      select 1
      from private.assignment_generation_artifacts as artifact
      where artifact.generation_id = current_setting('ainigma_builder_test.artifact_generation_id')::uuid
        and artifact.operation_id = current_setting('ainigma_builder_test.artifact_operation_id')::uuid
        and artifact.artifact_digest = repeat('a', 64)
    ),
  'the promoted generation retains exact artifact provenance'
);
select extensions.is(
  (
    select count(*)::text || '/' || min(activity.event_kind::text)
    from private.learner_activity_events as activity
    where activity.generation_id = current_setting('ainigma_builder_test.artifact_generation_id')::uuid
  ),
  '1/artifact_ready',
  'artifact promotion records one durable learner activity event'
);
set local role ainigma_artifact_builder;
select extensions.is(
  (
    select operation_status || '/' || generation_status || '/' || slot
    from private.complete_assignment_artifact_build(
      current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
      current_setting('ainigma_builder_test.artifact_lease_token')::uuid,
      'artifact://builder-artifact-one/1.2.3+build-7',
      repeat('a', 64)
    )
  ),
  'completed/ready/current',
  'a matching completion retry returns the recorded artifact outcome'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select count(*)::integer
    from private.learner_activity_events as activity
    where activity.generation_id = current_setting('ainigma_builder_test.artifact_generation_id')::uuid
  ),
  1,
  'an idempotent completion retry does not duplicate learner activity'
);
set local role ainigma_artifact_builder;
select extensions.throws_ok(
  $$select * from private.complete_assignment_artifact_build(
    current_setting('ainigma_builder_test.artifact_operation_id')::uuid,
    current_setting('ainigma_builder_test.artifact_lease_token')::uuid,
    'artifact://builder-artifact-one/other',
    repeat('b', 64)
  )$$,
  'PT409',
  'artifact_completion_conflict',
  'a completed operation cannot be replayed with different provenance'
);
select pg_temp.test_reset_authentication();

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (select generation_id from public.request_assignment_generation(
    current_setting('ainigma_builder_test.artifact_assignment_id')::uuid,
    '1.2.3+build-7', 'learner-cannot-regenerate'
  )),
  current_setting('ainigma_builder_test.artifact_generation_id')::uuid,
  'a fresh learner key reuses the ready artifact generation'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (select count(*)::integer from private.assignment_generations
   where assignment_id = current_setting('ainigma_builder_test.artifact_assignment_id')::uuid),
  1,
  'reusing ready artifacts does not create a candidate or enqueue a build'
);
select extensions.is(
  (select cardinality(recent_requests) from private.assignment_request_limits
   where profile_id = (select profile_id from private.assignment_generations
     where generation_id = current_setting('ainigma_builder_test.artifact_generation_id')::uuid)
   and scope_key = 'generation'),
  1,
  'reusing ready artifacts does not consume generation quota'
);
select set_config(
  'ainigma_builder_test.failed_generation_id',
  pg_temp.seed_artifact_replacement('builder-artifact-generation-2')::text,
  true
);
select pg_temp.test_reset_authentication();
select set_config(
  'ainigma_builder_test.failed_operation_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_builder_test.failed_generation_id')::uuid
      and operation_kind = 'build_assignment_artifact'
  ),
  true
);
set local role ainigma_artifact_builder;
select set_config(
  'ainigma_builder_test.failed_lease_token',
  (
    select lease_token::text
    from private.claim_assignment_artifact_build(
      current_setting('ainigma_builder_test.failed_operation_id')::uuid,
      '70000000-0000-0000-0000-000000000001'::uuid,
      300
    )
  ),
  true
);
select extensions.throws_ok(
  $$select private.register_generated_assignment_verifier(
    current_setting('ainigma_builder_test.failed_operation_id')::uuid,
    current_setting('ainigma_builder_test.failed_lease_token')::uuid,
    'answer', ' generated-answer ',
    current_setting('ainigma_builder_test.pepper_key_id')::uuid
  )$$,
  'PT409', 'generated_answer_reused',
  'a replacement cannot reuse a normalized flag from an earlier generation'
);
select pg_temp.test_reset_authentication();
select set_config('ainigma_builder_test.rotated_pepper_key_id',
  private.register_assignment_verifier_pepper(
    vault.create_secret('rotated-builder-test-pepper', null, 'Test pepper rotation', null)
  )::text, true);
set local role ainigma_artifact_builder;
select extensions.throws_ok(
  $$select private.register_generated_assignment_verifier(
    current_setting('ainigma_builder_test.failed_operation_id')::uuid,
    current_setting('ainigma_builder_test.failed_lease_token')::uuid,
    'answer', 'generated-answer',
    current_setting('ainigma_builder_test.rotated_pepper_key_id')::uuid
  )$$,
  'PT409', 'generated_answer_reused',
  'pepper rotation cannot permit an old flag in a replacement generation'
);
select extensions.ok(
  private.register_generated_assignment_verifier(
    current_setting('ainigma_builder_test.failed_operation_id')::uuid,
    current_setting('ainigma_builder_test.failed_lease_token')::uuid,
    'indicator', '/OpenAction',
    current_setting('ainigma_builder_test.rotated_pepper_key_id')::uuid
  ) is not null,
  'a reusable indicator can repeat across generations and pepper rotation'
);
select extensions.throws_ok(
  $$select private.register_generated_assignment_verifier(
    current_setting('ainigma_builder_test.failed_operation_id')::uuid,
    current_setting('ainigma_builder_test.failed_lease_token')::uuid,
    'indicator', '/JavaScript',
    current_setting('ainigma_builder_test.rotated_pepper_key_id')::uuid
  )$$,
  'PT409', 'generated_verifier_conflict',
  'reusable indicators still cannot change within one generation'
);
select extensions.is(
  (
    select operation_status || '/' || generation_status
    from private.fail_assignment_artifact_build(
      current_setting('ainigma_builder_test.failed_operation_id')::uuid,
      current_setting('ainigma_builder_test.failed_lease_token')::uuid,
      'builder timeout'
    )
  ),
  'failed/failed',
  'builder failure fences the pending candidate without changing the current generation'
);
select pg_temp.test_reset_authentication();
select extensions.ok(
  exists (
    select 1
    from private.assignment_generations as generation
    where generation.generation_id = current_setting('ainigma_builder_test.failed_generation_id')::uuid
      and generation.status = 'failed'
      and generation.slot is null
  )
    and exists (
      select 1
      from private.assignment_generations as generation
      where generation.profile_id = (
          select link.profile_id
          from private.auth_user_links as link
          where link.auth_user_id = pg_temp.test_auth_user_id('memberCourseA')
        )
        and generation.assignment_id = current_setting('ainigma_builder_test.artifact_assignment_id')::uuid
        and generation.status = 'ready'
        and generation.slot = 'current'
    ),
  'a failed replacement preserves the previously promoted generation'
);
set local role ainigma_artifact_builder;
select extensions.is(
  (
    select operation_status || '/' || generation_status
    from private.fail_assignment_artifact_build(
      current_setting('ainigma_builder_test.failed_operation_id')::uuid,
      current_setting('ainigma_builder_test.failed_lease_token')::uuid,
      'builder timeout'
    )
  ),
  'failed/failed',
  'a matching failure retry is idempotent'
);
select pg_temp.test_reset_authentication();

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select set_config(
  'ainigma_builder_test.instance_generation_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_builder_test.instance_assignment_id')::uuid,
      '1.2.3',
      'builder-instance-generation-1'
    )
  ),
  true
);
select pg_temp.test_reset_authentication();
select set_config(
  'ainigma_builder_test.instance_operation_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_builder_test.instance_generation_id')::uuid
      and operation_kind = 'build_assignment_artifact'
  ),
  true
);
select extensions.is(
  (
    select status::text
    from private.assignment_generation_operations
    where operation_id = current_setting('ainigma_builder_test.instance_operation_id')::uuid
  ),
  'queued',
  'instance generation requests use the same queued builder operation'
);
set local role ainigma_artifact_builder;
select set_config(
  'ainigma_builder_test.instance_lease_token',
  (
    select lease_token::text
    from private.claim_assignment_artifact_build(
      current_setting('ainigma_builder_test.instance_operation_id')::uuid,
      '70000000-0000-0000-0000-000000000001'::uuid,
      300
    )
  ),
  true
);
select extensions.ok(
  (
    select private.register_generated_assignment_verifier(
      current_setting('ainigma_builder_test.instance_operation_id')::uuid,
      current_setting('ainigma_builder_test.instance_lease_token')::uuid,
      'answer',
      'vm-answer',
      current_setting('ainigma_builder_test.pepper_key_id')::uuid
    ) is not null
  ),
  'the builder can register instance-generation verifier material through the same fenced API'
);
select extensions.is(
  (
    select operation_status || '/' || generation_status || '/' || slot
    from private.complete_assignment_artifact_build(
      current_setting('ainigma_builder_test.instance_operation_id')::uuid,
      current_setting('ainigma_builder_test.instance_lease_token')::uuid,
      'sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
      repeat('c', 64)
    )
  ),
  'completed/pending/pending',
  'builder completion accepts an instance-only generation but does not make it ready'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select status::text
    from private.assignment_generation_operations
    where operation_id = current_setting('ainigma_builder_test.instance_operation_id')::uuid
  ),
  'completed',
  'the instance builder operation is complete before provisioning starts'
);
select extensions.is(
  (
    select status::text
    from private.assignment_generation_operations
    where generation_id = current_setting('ainigma_builder_test.instance_generation_id')::uuid
      and operation_kind = 'provision_instance'
  ),
  'queued',
  'build completion enqueues exactly one derived instance provisioning operation'
);
select extensions.ok(
  exists (
    select 1
    from pgmq.q_provision_instance as message
    where message.message ->> 'generation_id' = current_setting('ainigma_builder_test.instance_generation_id')
      and message.message ->> 'operation' = 'provision_instance'
      and message.message ->> 'backend' = 'instance'
  ),
  'instance provisioning receives a derived queue envelope only after artifact commit'
);
select extensions.ok(
  exists (
    select 1
    from private.assignment_generations as generation
    where generation.generation_id = current_setting('ainigma_builder_test.instance_generation_id')::uuid
      and generation.status = 'pending'
      and generation.slot = 'pending'
  ),
  'the instance candidate remains pending for the later instance-worker readiness transaction'
);

select set_config('ainigma_builder_test.replacement_generation_id',
  pg_temp.seed_artifact_replacement('builder-artifact-generation-3')::text, true
);
select pg_temp.test_reset_authentication();
select set_config('ainigma_builder_test.replacement_operation_id', operation_id::text, true)
from private.assignment_generation_operations
where generation_id = current_setting('ainigma_builder_test.replacement_generation_id')::uuid
  and operation_kind = 'build_assignment_artifact';
set local role ainigma_artifact_builder;
select set_config('ainigma_builder_test.replacement_token', lease_token::text, true)
from private.claim_assignment_artifact_build(
  current_setting('ainigma_builder_test.replacement_operation_id')::uuid,
  '70000000-0000-0000-0000-000000000001', 300
);
select private.register_generated_assignment_verifier(
  current_setting('ainigma_builder_test.replacement_operation_id')::uuid,
  current_setting('ainigma_builder_test.replacement_token')::uuid,
  'answer', 'new-generation-answer',
  current_setting('ainigma_builder_test.rotated_pepper_key_id')::uuid
);
select private.register_generated_assignment_verifier(
  current_setting('ainigma_builder_test.replacement_operation_id')::uuid,
  current_setting('ainigma_builder_test.replacement_token')::uuid,
  'indicator', '/OpenAction',
  current_setting('ainigma_builder_test.rotated_pepper_key_id')::uuid
);
select private.register_assignment_generation_output(
  current_setting('ainigma_builder_test.replacement_operation_id')::uuid,
  current_setting('ainigma_builder_test.replacement_token')::uuid,
  'assignment', 'download', 'assignment.zip', 'application/zip',
  private.assignment_download_object_name(
    current_setting('ainigma_builder_test.replacement_generation_id')::uuid,
    'assignment', repeat('e', 64)
  ), repeat('e', 64), 2048
);
select * from private.complete_assignment_artifact_build(
  current_setting('ainigma_builder_test.replacement_operation_id')::uuid,
  current_setting('ainigma_builder_test.replacement_token')::uuid,
  'artifact://replacement', repeat('f', 64)
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (select verdict from public.submit_assignment_answer(
    current_setting('ainigma_builder_test.artifact_assignment_id')::uuid,
    'generated-answer', 'old-flag-after-promotion', 'answer'
  )), 'incorrect', 'a superseded generation flag cannot pass new evaluation'
);
select extensions.is(
  (select verdict from public.submit_assignment_answer(
    current_setting('ainigma_builder_test.artifact_assignment_id')::uuid,
    'new-generation-answer', 'new-flag-after-promotion', 'answer'
  )), 'correct', 'only the successfully promoted generation flag passes'
);
select * from extensions.finish();
rollback;
