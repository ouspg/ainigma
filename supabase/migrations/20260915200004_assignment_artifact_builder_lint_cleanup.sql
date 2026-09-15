SET local check_function_bodies = off;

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
