begin;
\ir fixtures/toolkit.sql

select extensions.plan(53);

-- Worker identities this suite registers, generated so none is hard-coded.
select t.remember(name, pg_catalog.gen_random_uuid()::text)
from unnest(array[
  'builder_host', 'builder_process', 'stale_process'
]) as name;

-- Builder replacement invariants are independent of participant permissions.
-- Seed operator-created candidates directly; this is not a participant API.
create function pg_temp.seed_artifact_replacement(p_key text)
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  insert into private.assignment_generations (
    profile_id,
    assignment_id,
    offering_id,
    track_release_id,
    assignment_definition_id,
    assignment_version_id,
    backend,
    slot,
    status,
    request_idempotency_key
  )
  select profile_id,
    assignment_id,
    offering_id,
    track_release_id,
    assignment_definition_id,
    assignment_version_id,
    backend,
    'pending',
    'pending',
    p_key
  from private.assignment_generations
  where generation_id = t.id('artifact_generation_id')
  returning generation_id into v_id;
  perform private.enqueue_assignment_generation_operation(v_id);
  return v_id;
end
$$;

select t.is('ainigma_function_owner',
  $$select private.assignment_version_compatible('1.2.4', '1.2.4')
    and private.assignment_version_compatible('1.0.0', '1.10.0')
    and private.assignment_version_compatible('1.9.9', '1.10.0')
    and not private.assignment_version_compatible('1.10.1', '1.10.0')
    and private.assignment_version_compatible('2.0.0', '2.1.0')
    and not private.assignment_version_compatible('1.0.0', '2.0.0')
    and not private.assignment_version_compatible('2.0.0', '1.9.9')$$,
  true, 'a declared build serves its own major up to its version, compared numerically');
select t.is('ainigma_function_owner',
  $$select private.valid_assignment_semver('1.2.3')
    and not private.valid_assignment_semver('1.2.3+build-7')
    and not private.valid_assignment_semver('1.2.3-rc.1')
    and not private.valid_assignment_semver('01.2.3')$$,
  true, 'assignment versions are plain MAJOR.MINOR.PATCH');

select t.remember('vault_secret_id',
  vault.create_secret(
    'builder-test-pepper',
    'ainigma-builder-test',
    'temporary test secret',
    null
  )::text);
select t.remember('pepper_key_id',
  t.value('ainigma_maintenance', $$select private.register_assignment_verifier_pepper(t.id('vault_secret_id'))::text$$));
select t.remember('artifact_definition_id', result ->> 'definition_id'),
  t.remember('artifact_version_id', result ->> 'version_id')
from t.rows(
  'ainigma_publisher',
  $$select * from t.register_assignment_fixture('builder-artifact-one')$$
) as result;
select t.remember('artifact_subpart_id',
  t.value('ainigma_publisher', $$select t.register_subpart_fixture('builder-artifact-one', 'answer', t.id('artifact_version_id'))::text$$));
select t.remember('indicator_subpart_id',
  t.value('ainigma_publisher', $$select t.register_subpart_fixture('builder-artifact-one', 'indicator', t.id('artifact_version_id'))::text$$));
select t.is('ainigma_publisher',
  $$select t.ref('artifact_definition_id') <> ''
  and t.ref('artifact_version_id') <> ''
  and t.ref('artifact_subpart_id') <> ''$$,
  true, 'publisher creates the generated-verifier artifact fixture');
select extensions.ok(
  (select allow_generated_answer_reuse
   from private.assignment_version_subparts
   where id = t.id('indicator_subpart_id'))
  and not (select allow_generated_answer_reuse
           from private.assignment_version_subparts
           where id = t.id('artifact_subpart_id')),
  'only the explicitly marked indicator permits answer reuse');

select t.remember('instance_definition_id', result ->> 'definition_id'),
  t.remember('instance_version_id', result ->> 'version_id')
from t.rows(
  'ainigma_publisher',
  $$select * from t.register_assignment_fixture('builder-instance-one')$$
) as result;
select t.remember('instance_subpart_id',
  t.value('ainigma_publisher', $$select t.register_subpart_fixture('builder-instance-one', 'answer', t.id('instance_version_id'))::text$$));
select t.is('ainigma_publisher',
  $$select t.ref('instance_definition_id') <> ''
  and t.ref('instance_version_id') <> ''
  and t.ref('instance_subpart_id') <> ''$$,
  true, 'publisher creates the instance artifact prerequisite fixture');

select t.is('ainigma_publisher',
  $$select private.publish_track_release_assignments(
    t.release_id('a'),
    (t.fixture_manifests(array['builder-artifact-one', 'builder-instance-one'])).release
  )$$,
  2, 'publisher maps both builder fixtures to the immutable release');
select t.is('ainigma_publisher',
  $$select private.publish_offering_assignments(
    t.offering('a'),
    (t.fixture_manifests(array['builder-artifact-one', 'builder-instance-one'])).offering
  )$$,
  2, 'publisher creates both offering-specific generation identities');

select t.remember('artifact_assignment_id', t.assignment_id('builder-artifact-one')::text);
select t.remember('instance_assignment_id', t.assignment_id('builder-instance-one')::text);
select t.remember('artifact_generation_id',
  t.value('memberCourseA', $$select generation_id::text
  from public.request_assignment_generation(
    t.id('artifact_assignment_id'), '1.2.4', 'builder-artifact-generation-1'
  )$$));
select t.is('memberCourseA',
  $$select pending_status
  from public.get_my_assignment_generation(t.id('artifact_assignment_id'))$$,
  'pending', 'artifact generation starts as a pending candidate');

select t.remember('artifact_operation_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = t.id('artifact_generation_id')
      and operation_kind = 'build_assignment_artifact'
  ));
select extensions.is(
  (
    select status::text || '/' || operation_kind::text
    from private.assignment_generation_operations
    where operation_id = t.id('artifact_operation_id')
  ),
  'queued/build_assignment_artifact', 'the generation request creates one queued builder operation');
select extensions.ok(
  exists (
    select 1
    from pgmq.q_build_assignment_artifact as message
    where message.message ->> 'operation_id' = t.ref('artifact_operation_id')
      and message.message ->> 'generation_id' = t.ref('artifact_generation_id')
      and message.message ->> 'assignment_version' = '1.2.4'
      and message.message ->> 'backend' = 'artifact'
  ),
  'the builder queue envelope contains only derived operation identity and contract metadata');
select t.denied('ainigma_artifact_builder',
  $$select * from private.claim_assignment_artifact_build(
    t.id('artifact_operation_id'), t.id('builder_process'), 300
  )$$,
  'PT404', 'worker_host_not_registered', 'an unregistered session-bound worker cannot claim work');

-- The psql test harness cannot change session_user to a disposable LOGIN role
-- inside one connection. First verify that the operator registration RPC still
-- rejects the privileged bootstrap login, then install a synthetic host row for
-- this transaction. The builder RPCs still resolve it from session_user, and the
-- surrounding rollback removes the fixture.

select t.denied('ainigma_maintenance',
  $$select private.register_worker_host(
    t.id('builder_host'), 'postgres', 'artifact_builder', 'test-artifact-builder'
  )$$,
  'PT400', 'worker_login_role_not_eligible',
  'worker registration rejects the privileged bootstrap login');
select t.act('ainigma_function_owner',
  $$insert into private.worker_hosts (worker_host_id, database_login_role, worker_kind, host_label)
  values (t.id('builder_host'), 'postgres', 'artifact_builder', 'test-artifact-builder')$$);
select t.is('ainigma_function_owner',
  $$select worker_host_id::text
  from private.worker_hosts
  where worker_host_id = t.id('builder_host')$$,
  t.id('builder_host'), 'the test binds the current session identity to a builder host fixture');
select t.act('ainigma_function_owner',
  $$select private.register_worker_assignment_support(
    t.id('builder_host'), 'artifact',
    array['artifact:build']::private.assignment_capability[], '{"os":"linux"}'::jsonb
  )$$);
select t.act('ainigma_function_owner',
  $$select private.register_worker_assignment_support(
    t.id('builder_host'), 'instance',
    array['artifact:build']::private.assignment_capability[], '{"os":"linux"}'::jsonb
  )$$);
select t.is('ainigma_function_owner',
  $$select count(*)::integer
  from private.worker_assignment_support
  where worker_host_id = t.id('builder_host')$$,
  2, 'the builder host advertises separate artifact and instance backend compatibility');
select t.is('ainigma_artifact_builder',
  $$select private.start_worker_process(t.id('builder_process'))::text$$, t.id('builder_host'),
  'the registered builder starts a fenced process generation');
select t.denied('ainigma_artifact_builder',
  $$select * from private.claim_assignment_artifact_build(
    t.id('artifact_operation_id'), t.id('stale_process'), 300
  )$$,
  'PT409', 'worker_process_fenced', 'a stale process generation cannot claim a queued operation');
select t.remember('artifact_lease_token',
  t.value('ainigma_artifact_builder', $$select lease_token::text
  from private.claim_assignment_artifact_build(
    t.id('artifact_operation_id'), t.id('builder_process'), 300
  )$$));
select extensions.ok(t.ref('artifact_lease_token') <> '',
  'a compatible active builder claims the operation with a lease token');
select extensions.is(
  (
    select attempt_count::integer
    from private.assignment_generation_operations
    where operation_id = t.id('artifact_operation_id')
  ),
  1, 'the first builder claim records one attempt');
select t.is('ainigma_artifact_builder',
  $$select lease_token::text
  from private.claim_assignment_artifact_build(
    t.id('artifact_operation_id'), t.id('builder_process'), 300
  )$$,
  t.ref('artifact_lease_token'), 'a duplicate claim by the same live process is idempotent');
select t.is('ainigma_artifact_builder',
  $$select private.renew_assignment_artifact_build(
    t.id('artifact_operation_id'), t.id('artifact_lease_token'), 300
  ) > clock_timestamp()$$,
  true, 'the owning builder can renew its unexpired lease');
select t.denied('ainigma_artifact_builder',
  $$select private.renew_assignment_artifact_build(
    t.id('artifact_operation_id'), t.id('stale_process'), 300
  )$$,
  'PT409', 'assignment_operation_lease_conflict', 'a wrong lease token cannot renew builder work');
select t.remember('artifact_verifier_id',
  t.value('ainigma_artifact_builder', $$select private.register_generated_assignment_verifier(
    t.id('artifact_operation_id'), t.id('artifact_lease_token'), 'answer', '  generated-answer  ',
    t.id('pepper_key_id')
  )::text$$));
select t.act('ainigma_artifact_builder',
  $$select private.register_generated_assignment_verifier(
    t.id('artifact_operation_id'), t.id('artifact_lease_token'), 'indicator', '/OpenAction',
    t.id('pepper_key_id')
  )$$);
select extensions.ok(
  exists (
    select 1
    from private.assignment_verifiers as verifier
    where verifier.verifier_id = t.id('artifact_verifier_id')
      and verifier.verifier_kind = 'generated'
      and verifier.generation_id = t.id('artifact_generation_id')
      and octet_length(verifier.expected_digest) = 32
  ),
  'generated verifier registration stores an exact scoped digest and no answer payload');
select t.is('ainigma_artifact_builder',
  $$select private.register_generated_assignment_verifier(
    t.id('artifact_operation_id'), t.id('artifact_lease_token'), 'answer', 'generated-answer',
    t.id('pepper_key_id')
  )::text$$,
  t.ref('artifact_verifier_id'), 'generated verifier registration is idempotent for the same digest');
select t.denied('ainigma_artifact_builder',
  $$select private.register_generated_assignment_verifier(
    t.id('artifact_operation_id'), t.id('artifact_lease_token'), 'answer', 'different-answer',
    t.id('pepper_key_id')
  )$$,
  'PT409', 'generated_verifier_conflict',
  'a generated subpart cannot be rebound to a different answer');

select extensions.ok(
  not exists (
    select 1
    from information_schema.columns
    where table_schema = 'private'
      and table_name in ('assignment_verifiers', 'assignment_generation_artifacts')
      and column_name in ('expected_answer', 'submitted_answer', 'normalized_answer')
  ),
  'builder provenance and verifier tables contain no raw answer columns');
select t.denied('ainigma_artifact_builder',
  $$select * from private.complete_assignment_artifact_build(
    t.id('artifact_operation_id'), t.id('artifact_lease_token'),
    'artifact://builder-artifact-one/1.2.4', repeat('a', 64)
  )$$,
  'PT409', 'assignment_download_output_required',
  'an artifact generation cannot become download-ready without a download output');
select t.is('ainigma_artifact_builder',
  $$select private.register_assignment_generation_output(
    t.id('artifact_operation_id'),
    t.id('artifact_lease_token'),
    'assignment',
    'download',
    'assignment.zip',
    'application/zip',
    private.assignment_download_object_name(
      t.id('artifact_generation_id'), 'assignment', repeat('d', 64)
    ),
    repeat('d', 64),
    1024
  ) is not null$$,
  true, 'the builder registers immutable download metadata before readiness');
select t.is('ainigma_artifact_builder',
  $$select operation_status || '/' || generation_status || '/' || slot
  from private.complete_assignment_artifact_build(
    t.id('artifact_operation_id'), t.id('artifact_lease_token'),
    'artifact://builder-artifact-one/1.2.4', repeat('a', 64)
  )$$,
  'completed/ready/current',
  'artifact completion commits provenance and promotes a ready current generation');
select extensions.is(
  (
    select status::text
    from private.assignment_generation_operations
    where operation_id = t.id('artifact_operation_id')
  ),
  'completed', 'artifact completion records the durable operation outcome');
select extensions.ok(
  exists (
    select 1
    from private.assignment_generations as generation
    where generation.generation_id = t.id('artifact_generation_id')
      and generation.status = 'ready'
      and generation.slot = 'current'
  )
    and exists (
      select 1
      from private.assignment_generation_artifacts as artifact
      where artifact.generation_id = t.id('artifact_generation_id')
        and artifact.operation_id = t.id('artifact_operation_id')
        and artifact.artifact_digest = repeat('a', 64)
    ),
  'the promoted generation retains exact artifact provenance');
select extensions.is(
  (
    select count(*)::text || '/' || min(activity.event_kind::text)
    from private.participant_activity_events as activity
    where activity.generation_id = t.id('artifact_generation_id')
  ),
  '1/artifact_ready', 'artifact promotion records one durable participant activity event');
select t.is('ainigma_artifact_builder',
  $$select operation_status || '/' || generation_status || '/' || slot
  from private.complete_assignment_artifact_build(
    t.id('artifact_operation_id'), t.id('artifact_lease_token'),
    'artifact://builder-artifact-one/1.2.4', repeat('a', 64)
  )$$,
  'completed/ready/current', 'a matching completion retry returns the recorded artifact outcome');
select t.row_count('private.participant_activity_events',
  jsonb_build_object('generation_id', t.id('artifact_generation_id')), 1,
  'an idempotent completion retry does not duplicate participant activity');
select t.denied('ainigma_artifact_builder',
  $$select * from private.complete_assignment_artifact_build(
    t.id('artifact_operation_id'), t.id('artifact_lease_token'),
    'artifact://builder-artifact-one/other', repeat('b', 64)
  )$$,
  'PT409', 'artifact_completion_conflict',
  'a completed operation cannot be replayed with different provenance');
select t.is('memberCourseA',
  $$select generation_id from public.request_assignment_generation(
    t.id('artifact_assignment_id'), '1.2.4', 'participant-cannot-regenerate'
  )$$,
  t.id('artifact_generation_id'), 'a fresh participant key reuses the ready artifact generation');
select t.row_count('private.assignment_generations',
  jsonb_build_object('assignment_id', t.id('artifact_assignment_id')), 1,
  'reusing ready artifacts does not create a candidate or enqueue a build');
select extensions.is(
  (select cardinality(recent_requests) from private.assignment_request_limits
  where profile_id = (select profile_id from private.assignment_generations
    where generation_id = t.id('artifact_generation_id'))
  and scope_key = 'generation'),
  1, 'reusing ready artifacts does not consume generation quota');
select t.remember('failed_generation_id',
  pg_temp.seed_artifact_replacement('builder-artifact-generation-2')::text);
select t.remember('failed_operation_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = t.id('failed_generation_id')
      and operation_kind = 'build_assignment_artifact'
  ));
select t.remember('failed_lease_token',
  t.value('ainigma_artifact_builder', $$select lease_token::text
  from private.claim_assignment_artifact_build(
    t.id('failed_operation_id'), t.id('builder_process'), 300
  )$$));
select t.denied('ainigma_artifact_builder',
  $$select private.register_generated_assignment_verifier(
    t.id('failed_operation_id'), t.id('failed_lease_token'), 'answer', ' generated-answer ',
    t.id('pepper_key_id')
  )$$,
  'PT409', 'generated_answer_reused',
  'a replacement cannot reuse a normalized flag from an earlier generation');
select t.remember('rotated_pepper_key_id',
  private.register_assignment_verifier_pepper(
    vault.create_secret('rotated-builder-test-pepper', null, 'Test pepper rotation', null)
  )::text);
select t.denied('ainigma_artifact_builder',
  $$select private.register_generated_assignment_verifier(
    t.id('failed_operation_id'), t.id('failed_lease_token'), 'answer', 'generated-answer',
    t.id('rotated_pepper_key_id')
  )$$,
  'PT409', 'generated_answer_reused',
  'pepper rotation cannot permit an old flag in a replacement generation');
select t.is('ainigma_artifact_builder',
  $$select private.register_generated_assignment_verifier(
    t.id('failed_operation_id'), t.id('failed_lease_token'), 'indicator', '/OpenAction',
    t.id('rotated_pepper_key_id')
  ) is not null$$,
  true, 'a reusable indicator can repeat across generations and pepper rotation');
select t.denied('ainigma_artifact_builder',
  $$select private.register_generated_assignment_verifier(
    t.id('failed_operation_id'), t.id('failed_lease_token'), 'indicator', '/JavaScript',
    t.id('rotated_pepper_key_id')
  )$$,
  'PT409', 'generated_verifier_conflict',
  'reusable indicators still cannot change within one generation');
select t.is('ainigma_artifact_builder',
  $$select operation_status || '/' || generation_status
  from private.fail_assignment_artifact_build(
    t.id('failed_operation_id'), t.id('failed_lease_token'), 'builder timeout'
  )$$,
  'failed/failed',
  'builder failure fences the pending candidate without changing the current generation');
select extensions.ok(
  exists (
    select 1
    from private.assignment_generations as generation
    where generation.generation_id = t.id('failed_generation_id')
      and generation.status = 'failed'
      and generation.slot is null
  )
    and exists (
      select 1
      from private.assignment_generations as generation
      where generation.profile_id = t.profile('memberCourseA')
        and generation.assignment_id = t.id('artifact_assignment_id')
        and generation.status = 'ready'
        and generation.slot = 'current'
    ),
  'a failed replacement preserves the previously promoted generation');
select t.is('ainigma_artifact_builder',
  $$select operation_status || '/' || generation_status
  from private.fail_assignment_artifact_build(
    t.id('failed_operation_id'), t.id('failed_lease_token'), 'builder timeout'
  )$$,
  'failed/failed', 'a matching failure retry is idempotent');
select t.remember('instance_generation_id',
  t.value('memberCourseA', $$select generation_id::text
  from public.request_assignment_generation(
    t.id('instance_assignment_id'), '1.2.3', 'builder-instance-generation-1'
  )$$));
select t.remember('instance_operation_id',
  (
    select operation_id::text
    from private.assignment_generation_operations
    where generation_id = t.id('instance_generation_id')
      and operation_kind = 'build_assignment_artifact'
  ));
select extensions.is(
  (
    select status::text
    from private.assignment_generation_operations
    where operation_id = t.id('instance_operation_id')
  ),
  'queued', 'instance generation requests use the same queued builder operation');
select t.remember('instance_lease_token',
  t.value('ainigma_artifact_builder', $$select lease_token::text
  from private.claim_assignment_artifact_build(
    t.id('instance_operation_id'), t.id('builder_process'), 300
  )$$));
select t.is('ainigma_artifact_builder',
  $$select private.register_generated_assignment_verifier(
    t.id('instance_operation_id'), t.id('instance_lease_token'), 'answer', 'vm-answer',
    t.id('pepper_key_id')
  ) is not null$$,
  true, 'the builder can register instance-generation verifier material through the same fenced API');
select t.is('ainigma_artifact_builder',
  $$select operation_status || '/' || generation_status || '/' || slot
  from private.complete_assignment_artifact_build(
    t.id('instance_operation_id'), t.id('instance_lease_token'),
    'sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc', repeat('c', 64)
  )$$,
  'completed/pending/pending',
  'builder completion accepts an instance-only generation but does not make it ready');
select extensions.is(
  (
    select status::text
    from private.assignment_generation_operations
    where operation_id = t.id('instance_operation_id')
  ),
  'completed', 'the instance builder operation is complete before provisioning starts');
select extensions.is(
  (
    select status::text
    from private.assignment_generation_operations
    where generation_id = t.id('instance_generation_id')
      and operation_kind = 'provision_instance'
  ),
  'queued', 'build completion enqueues exactly one derived instance provisioning operation');
select extensions.ok(
  exists (
    select 1
    from pgmq.q_provision_instance as message
    where message.message ->> 'generation_id' = t.ref('instance_generation_id')
      and message.message ->> 'operation' = 'provision_instance'
      and message.message ->> 'backend' = 'instance'
  ),
  'instance provisioning receives a derived queue envelope only after artifact commit');
select extensions.ok(
  exists (
    select 1
    from private.assignment_generations as generation
    where generation.generation_id = t.id('instance_generation_id')
      and generation.status = 'pending'
      and generation.slot = 'pending'
  ),
  'the instance candidate remains pending for the later instance-worker readiness transaction');

select t.remember('replacement_generation_id',
  pg_temp.seed_artifact_replacement('builder-artifact-generation-3')::text);
select t.remember('replacement_operation_id', operation_id::text)
from private.assignment_generation_operations
where generation_id = t.id('replacement_generation_id')
  and operation_kind = 'build_assignment_artifact';
select t.remember('replacement_token', result ->> 'lease_token')
from t.rows(
  'ainigma_artifact_builder',
  $$select * from private.claim_assignment_artifact_build(
    t.id('replacement_operation_id'),
    t.id('builder_process'), 300
  )$$
) as result;
select t.act('ainigma_artifact_builder',
  $$select private.register_generated_assignment_verifier(
    t.id('replacement_operation_id'), t.id('replacement_token'), 'answer', 'new-generation-answer',
    t.id('rotated_pepper_key_id')
  )$$);
select t.act('ainigma_artifact_builder',
  $$select private.register_generated_assignment_verifier(
    t.id('replacement_operation_id'), t.id('replacement_token'), 'indicator', '/OpenAction',
    t.id('rotated_pepper_key_id')
  )$$);
select t.act('ainigma_artifact_builder',
  $$select private.register_assignment_generation_output(
    t.id('replacement_operation_id'),
    t.id('replacement_token'),
    'assignment', 'download', 'assignment.zip', 'application/zip',
    private.assignment_download_object_name(
      t.id('replacement_generation_id'), 'assignment', repeat('e', 64)
    ), repeat('e', 64), 2048
  )$$);
select t.act('ainigma_artifact_builder',
  $$select * from private.complete_assignment_artifact_build(
    t.id('replacement_operation_id'), t.id('replacement_token'), 'artifact://replacement',
    repeat('f', 64)
  )$$);
select t.is('memberCourseA',
  $$select verdict from public.submit_assignment_answer(
    t.id('artifact_assignment_id'), 'generated-answer', 'old-flag-after-promotion', 'answer'
  )$$,
  'incorrect', 'a superseded generation flag cannot pass new evaluation');
select t.is('memberCourseA',
  $$select verdict from public.submit_assignment_answer(
    t.id('artifact_assignment_id'), 'new-generation-answer', 'new-flag-after-promotion', 'answer'
  )$$,
  'correct', 'only the successfully promoted generation flag passes');
select * from extensions.finish();
rollback;