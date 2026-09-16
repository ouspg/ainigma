SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.claim_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_process_generation   uuid,
  p_lease_seconds        integer DEFAULT 300
)
  RETURNS TABLE (
    control_operation_id    uuid,
    instance_id             uuid,
    generation_id           uuid,
    control_kind            text,
    instance_incarnation    uuid,
    provider_instance_ref   text,
    lease_token             uuid,
    lease_expires_at        timestamp with time zone,
    process_generation      uuid,
    successor_generation_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
  if p_control_operation_id is null or p_process_generation is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_vm_cleanup_claim';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  select control.*
  into v_control
  from private.assignment_vm_control_operations as control
  where control.control_operation_id = p_control_operation_id
    and exists (
      select 1 from private.assignment_vm_instances as instance
      where instance.instance_id = control.instance_id
        and instance.instance_incarnation = control.instance_incarnation
        and instance.worker_host_id = v_worker_host_id
    )
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'vm_control_operation_not_found';
  end if;

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  where instance.instance_id = v_control.instance_id
    and instance.instance_incarnation = v_control.instance_incarnation
    and instance.generation_id = v_control.generation_id
    and instance.profile_id = v_control.profile_id
    and instance.assignment_id = v_control.assignment_id
    and instance.course_id = v_control.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'vm_instance_not_found';
  end if;

  if v_control.status = 'completed' then
    return query
    select v_control.control_operation_id,
           v_instance.instance_id,
           v_instance.generation_id,
           v_control.control_kind::text,
           v_instance.instance_incarnation,
           v_instance.provider_instance_ref,
           v_control.lease_token,
           v_control.lease_expires_at,
           v_control.process_generation,
           v_control.successor_generation_id;
    return;
  end if;

  if v_control.status not in ('queued', 'claimed') then
    raise sqlstate 'PT409' using message = 'vm_cleanup_not_claimable';
  end if;

  if v_control.status = 'claimed'
    and v_control.worker_host_id = v_worker_host_id
    and v_control.process_generation = p_process_generation
    and v_control.lease_expires_at > clock_timestamp()
  then
    return query
    select v_control.control_operation_id,
           v_instance.instance_id,
           v_instance.generation_id,
           v_control.control_kind::text,
           v_instance.instance_incarnation,
           v_instance.provider_instance_ref,
           v_control.lease_token,
           v_control.lease_expires_at,
           v_control.process_generation,
           v_control.successor_generation_id;
    return;
  end if;

  if v_control.status = 'claimed'
    and v_control.lease_expires_at > clock_timestamp()
  then
    raise sqlstate 'PT409' using message = 'vm_cleanup_leased';
  end if;

  if v_instance.state not in ('stopping', 'unknown', 'cleanup_pending')
    or v_instance.cleanup_state <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'vm_cleanup_not_requested';
  end if;

  update private.assignment_vm_control_operations as control
  set status = 'claimed',
      worker_host_id = v_worker_host_id,
      process_generation = p_process_generation,
      lease_token = gen_random_uuid(),
      lease_expires_at = clock_timestamp()
        + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = control.attempt_count + 1,
      claimed_at = clock_timestamp(),
      completed_at = null,
      failed_at = null,
      cancelled_at = null,
      terminal_reason = null
  where control.control_operation_id = v_control.control_operation_id
  returning control.* into v_control;

  return query
  select v_control.control_operation_id,
         v_instance.instance_id,
         v_instance.generation_id,
         v_control.control_kind::text,
         v_instance.instance_incarnation,
         v_instance.provider_instance_ref,
         v_control.lease_token,
         v_control.lease_expires_at,
         v_control.process_generation,
         v_control.successor_generation_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.complete_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_lease_token          uuid,
  p_instance_id          uuid,
  p_instance_incarnation uuid
)
  RETURNS TABLE (
    control_operation_id    uuid,
    instance_id             uuid,
    generation_id           uuid,
    control_kind            text,
    control_status          text,
    instance_state          text,
    cleanup_state           text,
    successor_generation_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
  if p_control_operation_id is null or p_lease_token is null
    or p_instance_id is null or p_instance_incarnation is null
  then
    raise sqlstate 'PT400' using message = 'vm_cleanup_completion_required';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select control.*
  into v_control
  from private.assignment_vm_control_operations as control
  where control.control_operation_id = p_control_operation_id
    and exists (
      select 1 from private.assignment_vm_instances as instance
      where instance.instance_id = control.instance_id
        and instance.instance_incarnation = control.instance_incarnation
        and instance.worker_host_id = v_worker_host_id
    )
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'vm_control_operation_not_found';
  end if;

  if v_control.worker_host_id <> v_worker_host_id
    or v_control.process_generation <> v_host.current_process_generation
    or v_control.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'vm_cleanup_lease_conflict';
  end if;

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  where instance.instance_id = p_instance_id
    and instance.instance_incarnation = p_instance_incarnation
    and instance.instance_id = v_control.instance_id
    and instance.instance_incarnation = v_control.instance_incarnation
    and instance.generation_id = v_control.generation_id
    and instance.profile_id = v_control.profile_id
    and instance.assignment_id = v_control.assignment_id
    and instance.course_id = v_control.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'vm_instance_not_found';
  end if;

  if v_control.status = 'completed' then
    if v_instance.state <> 'stopped' or v_instance.cleanup_state <> 'confirmed' then
      raise sqlstate 'PT409' using message = 'vm_cleanup_completion_conflict';
    end if;

    return query
    select v_control.control_operation_id,
           v_instance.instance_id,
           v_instance.generation_id,
           v_control.control_kind::text,
           v_control.status::text,
           v_instance.state::text,
           v_instance.cleanup_state::text,
           v_control.successor_generation_id;
    return;
  end if;

  if v_control.status <> 'claimed'
    or v_control.lease_expires_at <= clock_timestamp()
  then
    raise sqlstate 'PT409' using message = 'vm_cleanup_lease_expired';
  end if;

  if v_instance.state not in ('stopping', 'unknown', 'cleanup_pending')
    or v_instance.cleanup_state <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'vm_cleanup_state_conflict';
  end if;

  update private.assignment_vm_instances as instance
  set state = 'stopped',
      desired_state = 'stopped',
      observed_state = 'stopped',
      cleanup_state = 'confirmed',
      stopped_at = coalesce(instance.stopped_at, clock_timestamp()),
      cleanup_confirmed_at = clock_timestamp(),
      failure_reason = null
  where instance.instance_id = v_instance.instance_id;

  update private.assignment_vm_control_operations as control
  set status = 'completed',
      completed_at = clock_timestamp()
  where control.control_operation_id = v_control.control_operation_id
  returning control.* into v_control;

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  where instance.instance_id = v_instance.instance_id;

  return query
  select v_control.control_operation_id,
         v_instance.instance_id,
         v_instance.generation_id,
         v_control.control_kind::text,
         v_control.status::text,
         v_instance.state::text,
         v_instance.cleanup_state::text,
         v_control.successor_generation_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.fail_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_lease_token          uuid,
  p_instance_id          uuid,
  p_instance_incarnation uuid,
  p_reason               text
)
  RETURNS TABLE (
    control_operation_id    uuid,
    instance_id             uuid,
    generation_id           uuid,
    control_kind            text,
    control_status          text,
    instance_state          text,
    cleanup_state           text,
    successor_generation_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
  v_reason text;
begin
  if p_control_operation_id is null or p_lease_token is null
    or p_instance_id is null or p_instance_incarnation is null or p_reason is null
  then
    raise sqlstate 'PT400' using message = 'vm_cleanup_failure_required';
  end if;

  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_vm_cleanup_failure_reason';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select control.*
  into v_control
  from private.assignment_vm_control_operations as control
  where control.control_operation_id = p_control_operation_id
    and exists (
      select 1 from private.assignment_vm_instances as instance
      where instance.instance_id = control.instance_id
        and instance.instance_incarnation = control.instance_incarnation
        and instance.worker_host_id = v_worker_host_id
    )
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'vm_control_operation_not_found';
  end if;

  if v_control.worker_host_id <> v_worker_host_id
    or v_control.process_generation <> v_host.current_process_generation
    or v_control.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'vm_cleanup_lease_conflict';
  end if;

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  where instance.instance_id = p_instance_id
    and instance.instance_incarnation = p_instance_incarnation
    and instance.instance_id = v_control.instance_id
    and instance.instance_incarnation = v_control.instance_incarnation
    and instance.generation_id = v_control.generation_id
    and instance.profile_id = v_control.profile_id
    and instance.assignment_id = v_control.assignment_id
    and instance.course_id = v_control.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'vm_instance_not_found';
  end if;

  if v_control.status = 'failed' then
    return query
    select v_control.control_operation_id,
           v_instance.instance_id,
           v_instance.generation_id,
           v_control.control_kind::text,
           v_control.status::text,
           v_instance.state::text,
           v_instance.cleanup_state::text,
           v_control.successor_generation_id;
    return;
  end if;

  if v_control.status <> 'claimed'
    or v_control.lease_expires_at <= clock_timestamp()
  then
    raise sqlstate 'PT409' using message = 'vm_cleanup_lease_expired';
  end if;

  if v_instance.state not in ('stopping', 'unknown', 'cleanup_pending')
    or v_instance.cleanup_state <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'vm_cleanup_state_conflict';
  end if;

  update private.assignment_vm_instances as instance
  set state = 'cleanup_pending',
      desired_state = 'cleanup_requested',
      observed_state = 'unknown',
      cleanup_state = 'pending',
      failure_reason = v_reason
  where instance.instance_id = v_instance.instance_id;

  update private.assignment_vm_control_operations as control
  set status = 'failed',
      failed_at = clock_timestamp(),
      terminal_reason = v_reason
  where control.control_operation_id = v_control.control_operation_id
  returning control.* into v_control;

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  where instance.instance_id = v_instance.instance_id;

  return query
  select v_control.control_operation_id,
         v_instance.instance_id,
         v_instance.generation_id,
         v_control.control_kind::text,
         v_control.status::text,
         v_instance.state::text,
         v_instance.cleanup_state::text,
         v_control.successor_generation_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.register_generated_assignment_verifier (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_subpart_key     text,
  p_expected_answer text,
  p_pepper_key_id   uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
  -- Compare using each historical pepper so rotation cannot permit flag reuse.
  -- A missing historical key fails closed rather than silently skipping history.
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

CREATE OR REPLACE FUNCTION private.renew_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_lease_token          uuid,
  p_lease_seconds        integer DEFAULT 300
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_lease_expires_at timestamptz;
begin
  if p_control_operation_id is null or p_lease_token is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_vm_cleanup_renewal';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select control.*
  into v_control
  from private.assignment_vm_control_operations as control
  where control.control_operation_id = p_control_operation_id
    and exists (
      select 1 from private.assignment_vm_instances as instance
      where instance.instance_id = control.instance_id
        and instance.instance_incarnation = control.instance_incarnation
        and instance.worker_host_id = v_worker_host_id
    )
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'vm_control_operation_not_found';
  end if;

  if v_control.status <> 'claimed'
    or v_control.worker_host_id <> v_worker_host_id
    or v_control.process_generation <> v_host.current_process_generation
    or v_control.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'vm_cleanup_lease_conflict';
  end if;

  if v_control.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'vm_cleanup_lease_expired';
  end if;

  update private.assignment_vm_control_operations as control
  set lease_expires_at = clock_timestamp()
    + pg_catalog.make_interval(secs => p_lease_seconds)
  where control.control_operation_id = v_control.control_operation_id
    and control.status = 'claimed'
    and control.worker_host_id = v_worker_host_id
    and control.process_generation = v_host.current_process_generation
    and control.lease_token = p_lease_token
    and control.lease_expires_at > clock_timestamp()
  returning control.lease_expires_at into v_lease_expires_at;

  if not found then
    raise sqlstate 'PT409' using message = 'vm_cleanup_lease_conflict';
  end if;

  return v_lease_expires_at;
end
$function$;

CREATE INDEX assignment_verifiers_history_idx ON private.assignment_verifiers USING btree (profile_id, assignment_id, subpart_key)
  WHERE (verifier_kind = 'generated'::private.assignment_verifier_kind);
