SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION public.request_assignment_instance_restart (
  p_instance_id     uuid,
  p_idempotency_key text
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                text,
    control_status              text,
    successor_generation_id     uuid,
    successor_generation_status text,
    instance_state              text,
    desired_state               text,
    observed_state              text,
    cleanup_state               text,
    requested_at                timestamp with time zone,
    completed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_idempotency_key private.assignment_idempotency_key;
  v_instance private.assignment_vm_instances%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_existing_control private.assignment_vm_control_operations%rowtype;
  v_open_control private.assignment_vm_control_operations%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_assignment_version text;
  v_successor_generation_id uuid;
  v_successor_request_key private.assignment_idempotency_key;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_vm_instances as target
  where target.instance_id = p_instance_id;

  if p_instance_id is null then
    raise sqlstate 'PT400' using message = 'instance_id_required';
  end if;

  v_profile_id := private.current_profile_id();

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  join public.course_memberships as membership
    on membership.course_id = instance.course_id
   and membership.profile_id = instance.profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where instance.instance_id = p_instance_id
    and instance.profile_id = v_profile_id
  for update of instance;

  if not found then
    raise sqlstate 'PT404' using message = 'vm_instance_not_found';
  end if;

  if p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'idempotency_key_required';
  end if;
  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;

  select control.*
  into v_existing_control
  from private.assignment_vm_control_operations as control
  where control.profile_id = v_profile_id
    and control.request_idempotency_key = v_idempotency_key;
  -- Matching controls are protected by the course gate. A conflicting key may
  -- belong to another course: inspect it without taking an out-of-order lock.

  if found then
    if v_existing_control.instance_id <> v_instance.instance_id
      or v_existing_control.instance_incarnation <> v_instance.instance_incarnation
      or v_existing_control.control_kind <> 'restart'
    then
      raise sqlstate 'PT409' using message = 'vm_control_idempotency_conflict';
    end if;

    return query
    select *
    from private.assignment_vm_control_result(
      v_existing_control.control_operation_id,
      v_profile_id
    );
    return;
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_instance.generation_id
    and generation.profile_id = v_instance.profile_id
    and generation.assignment_id = v_instance.assignment_id
    and generation.course_id = v_instance.course_id
  for update;

  if not found
    or v_generation.status <> 'ready'
    or v_generation.slot <> 'current'
  then
    raise sqlstate 'PT409' using message = 'vm_instance_not_current';
  end if;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_profile_id
    and state.assignment_id = v_instance.assignment_id
    and state.course_id = v_instance.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  select control.*
  into v_open_control
  from private.assignment_vm_control_operations as control
  where control.instance_id = v_instance.instance_id
    and control.instance_incarnation = v_instance.instance_incarnation
    and control.status in ('queued', 'claimed')
  for update;

  if found then
    if v_open_control.control_kind = 'stop' then
      raise sqlstate 'PT409' using message = 'vm_stop_already_pending';
    end if;
    raise sqlstate 'PT409' using message = 'vm_restart_already_pending';
  end if;

  if v_instance.state not in ('running', 'unknown', 'stopped') then
    raise sqlstate 'PT409' using message = 'vm_cleanup_pending';
  end if;

  if exists (
    select 1
    from private.assignment_generations as pending_generation
    where pending_generation.profile_id = v_profile_id
      and pending_generation.backend = 'vm'
      and pending_generation.slot = 'pending'
  ) then
    raise sqlstate 'PT409' using message = 'vm_generation_already_pending';
  end if;

  select version.assignment_version::text
  into v_assignment_version
  from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id
    and version.assignment_definition_id = v_generation.assignment_definition_id
    and version.assignment_key = v_generation.assignment_key;

  v_successor_request_key := (
    'restart-' || pg_catalog.md5(
      v_idempotency_key::text || ':' || v_instance.instance_id::text
    )
  )::private.assignment_idempotency_key;

  select successor.generation_id
  into v_successor_generation_id
  from public.request_assignment_generation(
    v_instance.assignment_id,
    v_assignment_version,
    v_successor_request_key::text
  ) as successor;

  if v_instance.state <> 'stopped' then
    update private.assignment_vm_instances as instance
    set state = 'stopping',
        desired_state = 'stop_requested',
        observed_state = 'unknown',
        cleanup_state = 'pending'
    where instance.instance_id = v_instance.instance_id;

    insert into private.assignment_vm_control_operations (
      generation_id,
      profile_id,
      assignment_id,
      course_id,
      instance_id,
      instance_incarnation,
      control_kind,
      status,
      successor_generation_id,
      request_idempotency_key
    )
    values (
      v_instance.generation_id,
      v_instance.profile_id,
      v_instance.assignment_id,
      v_instance.course_id,
      v_instance.instance_id,
      v_instance.instance_incarnation,
      'restart',
      'queued',
      v_successor_generation_id,
      v_idempotency_key
    )
    returning * into v_control;

    perform private.send_work(
      'cleanup_vm',
      pg_catalog.jsonb_build_object(
        'queue_message_schema_version', 1,
        'control_operation_id', v_control.control_operation_id,
        'instance_id', v_control.instance_id,
        'instance_incarnation', v_control.instance_incarnation,
        'operation', 'cleanup_vm'
      )
    );
    update private.assignment_vm_control_operations as control
    set last_enqueued_at = clock_timestamp()
    where control.control_operation_id = v_control.control_operation_id;
  else
    insert into private.assignment_vm_control_operations (
      generation_id,
      profile_id,
      assignment_id,
      course_id,
      instance_id,
      instance_incarnation,
      control_kind,
      status,
      successor_generation_id,
      request_idempotency_key,
      completed_at
    )
    values (
      v_instance.generation_id,
      v_instance.profile_id,
      v_instance.assignment_id,
      v_instance.course_id,
      v_instance.instance_id,
      v_instance.instance_incarnation,
      'restart',
      'completed',
      v_successor_generation_id,
      v_idempotency_key,
      clock_timestamp()
    )
    returning * into v_control;
  end if;

  return query
  select *
  from private.assignment_vm_control_result(
    v_control.control_operation_id,
    v_profile_id
  );
end
$function$;

CREATE OR REPLACE FUNCTION public.request_assignment_instance_stop (
  p_instance_id     uuid,
  p_idempotency_key text
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                text,
    control_status              text,
    successor_generation_id     uuid,
    successor_generation_status text,
    instance_state              text,
    desired_state               text,
    observed_state              text,
    cleanup_state               text,
    requested_at                timestamp with time zone,
    completed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_idempotency_key private.assignment_idempotency_key;
  v_instance private.assignment_vm_instances%rowtype;
  v_existing_control private.assignment_vm_control_operations%rowtype;
  v_open_control private.assignment_vm_control_operations%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_pending_generation_id uuid;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_instances as target
  where target.instance_id = p_instance_id;

  if p_instance_id is null then
    raise sqlstate 'PT400' using message = 'instance_id_required';
  end if;

  v_profile_id := private.current_profile_id();

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  join public.course_memberships as membership
    on membership.course_id = instance.course_id
   and membership.profile_id = instance.profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where instance.instance_id = p_instance_id
    and instance.profile_id = v_profile_id
  for update of instance;

  if not found then
    raise sqlstate 'PT404' using message = 'vm_instance_not_found';
  end if;

  if p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'idempotency_key_required';
  end if;
  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;

  select control.*
  into v_existing_control
  from private.assignment_vm_control_operations as control
  where control.profile_id = v_profile_id
    and control.request_idempotency_key = v_idempotency_key;
  -- Matching controls are protected by the course gate. A conflicting key may
  -- belong to another course: inspect it without taking an out-of-order lock.

  if found then
    if v_existing_control.instance_id <> v_instance.instance_id
      or v_existing_control.instance_incarnation <> v_instance.instance_incarnation
      or v_existing_control.control_kind <> 'stop'
    then
      raise sqlstate 'PT409' using message = 'vm_control_idempotency_conflict';
    end if;

    return query
    select *
    from private.assignment_vm_control_result(
      v_existing_control.control_operation_id,
      v_profile_id
    );
    return;
  end if;

  perform 1
  from private.assignment_learner_states as state
  where state.profile_id = v_profile_id
    and state.assignment_id = v_instance.assignment_id
    and state.course_id = v_instance.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  select control.*
  into v_open_control
  from private.assignment_vm_control_operations as control
  where control.instance_id = v_instance.instance_id
    and control.instance_incarnation = v_instance.instance_incarnation
    and control.status in ('queued', 'claimed')
  for update;

  if found then
    if v_open_control.control_kind = 'stop' then
      raise sqlstate 'PT409' using message = 'vm_stop_already_pending';
    end if;

    perform private.cancel_assignment_vm_generation(
      v_open_control.successor_generation_id,
      'stop requested'
    );

    update private.assignment_vm_control_operations as control
    set status = 'cancelled',
        cancelled_at = clock_timestamp(),
        terminal_reason = 'superseded by stop request'
    where control.control_operation_id = v_open_control.control_operation_id
    returning control.* into v_open_control;
  end if;

  for v_pending_generation_id in
    select generation.generation_id
    from private.assignment_generations as generation
    where generation.profile_id = v_profile_id
      and generation.assignment_id = v_instance.assignment_id
      and generation.course_id = v_instance.course_id
      and generation.backend = 'vm'
      and generation.slot = 'pending'
    for update
  loop
    perform private.cancel_assignment_vm_generation(
      v_pending_generation_id,
      'stop requested'
    );
  end loop;

  if v_instance.state <> 'stopped' then
    update private.assignment_vm_instances as instance
    set state = 'stopping',
        desired_state = 'stop_requested',
        observed_state = 'unknown',
        cleanup_state = 'pending'
    where instance.instance_id = v_instance.instance_id;

    insert into private.assignment_vm_control_operations (
      generation_id,
      profile_id,
      assignment_id,
      course_id,
      instance_id,
      instance_incarnation,
      control_kind,
      status,
      request_idempotency_key
    )
    values (
      v_instance.generation_id,
      v_instance.profile_id,
      v_instance.assignment_id,
      v_instance.course_id,
      v_instance.instance_id,
      v_instance.instance_incarnation,
      'stop',
      'queued',
      v_idempotency_key
    )
    returning * into v_control;

    perform private.send_work(
      'cleanup_vm',
      pg_catalog.jsonb_build_object(
        'queue_message_schema_version', 1,
        'control_operation_id', v_control.control_operation_id,
        'instance_id', v_control.instance_id,
        'instance_incarnation', v_control.instance_incarnation,
        'operation', 'cleanup_vm'
      )
    );
    update private.assignment_vm_control_operations as control
    set last_enqueued_at = clock_timestamp()
    where control.control_operation_id = v_control.control_operation_id;
  else
    insert into private.assignment_vm_control_operations (
      generation_id,
      profile_id,
      assignment_id,
      course_id,
      instance_id,
      instance_incarnation,
      control_kind,
      status,
      request_idempotency_key,
      completed_at
    )
    values (
      v_instance.generation_id,
      v_instance.profile_id,
      v_instance.assignment_id,
      v_instance.course_id,
      v_instance.instance_id,
      v_instance.instance_incarnation,
      'stop',
      'completed',
      v_idempotency_key,
      clock_timestamp()
    )
    returning * into v_control;
  end if;

  return query
  select *
  from private.assignment_vm_control_result(
    v_control.control_operation_id,
    v_profile_id
  );
end
$function$;
