-- Learner-controlled VM intent is durable and separate from provisioning.
-- Cleanup remains authoritative until a fenced worker confirms termination;
-- stop/restart requests never promote a generation by themselves.

create table private.assignment_vm_control_operations (
  control_operation_id uuid primary key default gen_random_uuid(),
  generation_id uuid not null,
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  instance_id uuid not null,
  instance_incarnation uuid not null,
  control_kind private.assignment_vm_control_kind not null,
  status private.assignment_vm_control_status not null default 'queued',
  successor_generation_id uuid,
  request_idempotency_key private.assignment_idempotency_key not null,
  worker_host_id uuid references private.worker_hosts (worker_host_id) on delete restrict,
  process_generation uuid,
  lease_token uuid,
  lease_expires_at timestamptz,
  attempt_count private.nonnegative_integer not null default 0,
  requested_at timestamptz not null default clock_timestamp(),
  last_enqueued_at timestamptz,
  claimed_at timestamptz,
  completed_at timestamptz,
  failed_at timestamptz,
  cancelled_at timestamptz,
  terminal_reason text,
  updated_at timestamptz not null default clock_timestamp(),
  constraint assignment_vm_control_instance_fkey foreign key (
    instance_id,
    instance_incarnation,
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ) references private.assignment_vm_instances (
    instance_id,
    instance_incarnation,
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ) on delete restrict,
  constraint assignment_vm_control_successor_generation_fkey foreign key (
    successor_generation_id
  ) references private.assignment_generations (generation_id) on delete restrict,
  constraint assignment_vm_control_successor_kind_check check (
    (control_kind = 'stop' and successor_generation_id is null)
    or (control_kind = 'restart' and successor_generation_id is not null)
  ),
  constraint assignment_vm_control_reason_check check (
    terminal_reason is null
    or (
      terminal_reason = btrim(terminal_reason)
      and char_length(terminal_reason) between 1 and 2000
    )
  ),
  constraint assignment_vm_control_lifecycle_check check (
    (
      status = 'queued'
      and worker_host_id is null
      and process_generation is null
      and lease_token is null
      and lease_expires_at is null
      and claimed_at is null
      and completed_at is null
      and failed_at is null
      and cancelled_at is null
      and terminal_reason is null
    )
    or (
      status = 'claimed'
      and worker_host_id is not null
      and process_generation is not null
      and lease_token is not null
      and lease_expires_at is not null
      and claimed_at is not null
      and completed_at is null
      and failed_at is null
      and cancelled_at is null
      and terminal_reason is null
    )
    or (
      status = 'completed'
      and completed_at is not null
      and failed_at is null
      and cancelled_at is null
      and terminal_reason is null
      and (
        (
          worker_host_id is null
          and process_generation is null
          and lease_token is null
          and lease_expires_at is null
          and claimed_at is null
        )
        or (
          worker_host_id is not null
          and process_generation is not null
          and lease_token is not null
          and lease_expires_at is not null
          and claimed_at is not null
        )
      )
    )
    or (
      status = 'failed'
      and worker_host_id is not null
      and process_generation is not null
      and lease_token is not null
      and lease_expires_at is not null
      and claimed_at is not null
      and completed_at is null
      and failed_at is not null
      and cancelled_at is null
      and terminal_reason is not null
    )
    or (
      status = 'cancelled'
      and terminal_reason is not null
      and completed_at is null
      and failed_at is null
      and cancelled_at is not null
      and (
        (
          worker_host_id is null
          and process_generation is null
          and lease_token is null
          and lease_expires_at is null
          and claimed_at is null
        )
        or (
          worker_host_id is not null
          and process_generation is not null
          and lease_token is not null
          and lease_expires_at is not null
          and claimed_at is not null
        )
      )
    )
  ),
  constraint assignment_vm_control_request_unique unique (
    profile_id,
    request_idempotency_key
  )
);

create index assignment_vm_control_instance_idx
  on private.assignment_vm_control_operations (
    instance_id,
    instance_incarnation,
    requested_at desc
  );
create index assignment_vm_control_worker_idx
  on private.assignment_vm_control_operations (
    worker_host_id,
    status,
    lease_expires_at
  );
create unique index assignment_vm_control_open_instance_uidx
  on private.assignment_vm_control_operations (instance_id, instance_incarnation)
  where status in ('queued', 'claimed');

create trigger assignment_vm_control_operations_set_updated_at
before update on private.assignment_vm_control_operations
for each row execute function private.set_updated_at();

create function private.cancel_assignment_vm_generation(
  p_generation_id uuid,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_reason text;
begin
  if p_generation_id is null or p_reason is null then
    raise sqlstate 'PT400' using message = 'vm_generation_cancellation_required';
  end if;

  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_vm_generation_cancellation_reason';
  end if;

  update private.assignment_generations as generation
  set slot = null,
      status = 'cancelled',
      cancelled_at = clock_timestamp(),
      terminal_reason = v_reason
  where generation.generation_id = p_generation_id
    and generation.backend = 'vm'
    and generation.slot = 'pending'
    and generation.status = 'pending';

  if not found then
    return;
  end if;

  update private.assignment_generation_operations as operation
  set status = 'cancelled',
      cancelled_at = clock_timestamp(),
      terminal_reason = v_reason
  where operation.generation_id = p_generation_id
    and operation.status in ('queued', 'claimed');
end
$function$;

create function private.assignment_vm_control_result(
  p_control_operation_id uuid,
  p_profile_id uuid
)
returns table (
  control_operation_id uuid,
  instance_id uuid,
  generation_id uuid,
  control_kind text,
  control_status text,
  successor_generation_id uuid,
  successor_generation_status text,
  instance_state text,
  desired_state text,
  observed_state text,
  cleanup_state text,
  requested_at timestamptz,
  completed_at timestamptz
)
language sql
stable
security definer
set search_path = ''
begin atomic
  select control.control_operation_id,
         control.instance_id,
         control.generation_id,
         control.control_kind::text,
         control.status::text,
         control.successor_generation_id,
         successor.status::text,
         instance.state::text,
         instance.desired_state::text,
         instance.observed_state::text,
         instance.cleanup_state::text,
         control.requested_at,
         control.completed_at
  from private.assignment_vm_control_operations as control
  join private.assignment_vm_instances as instance
    on instance.instance_id = control.instance_id
   and instance.instance_incarnation = control.instance_incarnation
   and instance.generation_id = control.generation_id
   and instance.profile_id = control.profile_id
   and instance.assignment_id = control.assignment_id
   and instance.course_id = control.course_id
  left join private.assignment_generations as successor
    on successor.generation_id = control.successor_generation_id
  where control.control_operation_id = p_control_operation_id
    and control.profile_id = p_profile_id;
end;

create function public.get_my_assignment_instance(
  p_instance_id uuid
)
returns table (
  instance_id uuid,
  assignment_id uuid,
  assignment_key text,
  assignment_version text,
  state text,
  desired_state text,
  observed_state text,
  cleanup_state text,
  authorized_at timestamptz,
  provisioning_deadline_at timestamptz,
  expires_at timestamptz,
  ready_at timestamptz,
  last_heartbeat_at timestamptz,
  stopped_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid;
begin
  if p_instance_id is null then
    raise sqlstate 'PT400' using message = 'instance_id_required';
  end if;

  v_profile_id := private.current_profile_id();

  return query
  select instance.instance_id,
         instance.assignment_id,
         assignment.assignment_key::text,
         version.assignment_version::text,
         instance.state::text,
         instance.desired_state::text,
         instance.observed_state::text,
         instance.cleanup_state::text,
         instance.authorized_at,
         instance.provisioning_deadline_at,
         instance.expires_at,
         instance.ready_at,
         instance.last_heartbeat_at,
         instance.stopped_at
  from private.assignment_vm_instances as instance
  join private.assignments as assignment
    on assignment.id = instance.assignment_id
   and assignment.course_id = instance.course_id
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
  join public.course_memberships as membership
    on membership.course_id = instance.course_id
   and membership.profile_id = instance.profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where instance.instance_id = p_instance_id
    and instance.profile_id = v_profile_id;

  if not found then
    raise sqlstate 'PT404' using message = 'vm_instance_not_found';
  end if;
end
$function$;

create function public.list_my_assignment_instances(
  p_offering_key text,
  p_assignment_key text default null
)
returns table (
  instance_id uuid,
  assignment_id uuid,
  assignment_key text,
  assignment_version text,
  state text,
  desired_state text,
  observed_state text,
  cleanup_state text,
  authorized_at timestamptz,
  provisioning_deadline_at timestamptz,
  expires_at timestamptz,
  ready_at timestamptz,
  last_heartbeat_at timestamptz,
  stopped_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid;
  v_course_id uuid;
  v_assignment_key private.assignment_key;
begin
  if p_offering_key is null then
    raise sqlstate 'PT400' using message = 'offering_key_required';
  end if;

  v_profile_id := private.current_profile_id();

  select course.id
  into v_course_id
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_assignment_key is not null then
    v_assignment_key := p_assignment_key::private.assignment_key;
  end if;

  return query
  select instance.instance_id,
         instance.assignment_id,
         assignment.assignment_key::text,
         version.assignment_version::text,
         instance.state::text,
         instance.desired_state::text,
         instance.observed_state::text,
         instance.cleanup_state::text,
         instance.authorized_at,
         instance.provisioning_deadline_at,
         instance.expires_at,
         instance.ready_at,
         instance.last_heartbeat_at,
         instance.stopped_at
  from private.assignment_vm_instances as instance
  join private.assignments as assignment
    on assignment.id = instance.assignment_id
   and assignment.course_id = instance.course_id
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
  where instance.profile_id = v_profile_id
    and instance.course_id = v_course_id
    and (
      v_assignment_key is null
      or assignment.assignment_key = v_assignment_key
    )
  order by instance.created_at desc, instance.instance_id;
end
$function$;

create function public.request_assignment_instance_stop(
  p_instance_id uuid,
  p_idempotency_key text
)
returns table (
  control_operation_id uuid,
  instance_id uuid,
  generation_id uuid,
  control_kind text,
  control_status text,
  successor_generation_id uuid,
  successor_generation_status text,
  instance_state text,
  desired_state text,
  observed_state text,
  cleanup_state text,
  requested_at timestamptz,
  completed_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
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

create function public.request_assignment_instance_restart(
  p_instance_id uuid,
  p_idempotency_key text
)
returns table (
  control_operation_id uuid,
  instance_id uuid,
  generation_id uuid,
  control_kind text,
  control_status text,
  successor_generation_id uuid,
  successor_generation_status text,
  instance_state text,
  desired_state text,
  observed_state text,
  cleanup_state text,
  requested_at timestamptz,
  completed_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.renew_assignment_vm_cleanup(
  p_control_operation_id uuid,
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
  v_control private.assignment_vm_control_operations%rowtype;
  v_lease_expires_at timestamptz;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_control_operations as target
  where target.control_operation_id = p_control_operation_id;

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

create function private.claim_assignment_vm_cleanup(
  p_control_operation_id uuid,
  p_process_generation uuid,
  p_lease_seconds integer default 300
)
returns table (
  control_operation_id uuid,
  instance_id uuid,
  generation_id uuid,
  control_kind text,
  instance_incarnation uuid,
  provider_instance_ref text,
  lease_token uuid,
  lease_expires_at timestamptz,
  process_generation uuid,
  successor_generation_id uuid
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_control_operations as target
  where target.control_operation_id = p_control_operation_id;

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

create function private.complete_assignment_vm_cleanup(
  p_control_operation_id uuid,
  p_lease_token uuid,
  p_instance_id uuid,
  p_instance_incarnation uuid
)
returns table (
  control_operation_id uuid,
  instance_id uuid,
  generation_id uuid,
  control_kind text,
  control_status text,
  instance_state text,
  cleanup_state text,
  successor_generation_id uuid
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_control_operations as target
  where target.control_operation_id = p_control_operation_id;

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

create function private.fail_assignment_vm_cleanup(
  p_control_operation_id uuid,
  p_lease_token uuid,
  p_instance_id uuid,
  p_instance_incarnation uuid,
  p_reason text
)
returns table (
  control_operation_id uuid,
  instance_id uuid,
  generation_id uuid,
  control_kind text,
  control_status text,
  instance_state text,
  cleanup_state text,
  successor_generation_id uuid
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
  v_reason text;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_control_operations as target
  where target.control_operation_id = p_control_operation_id;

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

comment on table private.assignment_vm_control_operations is
  'Durable learner VM stop/restart intents and fenced cleanup-worker outcomes.';
comment on function private.cancel_assignment_vm_generation(uuid, text) is
  'Cancel a pending VM successor and its unstarted work under a dominating stop intent.';
comment on function private.assignment_vm_control_result(uuid, uuid) is
  'Return the explicit learner-safe state of one authorized VM control operation.';
comment on function public.get_my_assignment_instance(uuid) is
  'Return one learner-owned VM instance without provider identifiers, tokens, or verifier data.';
comment on function public.list_my_assignment_instances(text, text) is
  'List learner-owned VM instance history for one active course offering.';
comment on function public.request_assignment_instance_stop(uuid, text) is
  'Persist learner stop intent, cancel pending VM successors, and enqueue fenced cleanup.';
comment on function public.request_assignment_instance_restart(uuid, text) is
  'Persist a replacement generation and cleanup intent without promoting it before readiness.';
comment on function private.renew_assignment_vm_cleanup(uuid, uuid, integer) is
  'Renew an active VM cleanup lease using the session-bound worker host.';
comment on function private.claim_assignment_vm_cleanup(uuid, uuid, integer) is
  'Claim one queued VM cleanup intent with host, process, and lease fencing.';
comment on function private.complete_assignment_vm_cleanup(uuid, uuid, uuid, uuid) is
  'Confirm provider termination and release the learner VM reservation.';
comment on function private.fail_assignment_vm_cleanup(uuid, uuid, uuid, uuid, text) is
  'Retain an unconfirmed VM resource reservation after cleanup failure.';
