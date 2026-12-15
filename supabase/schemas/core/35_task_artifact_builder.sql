-- Artifact-builder authority is fenced by the registered database login,
-- process generation, operation lease, task compatibility contract, and
-- the participant-task generation lock. A queue message alone is never
-- sufficient authority.

-- Check authorization again after locking the operation. For a managed run
-- the deadline is immutable and bounds the build, even if cleanup is delayed.
-- Ordinary teaching builds have no managed deadline.
create function private.require_artifact_build_scope(p_host_id uuid, p_generation_id uuid)
returns timestamptz language plpgsql set search_path = ''
as $function$
declare
  v_deadline timestamptz;
begin
  select m.deadline into v_deadline
  from private.task_generations g
  left join private.managed_participants m on m.profile_id = g.profile_id and m.offering_id = g.offering_id
  where g.generation_id = p_generation_id
    and private.worker_supports_task_version(p_host_id, g.task_version_id)
    and private.worker_builds_release(p_host_id, g.track_release_id);
  if not found then
    raise sqlstate 'PT409' using message = 'worker_task_compatibility_mismatch';
  end if;
  if v_deadline <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'instance_execution_window_closed';
  end if;
  return v_deadline;
end
$function$;

create function private.claim_task_artifact_build(
  p_operation_id uuid,
  p_process_generation uuid,
  p_lease_seconds integer default 300
)
returns table (
  operation_id uuid,
  generation_id uuid,
  task_id uuid,
  task_version text,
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
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_task_version private.task_versions%rowtype;
  v_deadline timestamptz;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_build_claim';
  end if;

  v_host := private.lock_worker_host('artifact_builder', p_process_generation);
  v_worker_host_id := v_host.worker_host_id;

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact' then
    raise sqlstate 'PT403' using message = 'artifact_build_operation_required';
  end if;

  if v_operation.status not in ('queued', 'claimed') then
    raise sqlstate 'PT409' using message = 'task_operation_not_claimable';
  end if;

  select state.*
  into v_state
  from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id
    and state.task_id = v_operation.task_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'task_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;

  select version.*
  into v_task_version
  from private.task_versions as version
  where version.id = v_generation.task_version_id
    and version.task_definition_id = v_generation.task_definition_id;

  if not found then
    raise sqlstate 'PT409' using message = 'task_version_not_found';
  end if;

  v_deadline := private.require_artifact_build_scope(v_worker_host_id, v_generation.generation_id);

  if v_operation.status = 'claimed' then
    if v_operation.worker_host_id = v_worker_host_id
      and v_operation.process_generation = p_process_generation
      and v_operation.lease_expires_at > clock_timestamp()
    then
      return query
      select v_operation.operation_id,
             v_operation.generation_id,
             v_operation.task_id,
             v_task_version.task_version::text,
             v_generation.backend::text,
             v_operation.lease_token,
             v_operation.lease_expires_at,
             v_operation.process_generation;
      return;
    elsif v_operation.lease_expires_at > clock_timestamp()
      and v_operation.worker_host_id is distinct from v_worker_host_id then
      raise sqlstate 'PT409' using message = 'task_operation_leased';
    end if;
  end if;

  update private.task_generation_operations as operation
  set status = 'claimed',
      worker_host_id = v_worker_host_id,
      process_generation = p_process_generation,
      lease_token = gen_random_uuid(),
      lease_expires_at = least(v_deadline, clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)),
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
         v_operation.task_id,
         v_task_version.task_version::text,
         v_generation.backend::text,
         v_operation.lease_token,
         v_operation.lease_expires_at,
         v_operation.process_generation;
end
$function$;

create function private.renew_task_artifact_build(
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
  v_host private.worker_hosts%rowtype;
  v_operation private.task_generation_operations%rowtype;
  v_lease_expires_at timestamptz;
  v_deadline timestamptz;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_build_renewal';
  end if;

  v_host := private.lock_worker_host('artifact_builder');

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact'
    or v_operation.status <> 'claimed'
    or not private.holds_worker_lease(v_host, v_operation, p_lease_token)
  then
    raise sqlstate 'PT409' using message = 'task_operation_lease_conflict';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_operation_lease_expired';
  end if;

  v_deadline := private.require_artifact_build_scope(v_host.worker_host_id, v_operation.generation_id);
  update private.task_generation_operations as operation
  set lease_expires_at = least(v_deadline, clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds))
  where operation.operation_id = v_operation.operation_id
    and operation.status = 'claimed'
    and private.holds_worker_lease(v_host, operation, p_lease_token)
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;

  if not found then
    raise sqlstate 'PT409' using message = 'task_operation_lease_conflict';
  end if;

  return v_lease_expires_at;
end
$function$;

create function private.register_generated_task_verifier(
  p_operation_id uuid,
  p_lease_token uuid,
  p_stage_key text,
  p_expected_answer text,
  p_pepper_key_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_host private.worker_hosts%rowtype;
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_stage private.task_version_stages%rowtype;
  v_normalized_answer text;
  v_expected_digest bytea;
  v_existing private.task_verifiers%rowtype;
  v_verifier_id uuid;
  v_previous private.task_verifiers%rowtype;
  v_previous_digest bytea;
  v_managed boolean;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_stage_key is null or p_expected_answer is null or p_pepper_key_id is null
  then
    raise sqlstate 'PT400' using message = 'generated_verifier_request_required';
  end if;

  v_host := private.lock_worker_host('artifact_builder');

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact'
    or v_operation.status <> 'claimed'
    or not private.holds_worker_lease(v_host, v_operation, p_lease_token)
  then
    raise sqlstate 'PT409' using message = 'task_operation_lease_conflict';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id
    and state.task_id = v_operation.task_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_state_not_found';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'task_generation_not_pending';
  end if;

  v_managed := private.require_artifact_build_scope(v_host.worker_host_id, v_generation.generation_id) is not null;

  select stage.*
  into v_stage
  from private.task_version_stages as stage
  where stage.task_version_id = v_generation.task_version_id
    and stage.task_definition_id = v_generation.task_definition_id
    and stage.stage_key = p_stage_key
    and stage.stage_type in ('generated_answer', 'shared_answer')
    and stage.scoring_mode = 'automatic'
    and stage.verifier_kind = 'generated';

  if not found then
    raise sqlstate 'PT404' using message = 'generated_verifier_stage_not_found';
  end if;

  if octet_length(p_expected_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_normalized_answer := private.normalize_task_answer(
    v_stage.normalizer,
    p_expected_answer
  );

  if octet_length(v_normalized_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  if not exists (
    select 1
    from private.task_verifier_peppers as pepper
    where pepper.pepper_key_id = p_pepper_key_id
      and pepper.status = 'active'
      and pepper.algorithm = 'hmac-sha256-v1'
  ) then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  v_expected_digest := private.task_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  );

  if v_expected_digest is null then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  if v_expected_digest <> private.task_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  ) then
    raise sqlstate 'PT500' using message = 'verifier_self_test_failed';
  end if;

  -- The participant-task lock above serializes registration and promotion.
  -- A replacement must match the first verifier for its run even on another
  -- builder or after pepper rotation. Teaching replay checks use all answers.
  if v_managed or not v_stage.allow_generated_answer_reuse then
    for v_previous in
      select verifier.*
      from private.task_verifiers as verifier
      where verifier.verifier_kind = 'generated'
        and verifier.profile_id = v_generation.profile_id
        and verifier.task_id = v_generation.task_id
        and verifier.stage_key = v_stage.stage_key
        and verifier.generation_id <> v_generation.generation_id
      order by verifier.created_at, verifier.generation_id
      limit case when v_managed then 1 end
    loop
      v_previous_digest := private.task_hmac_digest(
        v_previous.pepper_key_id, v_normalized_answer
      );
      if v_previous_digest is null then
        raise sqlstate 'PT409' using message = 'verifier_history_unavailable';
      end if;
      if private.task_digest_matches(v_previous_digest, v_previous.expected_digest) then
        if not v_managed then raise sqlstate 'PT409' using message = 'generated_answer_reused'; end if;
      elsif v_managed then
        raise sqlstate 'PT409' using message = 'managed_flag_changed';
      end if;
    end loop;
  end if;

  insert into private.task_verifiers (
    verifier_kind,
    task_version_id,
    stage_id,
    stage_key,
    generation_id,
    profile_id,
    task_id,
    offering_id,
    pepper_key_id,
    algorithm,
    expected_digest
  )
  values (
    'generated',
    v_stage.task_version_id,
    v_stage.id,
    v_stage.stage_key,
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.task_id,
    v_generation.offering_id,
    p_pepper_key_id,
    'hmac-sha256-v1',
    v_expected_digest
  )
  on conflict (generation_id, stage_id) where verifier_kind = 'generated'
  do nothing
  returning verifier_id into v_verifier_id;

  if v_verifier_id is null then
    select verifier.*
    into strict v_existing
    from private.task_verifiers as verifier
    where verifier.verifier_kind = 'generated'
      and verifier.generation_id = v_generation.generation_id
      and verifier.profile_id = v_generation.profile_id
      and verifier.task_id = v_generation.task_id
      and verifier.offering_id = v_generation.offering_id
      and verifier.stage_id = v_stage.id;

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

create function private.complete_task_artifact_build(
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
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_artifact private.task_generation_artifacts%rowtype;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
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

  v_host := private.lock_worker_host('artifact_builder');
  v_worker_host_id := v_host.worker_host_id;

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact'
    or not private.holds_worker_lease(v_host, v_operation, p_lease_token)
  then
    raise sqlstate 'PT409' using message = 'task_operation_lease_conflict';
  end if;

  if v_operation.status = 'completed' then
    select artifact.*
    into v_artifact
    from private.task_generation_artifacts as artifact
    where artifact.generation_id = v_operation.generation_id
      and artifact.profile_id = v_operation.profile_id
      and artifact.task_id = v_operation.task_id
      and artifact.offering_id = v_operation.offering_id;

    if not found
      or v_artifact.artifact_ref <> p_artifact_ref
      or v_artifact.artifact_digest <> p_artifact_digest
    then
      raise sqlstate 'PT409' using message = 'artifact_completion_conflict';
    end if;

    select generation.*
    into v_generation
    from private.task_generations as generation
    where generation.generation_id = v_operation.generation_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text,
           v_generation.slot::text,
           v_artifact.artifact_digest::text;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'task_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id
    and state.task_id = v_operation.task_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'task_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;

  if private.require_artifact_build_scope(v_worker_host_id, v_generation.generation_id) is not null then
    if p_artifact_ref is distinct from 'sha256:' || p_artifact_digest then
      raise sqlstate 'PT400' using message = 'invalid_artifact_provenance';
    end if;
    -- Serialize only managed commits of the same image. Completion retries
    -- already returned above. Teaching downloads and base layers may repeat.
    if not pg_try_advisory_xact_lock(hashtextextended('managed-image:' || p_artifact_digest, 0))
      or exists (select 1 from private.task_generation_artifacts a
        where a.artifact_digest = p_artifact_digest and a.artifact_ref = p_artifact_ref) then
      raise sqlstate 'PT409' using message = 'managed_image_reused';
    end if;
  end if;

  if exists (
    select 1
    from private.task_generation_artifacts as artifact
    where artifact.generation_id = v_generation.generation_id
  ) then
    raise sqlstate 'PT409' using message = 'artifact_already_committed';
  end if;

  if exists (
    select 1
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_type in ('generated_answer', 'shared_answer')
      and stage.scoring_mode = 'automatic'
      and not exists (
        select 1
        from private.task_verifiers as verifier
        where verifier.task_version_id = stage.task_version_id
          and verifier.stage_id = stage.id
          and verifier.stage_key = stage.stage_key
          and (
            (
              stage.verifier_kind = 'shared'
              and verifier.verifier_kind = 'shared'
              and verifier.generation_id is null
            )
            or (
              stage.verifier_kind = 'generated'
              and verifier.verifier_kind = 'generated'
              and verifier.generation_id = v_generation.generation_id
              and verifier.profile_id = v_generation.profile_id
              and verifier.task_id = v_generation.task_id
              and verifier.offering_id = v_generation.offering_id
            )
          )
      )
  ) then
    raise sqlstate 'PT409' using message = 'task_verifiers_incomplete';
  end if;

  if v_generation.backend = 'artifact'
    and not exists (
      select 1
      from private.task_generation_outputs as output
      where output.generation_id = v_generation.generation_id
        and output.profile_id = v_generation.profile_id
        and output.task_id = v_generation.task_id
        and output.offering_id = v_generation.offering_id
        and output.output_kind = 'download'
    )
  then
    raise sqlstate 'PT409' using message = 'task_download_output_required';
  end if;

  insert into private.task_generation_artifacts (
    generation_id,
    profile_id,
    task_id,
    offering_id,
    operation_id,
    operation_kind,
    artifact_ref,
    artifact_digest
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.task_id,
    v_generation.offering_id,
    v_operation.operation_id,
    v_operation.operation_kind,
    p_artifact_ref,
    p_artifact_digest
  )
  returning * into v_artifact;

  if v_generation.backend = 'artifact' then
    update private.task_generations as generation
    set slot = null,
        status = 'superseded',
        superseded_at = clock_timestamp()
    where generation.profile_id = v_generation.profile_id
      and generation.task_id = v_generation.task_id
      and generation.slot = 'current';

    update private.task_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning generation.* into v_generation;
  end if;

  update private.task_generation_operations as operation
  set status = 'completed',
      completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  if v_generation.backend = 'instance' then
    perform private.enqueue_task_operation(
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
         v_artifact.artifact_digest::text;
end
$function$;

create function private.fail_task_artifact_build(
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
  v_host private.worker_hosts%rowtype;
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_reason text;
begin
  perform private.lock_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null or p_reason is null then
    raise sqlstate 'PT400' using message = 'artifact_failure_request_required';
  end if;

  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_artifact_failure_reason';
  end if;

  v_host := private.lock_worker_host('artifact_builder');

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact'
    or not private.holds_worker_lease(v_host, v_operation, p_lease_token)
  then
    raise sqlstate 'PT409' using message = 'task_operation_lease_conflict';
  end if;

  if v_operation.status = 'failed' then
    select generation.*
    into v_generation
    from private.task_generations as generation
    where generation.generation_id = v_operation.generation_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'task_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_operation_lease_expired';
  end if;

  perform 1
  from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id
    and state.task_id = v_operation.task_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id
  for update;

  if not found or v_generation.slot <> 'pending' or v_generation.status <> 'pending' then
    raise sqlstate 'PT409' using message = 'task_generation_not_pending';
  end if;

  perform private.require_artifact_build_scope(v_host.worker_host_id, v_generation.generation_id);
  update private.task_generations as generation
  set slot = null,
      status = 'failed',
      failed_at = clock_timestamp(),
      terminal_reason = v_reason
  where generation.generation_id = v_generation.generation_id;

  update private.task_generation_operations as operation
  set status = 'failed',
      failed_at = clock_timestamp(),
      terminal_reason = v_reason
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text;
end
$function$;

comment on function private.claim_task_artifact_build(uuid, uuid, integer) is
  'Claim a queued artifact build using the session-bound builder host and process lease.';
comment on function private.renew_task_artifact_build(uuid, uuid, integer) is
  'Renew an active artifact-build lease without accepting a caller-supplied host identity.';
comment on function private.register_generated_task_verifier(uuid, uuid, text, text, uuid) is
  'Store only a Vault-backed HMAC digest for one claimed generated-answer stage.';
comment on function private.complete_task_artifact_build(uuid, uuid, text, text) is
  'Commit build provenance and promote only complete download-only generations; instance candidates remain pending.';
comment on function private.fail_task_artifact_build(uuid, uuid, text) is
  'Fence and fail one claimed artifact build while preserving any current generation.';
