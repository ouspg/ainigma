SET local check_function_bodies = off;

ALTER TABLE "private"."assignment_vm_capacity"
  DROP CONSTRAINT "assignment_vm_capacity_lifetime_check";

ALTER TABLE "private"."assignment_vm_capacity"
  DROP CONSTRAINT "assignment_vm_capacity_provisioning_limit_check";

CREATE OR REPLACE FUNCTION private.fail_assignment_vm_provision (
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
    instance_state    text,
    cleanup_state     text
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
  v_instance private.assignment_vm_instances%rowtype;
  v_reason text;
begin
  if p_operation_id is null or p_provision_lease_token is null
    or p_instance_id is null or p_instance_incarnation is null or p_reason is null
  then
    raise sqlstate 'PT400' using message = 'vm_provision_failure_required';
  end if;

  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_vm_failure_reason';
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

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'provision_vm'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  where instance.instance_id = p_instance_id
    and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id
    and instance.generation_id = v_operation.generation_id
    and instance.profile_id = v_operation.profile_id
    and instance.assignment_id = v_operation.assignment_id
    and instance.course_id = v_operation.course_id
    and instance.operation_kind = v_operation.operation_kind
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'vm_instance_not_found';
  end if;

  if v_operation.status = 'failed' then
    return query
    select v_instance.instance_id,
           v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           (
             select generation.status::text
             from private.assignment_generations as generation
             where generation.generation_id = v_operation.generation_id
           ),
           v_instance.state::text,
           v_instance.cleanup_state::text;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  if v_instance.state <> 'provisioning' then
    raise sqlstate 'PT409' using message = 'vm_instance_state_conflict';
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

  update private.assignment_vm_instances as instance
  set state = 'cleanup_pending',
      desired_state = 'cleanup_requested',
      observed_state = 'unknown',
      cleanup_state = 'pending',
      failure_reason = v_reason
  where instance.instance_id = v_instance.instance_id;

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

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  where instance.instance_id = p_instance_id;

  return query
  select v_instance.instance_id,
         v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text,
         v_instance.state::text,
         v_instance.cleanup_state::text;
end
$function$;

ALTER TABLE "private"."assignment_vm_capacity"
  ADD CONSTRAINT "assignment_vm_capacity_lifetime_check"
    CHECK
    (((((max_lifetime_seconds)::integer >= 60) AND ((max_lifetime_seconds)::integer <= 7200)) AND (((max_absolute_lifetime_seconds)::integer >= 60) AND
    ((max_absolute_lifetime_seconds)::integer <= 7200)) AND ((max_lifetime_seconds)::integer <= (max_absolute_lifetime_seconds)::integer)));

ALTER TABLE "private"."assignment_vm_capacity"
  ADD CONSTRAINT "assignment_vm_capacity_provisioning_limit_check"
    CHECK
    (((((max_concurrent_provisioning)::integer >= 1) AND ((max_concurrent_provisioning)::integer <= 20)) AND ((max_concurrent_provisioning)::integer <=
    (global_resource_limit)::integer)));
