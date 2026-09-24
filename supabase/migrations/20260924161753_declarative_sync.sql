SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.assert_instance_assignment_deadline()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_group_id uuid;
begin
  if tg_table_name = 'assignment_groups' then
    v_group_id := new.id;
  else
    v_group_id := new.assignment_group_id;
  end if;
  if exists (
    select 1
    from private.assignment_groups as group_row
    join private.assignments as assignment
      on assignment.assignment_group_id = group_row.id
    join private.assignment_versions as version
      on version.id = assignment.assignment_version_id
    where group_row.id = v_group_id
      and group_row.submission_deadline is null
      and version.backend = 'instance'
  ) then
    raise sqlstate 'PT400' using message = 'instance_assignment_deadline_required';
  end if;
  return null;
end
$function$;

ALTER FUNCTION "private"."assert_instance_assignment_deadline"() OWNER TO "ainigma_function_owner";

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
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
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

CREATE TRIGGER assignment_groups_require_instance_deadline
  AFTER INSERT OR UPDATE ON private.assignment_groups
  FOR EACH ROW
  EXECUTE FUNCTION private.assert_instance_assignment_deadline();

CREATE TRIGGER assignments_require_instance_deadline
  AFTER INSERT OR UPDATE ON private.assignments
  FOR EACH ROW
  EXECUTE FUNCTION private.assert_instance_assignment_deadline();

REVOKE ALL ON FUNCTION "private"."assert_instance_assignment_deadline"() FROM PUBLIC;
