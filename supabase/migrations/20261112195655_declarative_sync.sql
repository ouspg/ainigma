SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.claim_assignment_artifact_build (
  p_operation_id       uuid,
  p_process_generation uuid,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    operation_id       uuid,
    generation_id      uuid,
    assignment_id      uuid,
    assignment_version text,
    backend            text,
    lease_token        uuid,
    lease_expires_at   timestamp with time zone,
    process_generation uuid
  )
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

  v_host := private.require_worker_host('artifact_builder', p_process_generation);
  v_worker_host_id := v_host.worker_host_id;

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

CREATE OR REPLACE FUNCTION private.claim_assignment_instance_cleanup (
  p_control_operation_id uuid,
  p_process_generation   uuid,
  p_lease_seconds        integer DEFAULT 300
)
  RETURNS TABLE (
    control_operation_id    uuid,
    generation_id           uuid,
    instance_id             uuid,
    instance_incarnation    uuid,
    lease_token             uuid,
    lease_expires_at        timestamp with time zone,
    process_generation      uuid,
    control_kind            text,
    successor_generation_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid; v_host private.worker_hosts%rowtype;
  v_control private.assignment_instance_control_operations%rowtype;
  v_instance private.assignment_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_instance_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_claim'; end if;
  v_host := private.require_worker_host('instance_worker', p_process_generation);
  v_worker_host_id := v_host.worker_host_id;
  select control.* into v_control from private.assignment_instance_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'instance_control_operation_not_found'; end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = v_control.instance_id and instance.instance_incarnation = v_control.instance_incarnation
    and instance.worker_host_id = v_worker_host_id for update;
  if not found then raise sqlstate 'PT403' using message = 'instance_cleanup_host_mismatch'; end if;
  if v_control.status = 'claimed' and v_control.worker_host_id = v_worker_host_id
    and v_control.process_generation = p_process_generation and v_control.lease_expires_at > clock_timestamp()
  then
    return query select v_control.control_operation_id, v_control.generation_id, v_instance.instance_id,
      v_instance.instance_incarnation, v_control.lease_token, v_control.lease_expires_at,
      v_control.process_generation, v_control.control_kind::text, v_control.successor_generation_id;
    return;
  end if;
  if v_control.status not in ('queued', 'claimed')
    or (v_control.status = 'claimed' and v_control.lease_expires_at > clock_timestamp()
      and (v_control.worker_host_id is distinct from v_worker_host_id
        or v_control.process_generation = p_process_generation))
  then raise sqlstate 'PT409' using message = 'instance_cleanup_not_claimable'; end if;
  if v_instance.state = 'ready'
    and v_instance.expires_at > clock_timestamp()
    and private.challenge_execution_eligible(
      v_instance.profile_id, v_instance.assignment_id, v_instance.course_id, clock_timestamp()
    )
  then
    perform private.assignment_queue_delivery(
      'cleanup_instance', v_control.control_operation_id, 'renew',
      least(3600, greatest(1, ceil(extract(epoch from
        least(
          v_instance.expires_at,
          private.effective_assignment_deadline(
            v_instance.assignment_id, v_instance.course_id, v_instance.profile_id
          )
        ) - clock_timestamp()
      ))::integer))
    );
    return;
  end if;
  if v_instance.state not in ('ready', 'cleanup_pending') then
    raise sqlstate 'PT409' using message = 'instance_cleanup_not_claimable';
  end if;
  update private.assignment_instance_control_operations as control
  set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
      lease_token = gen_random_uuid(), lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = control.attempt_count + 1, claimed_at = clock_timestamp(),
      completed_at = null, cancelled_at = null, terminal_reason = null
  where control.control_operation_id = v_control.control_operation_id returning control.* into v_control;
  if v_instance.state = 'ready' then
    update private.assignment_instances as instance
    set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id
      and instance.instance_incarnation = v_instance.instance_incarnation
    returning instance.* into v_instance;
  end if;
  return query select v_control.control_operation_id, v_control.generation_id, v_instance.instance_id,
    v_instance.instance_incarnation, v_control.lease_token, v_control.lease_expires_at,
    v_control.process_generation, v_control.control_kind::text, v_control.successor_generation_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.claim_assignment_instance_provision (
  p_operation_id       uuid,
  p_process_generation uuid,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    instance_id              uuid,
    operation_id             uuid,
    generation_id            uuid,
    assignment_id            uuid,
    assignment_version       text,
    instance_incarnation     uuid,
    provision_lease_token    uuid,
    provisioning_deadline_at timestamp with time zone,
    expires_at               timestamp with time zone
  )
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
  v_assignment_version private.assignment_versions%rowtype;
  v_instance private.assignment_instances%rowtype;
  v_capacity private.assignment_instance_capacity%rowtype;
  v_reserved_units bigint;
  v_provisioning_count bigint;
  v_deadline timestamptz;
  v_terminal_reason text;
  v_now timestamptz;
  v_expires_at timestamptz;
  v_lease_token uuid;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_provision_claim'; end if;
  v_host := private.require_worker_host('instance_worker', p_process_generation);
  v_worker_host_id := v_host.worker_host_id;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_operation.operation_kind <> 'provision_instance' then
    raise sqlstate 'PT403' using message = 'instance_provision_operation_required';
  end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.operation_id = v_operation.operation_id for update;

  if found then
    if v_instance.worker_host_id <> v_worker_host_id then
      raise sqlstate 'PT409' using message = 'instance_instance_host_conflict';
    end if;
    if v_instance.state <> 'provisioning' then
      raise sqlstate 'PT409' using message = 'instance_instance_state_conflict';
    end if;
    -- A provision has a hard deadline independent of its renewable lease.
    -- Retire an expired reservation instead of giving a new process a claim
    -- that can never complete. This also schedules cleanup of a stray sandbox.
    if v_instance.provisioning_deadline_at <= clock_timestamp()
      or v_instance.expires_at <= clock_timestamp()
    then
      update private.assignment_instances as instance
      set state = 'cleanup_pending', failure_reason = 'instance_provisioning_deadline_expired'
      where instance.instance_id = v_instance.instance_id;
      update private.assignment_generations as generation
      set slot = null, status = 'failed', failed_at = clock_timestamp(),
          terminal_reason = 'instance_provisioning_deadline_expired'
      where generation.generation_id = v_operation.generation_id
        and generation.status = 'pending';
      update private.assignment_generation_operations as operation
      set status = 'failed', failed_at = clock_timestamp(),
          terminal_reason = 'instance_provisioning_deadline_expired'
      where operation.operation_id = v_operation.operation_id;
      return;
    end if;
    if v_operation.status = 'claimed' and v_operation.worker_host_id = v_worker_host_id
      and v_operation.process_generation = p_process_generation
      and v_operation.lease_expires_at > clock_timestamp()
    then
      return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
        v_operation.assignment_id, (select version.assignment_version::text from private.assignment_generations as generation
          join private.assignment_versions as version on version.id = generation.assignment_version_id
          where generation.generation_id = v_operation.generation_id),
        v_instance.instance_incarnation, v_instance.provision_lease_token,
        v_instance.provisioning_deadline_at, v_instance.expires_at;
      return;
    end if;
    if v_operation.status not in ('queued', 'claimed')
      or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp()
        and (v_operation.worker_host_id is distinct from v_worker_host_id
          or v_operation.process_generation = p_process_generation))
    then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimable'; end if;
    v_lease_token := gen_random_uuid();
    update private.assignment_generation_operations as operation
    set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
        lease_token = v_lease_token, lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
        attempt_count = operation.attempt_count + 1, claimed_at = clock_timestamp(),
        completed_at = null, failed_at = null, cancelled_at = null, terminal_reason = null
    where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
    update private.assignment_instances as instance
    set worker_host_id = v_worker_host_id, process_generation = p_process_generation,
        provision_lease_token = v_lease_token
    where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.assignment_id, (select version.assignment_version::text from private.assignment_generations as generation
        join private.assignment_versions as version on version.id = generation.assignment_version_id
        where generation.generation_id = v_operation.generation_id),
      v_instance.instance_incarnation, v_instance.provision_lease_token,
      v_instance.provisioning_deadline_at, v_instance.expires_at;
    return;
  end if;

  if v_operation.status not in ('queued', 'claimed')
    or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp()
      and (v_operation.worker_host_id is distinct from v_worker_host_id
        or v_operation.process_generation = p_process_generation))
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimable'; end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found or v_generation.backend <> 'instance' or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if not private.assignment_generation_instance_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'instance_generation_prerequisites_incomplete';
  end if;
  if not private.worker_supports_assignment_version(v_worker_host_id, v_generation.assignment_version_id) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;
  if exists (select 1 from private.assignment_instances as instance
    where instance.profile_id = v_generation.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending')) then
    raise sqlstate 'PT409' using message = 'learner_instance_instance_exists';
  end if;
  insert into private.assignment_instance_capacity (capacity_key) values (true)
  on conflict (capacity_key) do nothing;
  select capacity.* into v_capacity from private.assignment_instance_capacity as capacity
  where capacity.capacity_key for update;
  select coalesce(sum(instance.resource_units), 0)::bigint,
    coalesce(sum(case when instance.state = 'provisioning' then 1 else 0 end), 0)::bigint
  into v_reserved_units, v_provisioning_count
  from private.assignment_instances as instance
  where instance.state in ('provisioning', 'ready', 'cleanup_pending');
  if v_reserved_units + 1 > v_capacity.global_resource_limit then
    raise sqlstate 'PT409' using message = 'instance_capacity_unavailable';
  end if;
  if v_provisioning_count >= v_capacity.max_concurrent_provisioning then
    raise sqlstate 'PT409' using message = 'instance_provisioning_capacity_unavailable';
  end if;
  v_deadline := private.effective_assignment_deadline(v_generation.assignment_id, v_generation.course_id, v_generation.profile_id);
  -- A sandbox lifetime is bounded by the assignment deadline, so a pending
  -- generation whose deadline is missing or already closed can never be
  -- provisioned.  Fail it terminally; a rejection here would only be skipped
  -- by the delivery loop and leave the learner waiting indefinitely.
  if v_deadline is null or v_deadline <= clock_timestamp() then
    v_terminal_reason := case when v_deadline is null
      then 'instance_execution_deadline_required'
      else 'assignment_deadline_closed'
    end;
    update private.assignment_generations as generation
    set slot = null, status = 'failed', failed_at = clock_timestamp(),
        terminal_reason = v_terminal_reason
    where generation.generation_id = v_operation.generation_id
      and generation.status = 'pending';
    update private.assignment_generation_operations as operation
    set status = 'failed', failed_at = clock_timestamp(),
        terminal_reason = v_terminal_reason
    where operation.operation_id = v_operation.operation_id
      and operation.status in ('queued', 'claimed');
    return;
  end if;
  v_now := clock_timestamp();
  v_expires_at := least(v_now + pg_catalog.make_interval(secs => v_capacity.max_lifetime_seconds),
    v_now + pg_catalog.make_interval(secs => v_capacity.max_absolute_lifetime_seconds), v_deadline);
  if v_expires_at <= v_now then raise sqlstate 'PT409' using message = 'instance_execution_window_closed'; end if;
  select version.* into v_assignment_version from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id;
  if not found then raise sqlstate 'PT409' using message = 'assignment_version_not_found'; end if;
  v_lease_token := gen_random_uuid();
  update private.assignment_generation_operations as operation
  set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
      lease_token = v_lease_token, lease_expires_at = v_now + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = operation.attempt_count + 1, claimed_at = v_now,
      completed_at = null, failed_at = null, cancelled_at = null, terminal_reason = null
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  insert into private.assignment_instances (
    generation_id, profile_id, assignment_id, course_id, operation_id, operation_kind,
    worker_host_id, process_generation, provision_lease_token, state, resource_units,
    authorized_at, provisioning_deadline_at, expires_at
  ) values (
    v_generation.generation_id, v_generation.profile_id, v_generation.assignment_id, v_generation.course_id,
    v_operation.operation_id, v_operation.operation_kind, v_worker_host_id, p_process_generation,
    v_lease_token, 'provisioning', 1, v_now,
    v_now + pg_catalog.make_interval(secs => v_capacity.provisioning_timeout_seconds), v_expires_at
  ) returning * into v_instance;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.assignment_id, v_assignment_version.assignment_version::text,
    v_instance.instance_incarnation, v_instance.provision_lease_token,
    v_instance.provisioning_deadline_at, v_instance.expires_at;
end
$function$;

CREATE OR REPLACE FUNCTION private.complete_assignment_artifact_build (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_artifact_ref    text,
  p_artifact_digest text
)
  RETURNS TABLE (
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text,
    slot              text,
    artifact_digest   text
  )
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

  v_host := private.require_worker_host('artifact_builder');
  v_worker_host_id := v_host.worker_host_id;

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

CREATE OR REPLACE FUNCTION private.complete_assignment_instance_cleanup (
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
    successor_generation_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid; v_host private.worker_hosts%rowtype;
  v_control private.assignment_instance_control_operations%rowtype;
  v_instance private.assignment_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_instance_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_lease_token is null or p_instance_id is null or p_instance_incarnation is null
  then raise sqlstate 'PT400' using message = 'instance_cleanup_completion_required'; end if;
  v_host := private.require_worker_host('instance_worker');
  v_worker_host_id := v_host.worker_host_id;
  select control.* into v_control from private.assignment_instance_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'instance_control_operation_not_found'; end if;
  if v_control.worker_host_id <> v_worker_host_id or v_control.process_generation <> v_host.current_process_generation
    or v_control.lease_token <> p_lease_token
  then raise sqlstate 'PT409' using message = 'instance_cleanup_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.instance_id = v_control.instance_id and instance.instance_incarnation = v_control.instance_incarnation
  for update;
  if not found then raise sqlstate 'PT409' using message = 'instance_instance_not_found'; end if;
  if v_control.status = 'completed' then
    if v_instance.state <> 'stopped' then raise sqlstate 'PT409' using message = 'instance_cleanup_completion_conflict'; end if;
    return query select v_control.control_operation_id, v_instance.instance_id, v_instance.generation_id,
      v_control.control_kind::text, v_control.status::text, v_instance.state::text,
      v_control.successor_generation_id;
    return;
  end if;
  if v_control.status <> 'claimed' or v_control.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'cleanup_pending'
  then raise sqlstate 'PT409' using message = 'instance_cleanup_lease_expired'; end if;
  update private.assignment_instances as instance
  set state = 'stopped', stopped_at = coalesce(instance.stopped_at, clock_timestamp()), failure_reason = null
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.assignment_instance_control_operations as control
  set status = 'completed', completed_at = clock_timestamp()
  where control.control_operation_id = v_control.control_operation_id returning control.* into v_control;
  return query select v_control.control_operation_id, v_instance.instance_id, v_instance.generation_id,
    v_control.control_kind::text, v_control.status::text, v_instance.state::text,
    v_control.successor_generation_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.complete_assignment_instance_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_instance_id           uuid,
  p_instance_incarnation  uuid,
  p_provider_instance_ref text,
  p_connection_protocol   text    DEFAULT NULL::text,
  p_connection_host       text    DEFAULT NULL::text,
  p_connection_port       integer DEFAULT NULL::integer
)
  RETURNS TABLE (
    instance_id           uuid,
    operation_id          uuid,
    generation_id         uuid,
    operation_status      text,
    generation_status     text,
    slot                  text,
    instance_state        text,
    instance_incarnation  uuid,
    expires_at            timestamp with time zone,
    provider_instance_ref text,
    connection_protocol   text,
    connection_host       text,
    connection_port       integer
  )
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
  v_instance private.assignment_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null or p_instance_id is null
    or p_instance_incarnation is null or p_provider_instance_ref is null
  then raise sqlstate 'PT400' using message = 'instance_provision_completion_required'; end if;
  if p_provider_instance_ref <> btrim(p_provider_instance_ref)
    or char_length(p_provider_instance_ref) not between 1 and 255
    or p_provider_instance_ref ~ '[[:cntrl:]]'
  then raise sqlstate 'PT400' using message = 'invalid_provider_instance_ref'; end if;
  if (p_connection_protocol is null) <> (p_connection_host is null)
    or (p_connection_protocol is null) <> (p_connection_port is null)
    or (p_connection_protocol is not null and (
      p_connection_protocol <> btrim(p_connection_protocol)
      or p_connection_protocol !~ '^[A-Za-z][A-Za-z0-9+.-]*$'
      or p_connection_host <> btrim(p_connection_host)
      or p_connection_host ~ '[[:cntrl:][:space:]]'
      or p_connection_port not between 1 and 65535
    ))
  then raise sqlstate 'PT400' using message = 'invalid_instance_connection_descriptor'; end if;
  v_host := private.require_worker_host('instance_worker');
  v_worker_host_id := v_host.worker_host_id;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  if v_operation.operation_kind <> 'provision_instance' or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'instance_instance_not_found'; end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if v_operation.status = 'completed' then
    if v_instance.provider_instance_ref <> p_provider_instance_ref or v_instance.state <> 'ready'
      or v_instance.connection_protocol is distinct from p_connection_protocol
      or v_instance.connection_host is distinct from p_connection_host
      or v_instance.connection_port is distinct from p_connection_port
    then raise sqlstate 'PT409' using message = 'instance_completion_conflict'; end if;
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.status::text, v_generation.status::text, v_generation.slot::text,
      v_instance.state::text, v_instance.instance_incarnation, v_instance.expires_at,
      v_instance.provider_instance_ref, v_instance.connection_protocol,
      v_instance.connection_host, v_instance.connection_port;
    return;
  end if;
  if v_operation.status <> 'claimed' or v_operation.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'provisioning' or v_instance.provision_lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed'; end if;
  if v_instance.provisioning_deadline_at <= clock_timestamp() or v_instance.expires_at <= clock_timestamp()
  then raise sqlstate 'PT409' using message = 'instance_provisioning_deadline_expired'; end if;
  if v_generation.backend <> 'instance' or v_generation.slot <> 'pending' or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if not private.assignment_generation_instance_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'instance_generation_prerequisites_incomplete';
  end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  if not private.challenge_execution_eligible(
    v_operation.profile_id, v_operation.assignment_id, v_operation.course_id, clock_timestamp()
  ) then
    raise sqlstate 'PT409' using message = 'instance_execution_window_closed';
  end if;
  update private.assignment_instances as instance
  set state = 'ready', provider_instance_ref = p_provider_instance_ref,
      connection_protocol = p_connection_protocol, connection_host = p_connection_host,
      connection_port = p_connection_port, ready_at = clock_timestamp(), failure_reason = null
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.assignment_generations as generation
  set slot = null, status = 'superseded', superseded_at = clock_timestamp()
  where generation.profile_id = v_generation.profile_id and generation.assignment_id = v_generation.assignment_id
    and generation.slot = 'current';
  update private.assignment_generations as generation
  set slot = 'current', status = 'ready', ready_at = clock_timestamp()
  where generation.generation_id = v_generation.generation_id returning generation.* into v_generation;
  update private.assignment_generation_operations as operation
  set status = 'completed', completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.status::text, v_generation.status::text, v_generation.slot::text,
    v_instance.state::text, v_instance.instance_incarnation, v_instance.expires_at,
    v_instance.provider_instance_ref, v_instance.connection_protocol,
    v_instance.connection_host, v_instance.connection_port;
end
$function$;

CREATE OR REPLACE FUNCTION private.fail_assignment_artifact_build (
  p_operation_id uuid,
  p_lease_token  uuid,
  p_reason       text
)
  RETURNS TABLE (
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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

  v_host := private.require_worker_host('artifact_builder');
  v_worker_host_id := v_host.worker_host_id;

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

CREATE OR REPLACE FUNCTION private.fail_assignment_instance_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_instance_id           uuid,
  p_instance_incarnation  uuid,
  p_reason                text
)
  RETURNS TABLE (
    instance_id       uuid,
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text,
    instance_state    text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_instance private.assignment_instances%rowtype;
  v_reason text;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null or p_instance_id is null
    or p_instance_incarnation is null or p_reason is null
  then raise sqlstate 'PT400' using message = 'instance_provision_failure_required'; end if;
  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_instance_failure_reason';
  end if;
  v_host := private.require_worker_host('instance_worker');
  v_worker_host_id := v_host.worker_host_id;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  if v_operation.operation_kind <> 'provision_instance' or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'instance_instance_not_found'; end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if v_operation.status = 'failed' then
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.status::text, v_generation.status::text, v_instance.state::text;
    return;
  end if;
  if v_operation.status <> 'claimed' or v_operation.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'provisioning'
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed'; end if;
  update private.assignment_instances as instance
  set state = 'cleanup_pending', failure_reason = v_reason
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.assignment_generations as generation
  set slot = null, status = 'failed', failed_at = clock_timestamp(), terminal_reason = v_reason
  where generation.generation_id = v_generation.generation_id returning generation.* into v_generation;
  update private.assignment_generation_operations as operation
  set status = 'failed', failed_at = clock_timestamp(), terminal_reason = v_reason
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.status::text, v_generation.status::text, v_instance.state::text;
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
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_subpart_key is null or p_expected_answer is null or p_pepper_key_id is null
  then
    raise sqlstate 'PT400' using message = 'generated_verifier_request_required';
  end if;

  v_host := private.require_worker_host('artifact_builder');
  v_worker_host_id := v_host.worker_host_id;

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

CREATE OR REPLACE FUNCTION private.renew_assignment_artifact_build (
  p_operation_id  uuid,
  p_lease_token   uuid,
  p_lease_seconds integer DEFAULT 300
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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

  v_host := private.require_worker_host('artifact_builder');
  v_worker_host_id := v_host.worker_host_id;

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

CREATE OR REPLACE FUNCTION private.renew_assignment_instance_cleanup (
  p_control_operation_id uuid,
  p_lease_token          uuid,
  p_lease_seconds        integer DEFAULT 300
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_worker_host_id uuid; v_host private.worker_hosts%rowtype; v_expires_at timestamptz;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_instance_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_lease_token is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_renewal'; end if;
  v_host := private.require_worker_host('instance_worker');
  v_worker_host_id := v_host.worker_host_id;
  update private.assignment_instance_control_operations as control
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where control.control_operation_id = p_control_operation_id and control.status = 'claimed'
    and control.worker_host_id = v_worker_host_id and control.process_generation = v_host.current_process_generation
    and control.lease_token = p_lease_token and control.lease_expires_at > clock_timestamp()
  returning control.lease_expires_at into v_expires_at;
  if not found then raise sqlstate 'PT409' using message = 'instance_cleanup_lease_conflict'; end if;
  return v_expires_at;
end
$function$;

CREATE OR REPLACE FUNCTION private.renew_assignment_instance_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_lease_seconds         integer DEFAULT 300
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_lease_expires_at timestamptz;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_provision_renewal'; end if;
  v_host := private.require_worker_host('instance_worker');
  v_worker_host_id := v_host.worker_host_id;
  if v_host.course_id is distinct from (
    select operation.course_id
    from private.assignment_generation_operations as operation
    where operation.operation_id = p_operation_id
  ) then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  update private.assignment_generation_operations as operation
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where operation.operation_id = p_operation_id and operation.operation_kind = 'provision_instance'
    and operation.status = 'claimed' and operation.worker_host_id = v_worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_provision_lease_token
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;
  if not found then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  return v_lease_expires_at;
end
$function$;

CREATE OR REPLACE FUNCTION private.require_course (
  p_course_route_key text,
  p_roles            private.course_membership_role[]
)
  RETURNS uuid
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
begin
  select course.id into v_course_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if not private.has_course_role(v_course_id, p_roles) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;
  return v_course_id;
end
$function$;

ALTER FUNCTION "private"."require_course"(text, private.course_membership_role[]) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.require_worker_host (
  p_worker_kind        private.worker_kind,
  p_process_generation uuid                DEFAULT NULL::uuid
)
  RETURNS private.worker_hosts
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
begin
  select host.* into v_host
  from private.worker_hosts as host
  where host.worker_host_id = private.current_worker_host_id();

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  elsif v_host.status <> 'active' or v_host.worker_kind <> p_worker_kind then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  elsif v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  return v_host;
end
$function$;

ALTER FUNCTION "private"."require_worker_host"(private.worker_kind, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_course_assignment_submission (
  p_course_route_key text,
  p_submission_id    uuid
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    learner_display_name                 text,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_answer                     text,
    answer_available                     boolean,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_profile_id                  uuid,
    reviewer_display_name                text,
    reviewer_role                        private.course_membership_role,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
begin
  v_course_id := private.require_course(p_course_route_key, '{owner,instructor}');

  return query
  select detail.submission_id,
         detail.profile_id,
         learner.display_name,
         detail.assignment_id,
         detail.assignment_key::text,
         detail.assignment_version::text,
         detail.subpart_key::text,
         detail.grading_mode,
         detail.verdict,
         detail.automatic_points_awarded_numerator::text,
         detail.automatic_points_awarded_denominator::text,
         detail.attempt_number,
         detail.generation_id,
         detail.submitted_answer,
         detail.answer_available,
         detail.submitted_at,
         detail.current_completed,
         detail.current_points_awarded_numerator::text,
         detail.current_points_awarded_denominator::text,
         detail.completion_source,
         detail.review_event_id,
         detail.review_completed,
         detail.review_credit_numerator::text,
         detail.review_credit_denominator::text,
         detail.review_points_awarded_numerator::text,
         detail.review_points_awarded_denominator::text,
         detail.review_feedback,
         detail.reviewer_profile_id,
         reviewer.display_name,
         detail.reviewer_role,
         detail.reviewed_at
  from private.assignment_submission_detail(p_submission_id) as detail
  join public.profiles as learner on learner.id = detail.profile_id
  left join public.profiles as reviewer on reviewer.id = detail.reviewer_profile_id
  where detail.course_id = v_course_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;
end
$function$;

CREATE OR REPLACE FUNCTION public.get_my_course_progress (
  p_course_route_key text
)
  RETURNS TABLE (
    offering_key                 text,
    required_subparts_completed  integer,
    required_subparts_total      integer,
    earned_points_numerator      text,
    earned_points_denominator    text,
    available_points_numerator   text,
    available_points_denominator text,
    progress_percent             integer,
    progress_status              private.assignment_progress_status,
    locked_assignments           integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
begin
  v_actor_profile_id := private.current_profile_id();

  v_course_id := private.require_course(p_course_route_key, '{learner}');

  return query
  with subpart_rows as (
    select * from private.assignment_subpart_scores(v_actor_profile_id, v_course_id)
  ),
  summary as (
    select count(*) filter (where rows.is_required)::integer as required_total,
           count(*) filter (where rows.is_required and rows.completed)::integer as required_completed,
           private.rational_sum(
             rows.earned_points_numerator,
             rows.earned_points_denominator
           ) as earned_total,
           private.rational_sum(
             rows.available_points_numerator,
             rows.available_points_denominator
           ) as available_total,
           coalesce(bool_or(rows.has_activity), false) as has_activity,
           count(distinct rows.assignment_id) filter (where rows.generation_locked)::integer as locked_count
    from subpart_rows as rows
  )
  select (select course.offering_key from public.courses as course where course.id = v_course_id),
         summary.required_completed,
         summary.required_total,
         (summary.earned_total).numerator::text,
         (summary.earned_total).denominator::text,
         (summary.available_total).numerator::text,
         (summary.available_total).denominator::text,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end,
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity),
         summary.locked_count
  from summary;
end
$function$;

CREATE OR REPLACE FUNCTION public.list_course_assignment_grades (
  p_course_route_key text,
  p_assignment_key   text    DEFAULT NULL::text,
  p_cursor_event_id  bigint  DEFAULT NULL::bigint,
  p_limit            integer DEFAULT 50
)
  RETURNS TABLE (
    profile_id                   uuid,
    learner_display_name         text,
    assignment_id                uuid,
    assignment_key               text,
    assignment_version           text,
    subpart_key                  text,
    required                     boolean,
    weight                       integer,
    available_points_numerator   text,
    available_points_denominator text,
    earned_points_numerator      text,
    earned_points_denominator    text,
    credit_numerator             text,
    credit_denominator           text,
    completion_source            private.assignment_completion_source,
    generation_id                uuid,
    grading_event_id             bigint,
    attempt_number               integer,
    verified_at                  timestamp with time zone,
    effective_deadline           timestamp with time zone,
    generation_locked            boolean
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_limit integer;
begin
  v_course_id := private.require_course(p_course_route_key, '{owner,instructor}');

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select progress.profile_id,
         profile.display_name,
         progress.assignment_id,
         progress.assignment_key::text,
         version.assignment_version::text,
         progress.subpart_key::text,
         subpart.is_required,
         subpart.weight::integer,
         available_points.numerator::text,
         available_points.denominator::text,
         earned_points.numerator::text,
         earned_points.denominator::text,
         progress.credit_numerator::text,
         progress.credit_denominator::text,
         progress.source::text::private.assignment_completion_source,
         progress.source_generation_id,
         event_row.grading_event_id,
         event_row.attempt_number::integer,
         progress.verified_at,
         private.effective_assignment_deadline(
           progress.assignment_id,
           progress.course_id,
           progress.profile_id
         ),
         state.generation_locked_at is not null
  from private.assignment_subpart_progress as progress
  join public.profiles as profile
    on profile.id = progress.profile_id
  join private.assignments as assignment
    on assignment.id = progress.assignment_id
   and assignment.course_id = progress.course_id
   and assignment.assignment_key = progress.assignment_key
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = progress.assignment_definition_id
   and version.assignment_key = progress.assignment_key
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = assignment.assignment_version_id
   and subpart.assignment_definition_id = progress.assignment_definition_id
   and subpart.assignment_key = progress.assignment_key
   and subpart.subpart_key = progress.subpart_key
  cross join lateral private.assignment_version_subpart_points(
    assignment.assignment_version_id,
    subpart.id,
    1,
    1
  ) as available_points
  cross join lateral private.assignment_version_subpart_points(
    assignment.assignment_version_id,
    subpart.id,
    progress.credit_numerator,
    progress.credit_denominator
  ) as earned_points
  join private.assignment_grading_events as event_row
    on event_row.grading_event_id = progress.source_grading_event_id
  left join private.assignment_learner_states as state
    on state.profile_id = progress.profile_id
   and state.assignment_id = progress.assignment_id
   and state.course_id = progress.course_id
  where progress.course_id = v_course_id
    and (
      p_assignment_key is null
      or assignment.assignment_key::text = p_assignment_key
    )
    and (
      p_cursor_event_id is null
      or event_row.grading_event_id < p_cursor_event_id
    )
  order by event_row.grading_event_id desc
  limit v_limit;
end
$function$;

CREATE OR REPLACE FUNCTION public.list_course_assignment_submissions (
  p_course_route_key     text,
  p_assignment_key       text                     DEFAULT NULL::text,
  p_cursor_submitted_at  timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_cursor_submission_id uuid                     DEFAULT NULL::uuid,
  p_limit                integer                  DEFAULT 50
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    learner_display_name                 text,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_limit integer;
begin
  v_course_id := private.require_course(p_course_route_key, '{owner,instructor}');

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select submission.submission_id,
         submission.profile_id,
         profile.display_name,
         submission.assignment_id,
         submission.assignment_key::text,
         version.assignment_version::text,
         submission.subpart_key::text,
         submitted_subpart.grading_mode,
         submission.verdict,
         submission.points_awarded_numerator::text,
         submission.points_awarded_denominator::text,
         submission.attempt_number::integer,
         submission.generation_id,
         submission.submitted_at,
         progress.profile_id is not null,
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).numerator::text, '0'),
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).denominator::text, '1'),
         progress.source::text::private.assignment_completion_source,
         review.grading_event_id,
         review.review_completed,
         review.credit_numerator::text,
         review.credit_denominator::text,
         review.points_awarded_numerator::text,
         review.points_awarded_denominator::text,
         review.created_at
  from private.assignment_submissions as submission
  join public.profiles as profile
    on profile.id = submission.profile_id
  join private.assignments as assignment
    on assignment.id = submission.assignment_id
   and assignment.course_id = submission.course_id
   and assignment.assignment_key = submission.assignment_key
  join private.assignment_versions as version
    on version.id = submission.assignment_version_id
   and version.assignment_definition_id = submission.assignment_definition_id
   and version.assignment_key = submission.assignment_key
  join private.assignment_version_subparts as submitted_subpart
    on submitted_subpart.id = submission.subpart_id
   and submitted_subpart.assignment_version_id = submission.assignment_version_id
   and submitted_subpart.assignment_definition_id = submission.assignment_definition_id
   and submitted_subpart.assignment_key = submission.assignment_key
   and submitted_subpart.subpart_key = submission.subpart_key
  left join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = submission.subpart_key
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = submission.profile_id
   and progress.assignment_id = submission.assignment_id
   and progress.course_id = submission.course_id
   and progress.subpart_key = submission.subpart_key
  left join lateral (
    select event_row.*
    from private.assignment_grading_events as event_row
    where event_row.event_kind = 'review'
      and event_row.source_submission_id = submission.submission_id
    order by event_row.grading_event_id desc
    limit 1
  ) as review on true
  where submission.course_id = v_course_id
    and (
      p_assignment_key is null
      or assignment.assignment_key::text = p_assignment_key
    )
    and (
      p_cursor_submitted_at is null
      or submission.submitted_at < p_cursor_submitted_at
      or (
        submission.submitted_at = p_cursor_submitted_at
        and p_cursor_submission_id is not null
        and submission.submission_id < p_cursor_submission_id
      )
    )
  order by submission.submitted_at desc, submission.submission_id desc
  limit v_limit;
end
$function$;

CREATE OR REPLACE FUNCTION public.list_course_roster (
  p_course_route_key text
)
  RETURNS TABLE (
    display_name text,
    role         private.course_membership_role,
    status       private.course_membership_status,
    created_at   timestamp with time zone,
    suspended_at timestamp with time zone,
    revoked_at   timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
begin
  v_course_id := private.require_course(p_course_route_key, '{owner,instructor}');

  return query
  select
    profile.display_name,
    membership.role,
    membership.status,
    membership.created_at,
    membership.suspended_at,
    membership.revoked_at
  from public.course_memberships as membership
  join public.profiles as profile
    on profile.id = membership.profile_id
  where membership.course_id = v_course_id
  order by membership.created_at, profile.id;
end
$function$;

CREATE OR REPLACE FUNCTION public.list_my_assignment_instances (
  p_course_route_key text,
  p_assignment_key   text DEFAULT NULL::text
)
  RETURNS TABLE (
    instance_id              uuid,
    assignment_id            uuid,
    assignment_key           text,
    assignment_version       text,
    state                    private.assignment_instance_state,
    authorized_at            timestamp with time zone,
    provisioning_deadline_at timestamp with time zone,
    expires_at               timestamp with time zone,
    ready_at                 timestamp with time zone,
    stopped_at               timestamp with time zone,
    connection_protocol      text,
    connection_host          text,
    connection_port          integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_profile_id uuid; v_course_id uuid; v_assignment_key private.assignment_key;
begin
  if p_course_route_key is null then raise sqlstate 'PT400' using message = 'offering_key_required'; end if;
  v_profile_id := private.current_profile_id();
  v_course_id := private.require_course(p_course_route_key, '{learner}');
  if p_assignment_key is not null then v_assignment_key := p_assignment_key::private.assignment_key; end if;
  return query
  select instance.instance_id, instance.assignment_id, assignment.assignment_key::text,
    version.assignment_version::text, instance.state, instance.authorized_at,
    instance.provisioning_deadline_at, instance.expires_at, instance.ready_at, instance.stopped_at,
    instance.connection_protocol, instance.connection_host, instance.connection_port
  from private.assignment_instances as instance
  join private.assignments as assignment on assignment.id = instance.assignment_id and assignment.course_id = instance.course_id
  join private.assignment_versions as version on version.id = assignment.assignment_version_id
  where instance.profile_id = v_profile_id and instance.course_id = v_course_id
    and (v_assignment_key is null or assignment.assignment_key = v_assignment_key)
  order by instance.created_at desc, instance.instance_id;
end
$function$;

CREATE OR REPLACE FUNCTION public.reject_course_access_requests (
  p_course_route_key text,
  p_request_ids      uuid[] DEFAULT NULL::uuid[],
  p_decision_reason  text   DEFAULT NULL::text
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_actor_profile_id uuid := private.current_profile_id();
  v_count integer;
begin
  v_course_id := private.require_course(p_course_route_key, '{owner,instructor}');

  if p_request_ids is not null and exists (
    select 1
    from private.course_access_requests as request_row
    where request_row.id = any (p_request_ids)
      and request_row.course_id = v_course_id
      and request_row.status = 'pending'
      and request_row.requested_role <> 'learner'
  ) then
    raise sqlstate 'PT403' using message = 'learner_access_requests_only';
  end if;

  update private.course_access_requests as request_row
  set status = 'rejected', decided_at = clock_timestamp(), decided_by = v_actor_profile_id,
      decision_reason = nullif(btrim(p_decision_reason), '')
  where request_row.course_id = v_course_id
    and request_row.status = 'pending'
    and request_row.requested_role = 'learner'
    and (p_request_ids is null or request_row.id = any (p_request_ids));

  get diagnostics v_count = row_count;
  return v_count;
end
$function$;

REVOKE ALL ON FUNCTION "private"."require_course"(text, private.course_membership_role[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."require_worker_host"(private.worker_kind, uuid) FROM PUBLIC;
