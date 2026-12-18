SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.claim_task_instance_provision (
  p_operation_id       uuid,
  p_process_generation uuid,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    instance_id              uuid,
    operation_id             uuid,
    generation_id            uuid,
    task_id                  uuid,
    task_version             text,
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
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_task_version private.task_versions%rowtype;
  v_instance private.task_instances%rowtype;
  v_capacity private.task_instance_capacity%rowtype;
  v_reserved_units bigint;
  v_provisioning_count bigint;
  v_managed boolean;
  v_deadline timestamptz;
  v_terminal_reason text;
  v_now timestamptz;
  v_expires_at timestamptz;
  v_lease_token uuid;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_provision_claim'; end if;
  v_host := private.lock_worker_host('instance_worker', p_process_generation);
  v_worker_host_id := v_host.worker_host_id;
  v_operation := private.lock_task_operation(p_operation_id);
  if v_operation.operation_kind <> 'provision_instance' then
    raise sqlstate 'PT403' using message = 'instance_provision_operation_required';
  end if;
  if not private.instance_worker_serves_generation(v_host.worker_host_id, v_operation.generation_id) then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  select instance.* into v_instance from private.task_instances as instance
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
      update private.task_generations as generation
      set slot = null, status = 'failed', failed_at = clock_timestamp(),
          terminal_reason = 'instance_provisioning_deadline_expired'
      where generation.generation_id = v_operation.generation_id
        and generation.status = 'pending';
      update private.task_generation_operations as operation
      set status = 'failed', failed_at = clock_timestamp(),
          terminal_reason = 'instance_provisioning_deadline_expired'
      where operation.operation_id = v_operation.operation_id;
      update private.task_instances as instance
      set state = 'cleanup_pending', failure_reason = 'instance_provisioning_deadline_expired'
      where instance.instance_id = v_instance.instance_id;
      return;
    end if;
    if v_operation.status = 'claimed' and v_operation.worker_host_id = v_worker_host_id
      and v_operation.process_generation = p_process_generation
      and v_operation.lease_expires_at > clock_timestamp()
    then
      return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
        v_operation.task_id, (select version.task_version::text from private.task_generations as generation
          join private.task_versions as version on version.id = generation.task_version_id
          where generation.generation_id = v_operation.generation_id),
        v_instance.instance_incarnation, v_instance.provision_lease_token,
        v_instance.provisioning_deadline_at, v_instance.expires_at;
      return;
    end if;
    if v_operation.status not in ('queued', 'claimed')
      or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp()
        and (v_operation.worker_host_id is distinct from v_worker_host_id
          or v_operation.process_generation = p_process_generation))
    then raise sqlstate 'PT409' using message = 'task_operation_not_claimable'; end if;
    v_lease_token := gen_random_uuid();
    update private.task_generation_operations as operation
    set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
        lease_token = v_lease_token, lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
        attempt_count = operation.attempt_count + 1, claimed_at = clock_timestamp(),
        completed_at = null, failed_at = null, cancelled_at = null, terminal_reason = null
    where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
    update private.task_instances as instance
    set worker_host_id = v_worker_host_id, process_generation = p_process_generation,
        provision_lease_token = v_lease_token
    where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.task_id, (select version.task_version::text from private.task_generations as generation
        join private.task_versions as version on version.id = generation.task_version_id
        where generation.generation_id = v_operation.generation_id),
      v_instance.instance_incarnation, v_instance.provision_lease_token,
      v_instance.provisioning_deadline_at, v_instance.expires_at;
    return;
  end if;

  if v_operation.status not in ('queued', 'claimed')
    or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp()
      and (v_operation.worker_host_id is distinct from v_worker_host_id
        or v_operation.process_generation = p_process_generation))
  then raise sqlstate 'PT409' using message = 'task_operation_not_claimable'; end if;
  select state.* into v_state from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id and state.task_id = v_operation.task_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;
  select generation.* into v_generation from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found or v_generation.backend <> 'instance' or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'task_generation_not_pending'; end if;
  if not private.task_generation_instance_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'instance_generation_prerequisites_incomplete';
  end if;
  if not private.worker_supports_task_version(v_worker_host_id, v_generation.task_version_id) then
    raise sqlstate 'PT409' using message = 'worker_task_compatibility_mismatch';
  end if;
  v_managed := exists (select from private.managed_participants m where m.profile_id = v_generation.profile_id);
  if v_managed and not private.worker_route_ready(v_worker_host_id)
  then raise sqlstate 'PT409' using message = 'worker_route_unavailable'; end if;
  if exists (select 1 from private.task_instances as instance
    where instance.profile_id = v_generation.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending')) then
    raise sqlstate 'PT409' using message = 'participant_instance_instance_exists';
  end if;
  insert into private.task_instance_capacity (capacity_key) values (true)
  on conflict (capacity_key) do nothing;
  select capacity.* into v_capacity from private.task_instance_capacity as capacity
  where capacity.capacity_key for update;
  select coalesce(sum(instance.resource_units), 0)::bigint,
    coalesce(sum(case when instance.state = 'provisioning' then 1 else 0 end), 0)::bigint
  into v_reserved_units, v_provisioning_count
  from private.task_instances as instance
  where instance.state in ('provisioning', 'ready', 'cleanup_pending');
  if v_reserved_units + 1 > v_capacity.global_resource_limit then
    raise sqlstate 'PT409' using message = 'instance_capacity_unavailable';
  end if;
  if v_provisioning_count >= v_capacity.max_concurrent_provisioning then
    raise sqlstate 'PT409' using message = 'instance_provisioning_capacity_unavailable';
  end if;
  v_deadline := private.effective_task_deadline(v_generation.task_id, v_generation.offering_id, v_generation.profile_id);
  -- A sandbox lifetime is bounded by the task deadline, so a pending
  -- generation whose deadline is missing or already closed can never be
  -- provisioned.  Fail it terminally; a rejection here would only be skipped
  -- by the delivery loop and leave the participant waiting indefinitely.
  if v_deadline is null or v_deadline <= clock_timestamp() then
    v_terminal_reason := case when v_deadline is null
      then 'instance_execution_deadline_required'
      else 'task_deadline_closed'
    end;
    update private.task_generations as generation
    set slot = null, status = 'failed', failed_at = clock_timestamp(),
        terminal_reason = v_terminal_reason
    where generation.generation_id = v_operation.generation_id
      and generation.status = 'pending';
    -- A queued operation has never held a worker lease. Cancel its delivery
    -- instead of recording a failure attributed to a nonexistent claimant.
    update private.task_generation_operations as operation
    set status = 'cancelled', cancelled_at = clock_timestamp(),
        terminal_reason = v_terminal_reason
    where operation.operation_id = v_operation.operation_id
      and operation.status in ('queued', 'claimed');
    return;
  end if;
  v_now := clock_timestamp();
  -- Managed instances cannot renew their lifetime. Reserve through the
  -- participant deadline, subject to the same absolute cap as renewable labs.
  v_expires_at := least(v_deadline, v_now + pg_catalog.make_interval(secs =>
    case when v_managed then v_capacity.max_absolute_lifetime_seconds
         else v_capacity.max_lifetime_seconds end));
  if v_expires_at <= v_now then raise sqlstate 'PT409' using message = 'instance_execution_window_closed'; end if;
  select version.* into v_task_version from private.task_versions as version
  where version.id = v_generation.task_version_id;
  if not found then raise sqlstate 'PT409' using message = 'task_version_not_found'; end if;
  v_lease_token := gen_random_uuid();
  update private.task_generation_operations as operation
  set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
      lease_token = v_lease_token, lease_expires_at = v_now + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = operation.attempt_count + 1, claimed_at = v_now,
      completed_at = null, failed_at = null, cancelled_at = null, terminal_reason = null
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  insert into private.task_instances (
    generation_id, profile_id, task_id, offering_id, operation_id, operation_kind,
    worker_host_id, process_generation, provision_lease_token, state, resource_units,
    authorized_at, provisioning_deadline_at, expires_at
  ) values (
    v_generation.generation_id, v_generation.profile_id, v_generation.task_id, v_generation.offering_id,
    v_operation.operation_id, v_operation.operation_kind, v_worker_host_id, p_process_generation,
    v_lease_token, 'provisioning', 1, v_now,
    v_now + pg_catalog.make_interval(secs => v_capacity.provisioning_timeout_seconds), v_expires_at
  ) returning * into v_instance;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.task_id, v_task_version.task_version::text,
    v_instance.instance_incarnation, v_instance.provision_lease_token,
    v_instance.provisioning_deadline_at, v_instance.expires_at;
end
$function$;
