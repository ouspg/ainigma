-- Artifact-builder authority is fenced by the registered database login,
-- process generation, operation lease, assignment compatibility contract, and
-- the learner-assignment generation lock. A queue message alone is never
-- sufficient authority.

create function private.claim_assignment_artifact_build(
  p_operation_id uuid,
  p_process_generation uuid,
  p_lease_seconds integer default 300
)
returns table (
  operation_id uuid,
  generation_id uuid,
  assignment_id uuid,
  assignment_version text,
  backend text,
  lease_token uuid,
  lease_expires_at timestamptz,
  process_generation uuid
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_assignment_version private.assignment_versions%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_build_claim';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact' then
    raise sqlstate 'PT403' using message = 'artifact_build_operation_required';
  end if;

  if v_operation.status not in ('queued', 'claimed') then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimable';
  end if;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  select version.*
  into v_assignment_version
  from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id
    and version.assignment_definition_id = v_generation.assignment_definition_id
    and version.assignment_key = v_generation.assignment_key;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_version_not_found';
  end if;

  if not private.worker_supports_assignment_version(v_worker_host_id, v_generation.assignment_version_id) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;

  if v_operation.status = 'claimed' then
    if v_operation.worker_host_id = v_worker_host_id
      and v_operation.process_generation = p_process_generation
      and v_operation.lease_expires_at > clock_timestamp()
    then
      return query
      select v_operation.operation_id,
             v_operation.generation_id,
             v_operation.assignment_id,
             v_assignment_version.assignment_version::text,
             v_generation.backend::text,
             v_operation.lease_token,
             v_operation.lease_expires_at,
             v_operation.process_generation;
      return;
    elsif v_operation.lease_expires_at > clock_timestamp() then
      raise sqlstate 'PT409' using message = 'assignment_operation_leased';
    end if;
  end if;

  update private.assignment_generation_operations as operation
  set status = 'claimed',
      worker_host_id = v_worker_host_id,
      process_generation = p_process_generation,
      lease_token = gen_random_uuid(),
      lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = operation.attempt_count + 1,
      claimed_at = clock_timestamp(),
      completed_at = null,
      failed_at = null,
      cancelled_at = null,
      terminal_reason = null
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.assignment_id,
         v_assignment_version.assignment_version::text,
         v_generation.backend::text,
         v_operation.lease_token,
         v_operation.lease_expires_at,
         v_operation.process_generation;
end
$function$;

create function private.renew_assignment_artifact_build(
  p_operation_id uuid,
  p_lease_token uuid,
  p_lease_seconds integer default 300
)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_lease_expires_at timestamptz;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_build_renewal';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.status <> 'claimed'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  update private.assignment_generation_operations as operation
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where operation.operation_id = v_operation.operation_id
    and operation.status = 'claimed'
    and operation.worker_host_id = v_worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_lease_token
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  return v_lease_expires_at;
end
$function$;

create function private.register_generated_assignment_verifier(
  p_operation_id uuid,
  p_lease_token uuid,
  p_subpart_key text,
  p_expected_answer text,
  p_pepper_key_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_subpart private.assignment_version_subparts%rowtype;
  v_normalized_answer text;
  v_expected_digest bytea;
  v_existing private.assignment_verifiers%rowtype;
  v_verifier_id uuid;
  v_previous private.assignment_verifiers%rowtype;
  v_previous_digest bytea;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_subpart_key is null or p_expected_answer is null or p_pepper_key_id is null
  then
    raise sqlstate 'PT400' using message = 'generated_verifier_request_required';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.status <> 'claimed'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  select subpart.*
  into v_subpart
  from private.assignment_version_subparts as subpart
  where subpart.assignment_version_id = v_generation.assignment_version_id
    and subpart.assignment_definition_id = v_generation.assignment_definition_id
    and subpart.assignment_key = v_generation.assignment_key
    and subpart.subpart_key = p_subpart_key
    and subpart.subpart_type in ('learner_answer', 'shared_answer')
    and subpart.grading_mode = 'automatic'
    and subpart.verifier_kind = 'generated';

  if not found then
    raise sqlstate 'PT404' using message = 'generated_verifier_subpart_not_found';
  end if;

  if octet_length(p_expected_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_normalized_answer := private.normalize_assignment_answer(
    v_subpart.normalizer,
    p_expected_answer
  );

  if octet_length(v_normalized_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  if not exists (
    select 1
    from private.assignment_verifier_peppers as pepper
    where pepper.pepper_key_id = p_pepper_key_id
      and pepper.status = 'active'
      and pepper.algorithm = 'hmac-sha256-v1'
  ) then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  v_expected_digest := private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  );

  if v_expected_digest is null then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  if v_expected_digest <> private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  ) then
    raise sqlstate 'PT500' using message = 'verifier_self_test_failed';
  end if;

  -- The learner-assignment lock above serializes registration and promotion.
  -- Replay-sensitive subparts compare using each historical pepper so rotation
  -- cannot permit flag reuse. Reusable indicators still keep the same-generation
  -- digest conflict check below.
  if not v_subpart.allow_generated_answer_reuse then
    for v_previous in
      select verifier.*
      from private.assignment_verifiers as verifier
      where verifier.verifier_kind = 'generated'
        and verifier.profile_id = v_generation.profile_id
        and verifier.assignment_id = v_generation.assignment_id
        and verifier.subpart_key = v_subpart.subpart_key
        and verifier.generation_id <> v_generation.generation_id
    loop
      v_previous_digest := private.assignment_hmac_digest(
        v_previous.pepper_key_id, v_normalized_answer
      );
      if v_previous_digest is null then
        raise sqlstate 'PT409' using message = 'verifier_history_unavailable';
      end if;
      if v_previous_digest = v_previous.expected_digest then
        raise sqlstate 'PT409' using message = 'generated_answer_reused';
      end if;
    end loop;
  end if;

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
  values (
    'generated',
    v_subpart.assignment_version_id,
    v_subpart.assignment_definition_id,
    v_subpart.assignment_key,
    v_subpart.id,
    v_subpart.subpart_key,
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    p_pepper_key_id,
    'hmac-sha256-v1',
    v_expected_digest
  )
  on conflict (generation_id, subpart_id) where verifier_kind = 'generated'
  do nothing
  returning verifier_id into v_verifier_id;

  if v_verifier_id is null then
    select verifier.*
    into strict v_existing
    from private.assignment_verifiers as verifier
    where verifier.verifier_kind = 'generated'
      and verifier.generation_id = v_generation.generation_id
      and verifier.profile_id = v_generation.profile_id
      and verifier.assignment_id = v_generation.assignment_id
      and verifier.course_id = v_generation.course_id
      and verifier.subpart_id = v_subpart.id;

    if v_existing.pepper_key_id <> p_pepper_key_id
      or v_existing.algorithm <> 'hmac-sha256-v1'
      or v_existing.expected_digest <> v_expected_digest
    then
      raise sqlstate 'PT409' using message = 'generated_verifier_conflict';
    end if;

    v_verifier_id := v_existing.verifier_id;
  end if;

  return v_verifier_id;
end
$function$;

create function private.complete_assignment_artifact_build(
  p_operation_id uuid,
  p_lease_token uuid,
  p_artifact_ref text,
  p_artifact_digest text
)
returns table (
  operation_id uuid,
  generation_id uuid,
  operation_status text,
  generation_status text,
  slot text,
  artifact_digest text
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_artifact private.assignment_generation_artifacts%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_artifact_ref is null or p_artifact_digest is null
  then
    raise sqlstate 'PT400' using message = 'artifact_completion_request_required';
  end if;

  if p_artifact_ref <> btrim(p_artifact_ref)
    or char_length(p_artifact_ref) not between 1 and 2048
    or p_artifact_ref ~ '[[:cntrl:]]'
    or not private.valid_sha256_hex(p_artifact_digest)
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_provenance';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.status = 'completed' then
    select artifact.*
    into v_artifact
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_operation.generation_id
      and artifact.profile_id = v_operation.profile_id
      and artifact.assignment_id = v_operation.assignment_id
      and artifact.course_id = v_operation.course_id;

    if not found
      or v_artifact.artifact_ref <> p_artifact_ref
      or v_artifact.artifact_digest <> p_artifact_digest
    then
      raise sqlstate 'PT409' using message = 'artifact_completion_conflict';
    end if;

    select generation.*
    into v_generation
    from private.assignment_generations as generation
    where generation.generation_id = v_operation.generation_id
      and generation.profile_id = v_operation.profile_id
      and generation.assignment_id = v_operation.assignment_id
      and generation.course_id = v_operation.course_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text,
           v_generation.slot::text,
           v_artifact.artifact_digest;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  if not exists (
    select 1
    from private.assignment_versions as version
    join private.worker_assignment_support as support
      on support.worker_host_id = v_worker_host_id
     and support.assignment_backend = v_generation.backend
     and private.assignment_version_satisfies_range(
       version.assignment_version,
       support.assignment_version_range
     )
     and support.capabilities @> version.required_capabilities
     and support.labels @> version.required_labels
    where version.id = v_generation.assignment_version_id
      and version.assignment_definition_id = v_generation.assignment_definition_id
      and version.assignment_key = v_generation.assignment_key
  ) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;

  if exists (
    select 1
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_generation.generation_id
  ) then
    raise sqlstate 'PT409' using message = 'artifact_already_committed';
  end if;

  if exists (
    select 1
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer')
      and subpart.grading_mode = 'automatic'
      and not exists (
        select 1
        from private.assignment_verifiers as verifier
        where verifier.assignment_version_id = subpart.assignment_version_id
          and verifier.assignment_definition_id = subpart.assignment_definition_id
          and verifier.assignment_key = subpart.assignment_key
          and verifier.subpart_id = subpart.id
          and verifier.subpart_key = subpart.subpart_key
          and (
            (
              subpart.verifier_kind = 'shared'
              and verifier.verifier_kind = 'shared'
              and verifier.generation_id is null
            )
            or (
              subpart.verifier_kind = 'generated'
              and verifier.verifier_kind = 'generated'
              and verifier.generation_id = v_generation.generation_id
              and verifier.profile_id = v_generation.profile_id
              and verifier.assignment_id = v_generation.assignment_id
              and verifier.course_id = v_generation.course_id
            )
          )
      )
  ) then
    raise sqlstate 'PT409' using message = 'assignment_verifiers_incomplete';
  end if;

  if v_generation.backend = 'artifact'
    and not exists (
      select 1
      from private.assignment_generation_outputs as output
      where output.generation_id = v_generation.generation_id
        and output.profile_id = v_generation.profile_id
        and output.assignment_id = v_generation.assignment_id
        and output.course_id = v_generation.course_id
        and output.output_kind = 'download'
    )
  then
    raise sqlstate 'PT409' using message = 'assignment_download_output_required';
  end if;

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
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    v_operation.operation_id,
    v_operation.operation_kind,
    p_artifact_ref,
    p_artifact_digest
  )
  returning * into v_artifact;

  if v_generation.backend = 'artifact' then
    update private.assignment_generations as generation
    set slot = null,
        status = 'superseded',
        superseded_at = clock_timestamp()
    where generation.profile_id = v_generation.profile_id
      and generation.assignment_id = v_generation.assignment_id
      and generation.slot = 'current';

    update private.assignment_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning generation.* into v_generation;
  end if;

  update private.assignment_generation_operations as operation
  set status = 'completed',
      completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  if v_generation.backend = 'instance' then
    perform private.enqueue_assignment_operation(
      v_generation.generation_id,
      'provision_instance'
    );
  end if;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text,
         v_generation.slot::text,
         v_artifact.artifact_digest;
end
$function$;

create function private.fail_assignment_artifact_build(
  p_operation_id uuid,
  p_lease_token uuid,
  p_reason text
)
returns table (
  operation_id uuid,
  generation_id uuid,
  operation_status text,
  generation_status text
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_reason text;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null or p_reason is null then
    raise sqlstate 'PT400' using message = 'artifact_failure_request_required';
  end if;

  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_artifact_failure_reason';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.status = 'failed' then
    select generation.*
    into v_generation
    from private.assignment_generations as generation
    where generation.generation_id = v_operation.generation_id
      and generation.profile_id = v_operation.profile_id
      and generation.assignment_id = v_operation.assignment_id
      and generation.course_id = v_operation.course_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  perform 1
  from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id
  for update;

  if not found or v_generation.slot <> 'pending' or v_generation.status <> 'pending' then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  update private.assignment_generations as generation
  set slot = null,
      status = 'failed',
      failed_at = clock_timestamp(),
      terminal_reason = v_reason
  where generation.generation_id = v_generation.generation_id;

  update private.assignment_generation_operations as operation
  set status = 'failed',
      failed_at = clock_timestamp(),
      terminal_reason = v_reason
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text;
end
$function$;

comment on function private.claim_assignment_artifact_build(uuid, uuid, integer) is
  'Claim a queued artifact build using the session-bound builder host and process lease.';
comment on function private.renew_assignment_artifact_build(uuid, uuid, integer) is
  'Renew an active artifact-build lease without accepting a caller-supplied host identity.';
comment on function private.register_generated_assignment_verifier(uuid, uuid, text, text, uuid) is
  'Store only a Vault-backed HMAC digest for one claimed generated-answer subpart.';
comment on function private.complete_assignment_artifact_build(uuid, uuid, text, text) is
  'Commit build provenance and promote only complete download-only generations; instance candidates remain pending.';
comment on function private.fail_assignment_artifact_build(uuid, uuid, text) is
  'Fence and fail one claimed artifact build while preserving any current generation.';
