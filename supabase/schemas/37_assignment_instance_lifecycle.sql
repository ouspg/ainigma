-- Cleanup is also an event. A scheduled queue delivery carries expiry; an
-- explicit stop, restart, revocation, or failed provision releases it early.

create table private.assignment_instance_control_operations (
  control_operation_id uuid primary key default gen_random_uuid(),
  generation_id uuid not null,
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  instance_id uuid not null,
  instance_incarnation uuid not null,
  control_kind private.assignment_instance_control_kind not null,
  status private.assignment_instance_control_status not null default 'queued',
  successor_generation_id uuid,
  request_idempotency_key private.assignment_idempotency_key not null,
  worker_host_id uuid references private.worker_hosts (worker_host_id) on delete restrict,
  process_generation uuid,
  lease_token uuid,
  lease_expires_at timestamptz,
  attempt_count private.nonnegative_integer not null default 0,
  requested_at timestamptz not null default clock_timestamp(),
  claimed_at timestamptz,
  completed_at timestamptz,
  cancelled_at timestamptz,
  terminal_reason text,
  updated_at timestamptz not null default clock_timestamp(),
  constraint assignment_instance_control_instance_fkey foreign key (
    instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id
  ) references private.assignment_instances (
    instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id
  ) on delete restrict,
  constraint assignment_instance_control_successor_generation_fkey foreign key (
    successor_generation_id
  ) references private.assignment_generations (generation_id) on delete restrict,
  constraint assignment_instance_control_successor_kind_check check (
    (control_kind = 'stop' and successor_generation_id is null)
    or (control_kind = 'restart' and successor_generation_id is not null)
  ),
  constraint assignment_instance_control_reason_check check (
    terminal_reason is null or (
      terminal_reason = btrim(terminal_reason)
      and char_length(terminal_reason) between 1 and 2000
    )
  ),
  constraint assignment_instance_control_lifecycle_check check (
    (status = 'queued' and worker_host_id is null and process_generation is null
      and lease_token is null and lease_expires_at is null and claimed_at is null
      and completed_at is null and cancelled_at is null and terminal_reason is null)
    or (status = 'claimed' and worker_host_id is not null and process_generation is not null
      and lease_token is not null and lease_expires_at is not null and claimed_at is not null
      and completed_at is null and cancelled_at is null and terminal_reason is null)
    or (status = 'completed' and completed_at is not null
      and cancelled_at is null and terminal_reason is null)
    or (status = 'cancelled' and cancelled_at is not null and completed_at is null
      and terminal_reason is not null)
  ),
  constraint assignment_instance_control_request_unique unique (profile_id, request_idempotency_key)
);

create index assignment_instance_control_instance_idx
  on private.assignment_instance_control_operations (instance_id, instance_incarnation, requested_at desc);
create index assignment_instance_control_worker_idx
  on private.assignment_instance_control_operations (worker_host_id, status, lease_expires_at);
create unique index assignment_instance_control_open_instance_uidx
  on private.assignment_instance_control_operations (instance_id, instance_incarnation)
  where status in ('queued', 'claimed');

create trigger assignment_instance_control_operations_set_updated_at
before update on private.assignment_instance_control_operations
for each row execute function private.set_updated_at();

create function private.cancel_assignment_instance_generation(
  p_generation_id uuid,
  p_reason text
)
returns void language plpgsql security definer set search_path = '' as $function$
declare v_reason text;
begin
  if p_generation_id is null or p_reason is null then
    raise sqlstate 'PT400' using message = 'instance_generation_cancellation_required';
  end if;
  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_instance_generation_cancellation_reason';
  end if;
  update private.assignment_generations as generation
  set slot = null, status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = v_reason
  where generation.generation_id = p_generation_id and generation.backend = 'instance'
    and generation.slot = 'pending' and generation.status = 'pending';
  if found then
    update private.assignment_generation_operations as operation
    set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = v_reason
    where operation.generation_id = p_generation_id and operation.status in ('queued', 'claimed');
  end if;
end
$function$;

create function private.assignment_instance_control_result(
  p_control_operation_id uuid,
  p_profile_id uuid
)
returns table (
  control_operation_id uuid,
  instance_id uuid,
  generation_id uuid,
  control_kind private.assignment_instance_control_kind,
  control_status private.assignment_instance_control_status,
  successor_generation_id uuid,
  successor_generation_status private.assignment_generation_status,
  instance_state private.assignment_instance_state,
  requested_at timestamptz,
  completed_at timestamptz
)
language sql stable security definer set search_path = '' begin atomic
  select control.control_operation_id, control.instance_id, control.generation_id,
    control.control_kind, control.status, control.successor_generation_id,
    successor.status, instance.state, control.requested_at, control.completed_at
  from private.assignment_instance_control_operations as control
  join private.assignment_instances as instance
    on instance.instance_id = control.instance_id
   and instance.instance_incarnation = control.instance_incarnation
  left join private.assignment_generations as successor
    on successor.generation_id = control.successor_generation_id
  where control.control_operation_id = p_control_operation_id
    and control.profile_id = p_profile_id;
end;

-- This helper owns the queue-side part of cleanup intent. It is deliberately
-- idempotent: a second event releases an existing delayed message instead of
-- creating a duplicate physical destroy request.
create function private.emit_assignment_instance_cleanup(
  p_control_operation_id uuid,
  p_delay_seconds integer default 0
)
returns void language plpgsql security definer set search_path = '' as $function$
declare v_control private.assignment_instance_control_operations%rowtype;
begin
  if p_control_operation_id is null or p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_delivery';
  end if;
  select control.* into v_control from private.assignment_instance_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found or v_control.status not in ('queued', 'claimed') then return; end if;
  if not private.assignment_queue_delivery('cleanup_instance', v_control.control_operation_id, 'exists') then
    perform private.send_work('cleanup_instance', pg_catalog.jsonb_build_object(
      'queue_message_schema_version', 1,
      'control_operation_id', v_control.control_operation_id,
      'instance_id', v_control.instance_id,
      'instance_incarnation', v_control.instance_incarnation,
      'operation', 'cleanup_instance'
    ), p_delay_seconds);
  elsif p_delay_seconds = 0 and v_control.status = 'queued' then
    perform private.assignment_queue_delivery('cleanup_instance', v_control.control_operation_id, 'release');
  elsif p_delay_seconds > 0 and v_control.status = 'queued' then
    perform private.assignment_queue_delivery(
      'cleanup_instance', v_control.control_operation_id, 'renew',
      least(3600, greatest(1, p_delay_seconds))
    );
  end if;
end
$function$;

create function private.ensure_assignment_instance_cleanup(
  p_instance_id uuid,
  p_delay_seconds integer default 0
)
returns uuid language plpgsql security definer set search_path = '' as $function$
declare
  v_instance private.assignment_instances%rowtype;
  v_control private.assignment_instance_control_operations%rowtype;
  v_key private.assignment_idempotency_key;
begin
  if p_instance_id is null or p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_request';
  end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = p_instance_id for update;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
  select control.* into v_control from private.assignment_instance_control_operations as control
  where control.instance_id = v_instance.instance_id
    and control.instance_incarnation = v_instance.instance_incarnation
    and control.status in ('queued', 'claimed')
  for update;
  if found then
    perform private.emit_assignment_instance_cleanup(v_control.control_operation_id, p_delay_seconds);
    return v_control.control_operation_id;
  end if;
  v_key := ('cleanup-' || pg_catalog.md5(
    v_instance.instance_id::text || ':' || v_instance.instance_incarnation::text
  ))::private.assignment_idempotency_key;
  insert into private.assignment_instance_control_operations (
    generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
    control_kind, status, request_idempotency_key
  ) values (
    v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
    v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'queued', v_key
  ) returning * into v_control;
  perform private.emit_assignment_instance_cleanup(v_control.control_operation_id, p_delay_seconds);
  return v_control.control_operation_id;
end
$function$;

create function private.schedule_assignment_instance_cleanup()
returns trigger language plpgsql security definer set search_path = '' as $function$
declare
  v_delay_seconds integer;
  v_effective_deadline timestamptz;
begin
  if new.state = 'ready' and old.state is distinct from 'ready' then
    v_effective_deadline := private.effective_assignment_deadline(
      new.assignment_id, new.course_id, new.profile_id
    );
    v_delay_seconds := greatest(1, ceil(extract(epoch from
      least(new.expires_at, coalesce(v_effective_deadline, new.expires_at))
      - clock_timestamp()
    ))::integer);
    perform private.ensure_assignment_instance_cleanup(new.instance_id, v_delay_seconds);
  elsif new.state = 'cleanup_pending' and old.state is distinct from 'cleanup_pending' then
    perform private.ensure_assignment_instance_cleanup(new.instance_id, 0);
  end if;
  return new;
end
$function$;

create trigger assignment_instances_schedule_cleanup
after update of state on private.assignment_instances
for each row execute function private.schedule_assignment_instance_cleanup();

create function public.get_my_assignment_instance(p_instance_id uuid)
returns table (
  instance_id uuid, assignment_id uuid, assignment_key text, assignment_version text,
  state private.assignment_instance_state,
  authorized_at timestamptz, provisioning_deadline_at timestamptz,
  expires_at timestamptz, ready_at timestamptz, stopped_at timestamptz,
  connection_protocol text, connection_host text, connection_port integer
)
language plpgsql security definer set search_path = '' as $function$
declare v_profile_id uuid;
begin
  if p_instance_id is null then raise sqlstate 'PT400' using message = 'instance_id_required'; end if;
  v_profile_id := private.current_profile_id();
  return query
  select instance.instance_id, instance.assignment_id, assignment.assignment_key::text,
    version.assignment_version::text, instance.state, instance.authorized_at,
    instance.provisioning_deadline_at, instance.expires_at, instance.ready_at, instance.stopped_at,
    instance.connection_protocol, instance.connection_host, instance.connection_port
  from private.assignment_instances as instance
  join private.assignments as assignment on assignment.id = instance.assignment_id and assignment.course_id = instance.course_id
  join private.assignment_versions as version on version.id = assignment.assignment_version_id
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
end
$function$;

create function public.list_my_assignment_instances(
  p_course_route_key text,
  p_assignment_key text default null
)
returns table (
  instance_id uuid, assignment_id uuid, assignment_key text, assignment_version text,
  state private.assignment_instance_state,
  authorized_at timestamptz, provisioning_deadline_at timestamptz,
  expires_at timestamptz, ready_at timestamptz, stopped_at timestamptz,
  connection_protocol text, connection_host text, connection_port integer
)
language plpgsql security definer set search_path = '' as $function$
declare v_profile_id uuid; v_course_id uuid; v_assignment_key private.assignment_key;
begin
  if p_course_route_key is null then raise sqlstate 'PT400' using message = 'offering_key_required'; end if;
  v_profile_id := private.current_profile_id();
  select course.id into v_course_id from public.courses as course
  join public.course_memberships as membership on membership.course_id = course.id
    and membership.profile_id = v_profile_id and membership.role = 'learner' and membership.status = 'active'
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;
  if not found then raise sqlstate 'PT404' using message = 'course_not_found'; end if;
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

create function public.request_assignment_instance_stop(
  p_instance_id uuid,
  p_idempotency_key text
)
returns table (
  control_operation_id uuid, instance_id uuid, generation_id uuid,
  control_kind private.assignment_instance_control_kind,
  control_status private.assignment_instance_control_status,
  successor_generation_id uuid,
  successor_generation_status private.assignment_generation_status,
  instance_state private.assignment_instance_state,
  requested_at timestamptz, completed_at timestamptz
)
language plpgsql security definer set search_path = '' as $function$
declare
  v_profile_id uuid;
  v_key private.assignment_idempotency_key;
  v_instance private.assignment_instances%rowtype;
  v_control private.assignment_instance_control_operations%rowtype;
  v_existing private.assignment_instance_control_operations%rowtype;
  v_pending_generation_id uuid;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_instances as target where target.instance_id = p_instance_id;
  if p_instance_id is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'instance_stop_request_required';
  end if;
  v_profile_id := private.current_profile_id();
  v_key := p_idempotency_key::private.assignment_idempotency_key;
  select instance.* into v_instance from private.assignment_instances as instance
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id for update of instance;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
  select control.* into v_existing from private.assignment_instance_control_operations as control
  where control.profile_id = v_profile_id and control.request_idempotency_key = v_key;
  if found then
    if v_existing.instance_id <> v_instance.instance_id or v_existing.control_kind <> 'stop' then
      raise sqlstate 'PT409' using message = 'instance_control_idempotency_conflict';
    end if;
    return query select * from private.assignment_instance_control_result(v_existing.control_operation_id, v_profile_id);
    return;
  end if;
  for v_pending_generation_id in select generation.generation_id from private.assignment_generations as generation
    where generation.profile_id = v_profile_id and generation.assignment_id = v_instance.assignment_id
      and generation.course_id = v_instance.course_id and generation.backend = 'instance'
      and generation.slot = 'pending' for update
  loop perform private.cancel_assignment_instance_generation(v_pending_generation_id, 'stop requested'); end loop;
  if v_instance.state = 'stopped' then
    insert into private.assignment_instance_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, request_idempotency_key, completed_at
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'completed', v_key, clock_timestamp()
    ) returning * into v_control;
  else
    for v_existing in select control.* from private.assignment_instance_control_operations as control
      where control.instance_id = v_instance.instance_id and control.instance_incarnation = v_instance.instance_incarnation
        and control.status in ('queued', 'claimed') for update
    loop
      if v_existing.successor_generation_id is not null then
        perform private.cancel_assignment_instance_generation(v_existing.successor_generation_id, 'superseded by stop request');
      end if;
      update private.assignment_instance_control_operations as control
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'superseded by stop request'
      where control.control_operation_id = v_existing.control_operation_id;
    end loop;
    insert into private.assignment_instance_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, request_idempotency_key
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'queued', v_key
    ) returning * into v_control;
    update private.assignment_instances as instance
    set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id;
    perform private.emit_assignment_instance_cleanup(v_control.control_operation_id, 0);
  end if;
  return query select * from private.assignment_instance_control_result(v_control.control_operation_id, v_profile_id);
end
$function$;

create function public.request_assignment_instance_restart(
  p_instance_id uuid,
  p_idempotency_key text
)
returns table (
  control_operation_id uuid, instance_id uuid, generation_id uuid,
  control_kind private.assignment_instance_control_kind,
  control_status private.assignment_instance_control_status,
  successor_generation_id uuid,
  successor_generation_status private.assignment_generation_status,
  instance_state private.assignment_instance_state,
  requested_at timestamptz, completed_at timestamptz
)
language plpgsql security definer set search_path = '' as $function$
declare
  v_profile_id uuid;
  v_key private.assignment_idempotency_key;
  v_instance private.assignment_instances%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_control private.assignment_instance_control_operations%rowtype;
  v_existing private.assignment_instance_control_operations%rowtype;
  v_version text;
  v_successor_generation_id uuid;
  v_successor_key private.assignment_idempotency_key;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_instances as target where target.instance_id = p_instance_id;
  if p_instance_id is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'instance_restart_request_required';
  end if;
  v_profile_id := private.current_profile_id();
  v_key := p_idempotency_key::private.assignment_idempotency_key;
  select instance.* into v_instance from private.assignment_instances as instance
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id for update of instance;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
  select control.* into v_existing from private.assignment_instance_control_operations as control
  where control.profile_id = v_profile_id and control.request_idempotency_key = v_key;
  if found then
    if v_existing.instance_id <> v_instance.instance_id or v_existing.control_kind <> 'restart' then
      raise sqlstate 'PT409' using message = 'instance_control_idempotency_conflict';
    end if;
    return query select * from private.assignment_instance_control_result(v_existing.control_operation_id, v_profile_id);
    return;
  end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_instance.generation_id for update;
  if not found or v_generation.status <> 'ready' or v_generation.slot <> 'current' then
    raise sqlstate 'PT409' using message = 'instance_instance_not_current';
  end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_profile_id and state.assignment_id = v_instance.assignment_id
    and state.course_id = v_instance.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  if v_instance.state = 'cleanup_pending' then
    raise sqlstate 'PT409' using message = 'instance_cleanup_pending';
  end if;
  if exists (select 1 from private.assignment_generations as generation
    where generation.profile_id = v_profile_id and generation.backend = 'instance' and generation.slot = 'pending') then
    raise sqlstate 'PT409' using message = 'instance_generation_already_pending';
  end if;
  select version.assignment_version::text into v_version from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id;
  v_successor_key := ('restart-' || pg_catalog.md5(v_key::text || ':' || v_instance.instance_id::text))::private.assignment_idempotency_key;
  select successor.generation_id into v_successor_generation_id
  from public.request_assignment_generation(v_instance.assignment_id, v_version, v_successor_key::text) as successor;
  if v_instance.state = 'stopped' then
    insert into private.assignment_instance_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, successor_generation_id, request_idempotency_key, completed_at
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'restart', 'completed',
      v_successor_generation_id, v_key, clock_timestamp()
    ) returning * into v_control;
  else
    for v_existing in select control.* from private.assignment_instance_control_operations as control
      where control.instance_id = v_instance.instance_id and control.instance_incarnation = v_instance.instance_incarnation
        and control.status in ('queued', 'claimed') for update
    loop
      update private.assignment_instance_control_operations as control
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'superseded by restart request'
      where control.control_operation_id = v_existing.control_operation_id;
    end loop;
    insert into private.assignment_instance_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, successor_generation_id, request_idempotency_key
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'restart', 'queued',
      v_successor_generation_id, v_key
    ) returning * into v_control;
    update private.assignment_instances as instance set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id;
    perform private.emit_assignment_instance_cleanup(v_control.control_operation_id, 0);
  end if;
  return query select * from private.assignment_instance_control_result(v_control.control_operation_id, v_profile_id);
end
$function$;

create function private.renew_assignment_instance_cleanup(
  p_control_operation_id uuid,
  p_lease_token uuid,
  p_lease_seconds integer default 300
)
returns timestamptz language plpgsql security definer set search_path = '' as $function$
declare v_worker_host_id uuid; v_host private.worker_hosts%rowtype; v_expires_at timestamptz;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_instance_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_lease_token is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_renewal'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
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

create function private.claim_assignment_instance_cleanup(
  p_control_operation_id uuid,
  p_process_generation uuid,
  p_lease_seconds integer default 300
)
returns table (
  control_operation_id uuid, generation_id uuid, instance_id uuid, instance_incarnation uuid,
  lease_token uuid, lease_expires_at timestamptz, process_generation uuid,
  control_kind text, successor_generation_id uuid
)
language plpgsql security definer set search_path = '' as $function$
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
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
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

create function private.complete_assignment_instance_cleanup(
  p_control_operation_id uuid,
  p_lease_token uuid,
  p_instance_id uuid,
  p_instance_incarnation uuid
)
returns table (
  control_operation_id uuid, instance_id uuid, generation_id uuid, control_kind text,
  control_status text, instance_state text, successor_generation_id uuid
)
language plpgsql security definer set search_path = '' as $function$
declare
  v_worker_host_id uuid; v_host private.worker_hosts%rowtype;
  v_control private.assignment_instance_control_operations%rowtype;
  v_instance private.assignment_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_instance_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_lease_token is null or p_instance_id is null or p_instance_incarnation is null
  then raise sqlstate 'PT400' using message = 'instance_cleanup_completion_required'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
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

-- Revocation is a synchronous domain event. Its cleanup delivery is durable
-- even when the worker is offline; the PGMQ visibility timeout handles retry.
create function private.revoke_assignment_execution()
returns trigger language plpgsql security definer set search_path = '' as $function$
begin
  if old.role = 'learner' and old.status = 'active'
    and (new.role <> 'learner' or new.status <> 'active')
  then
    perform private.lock_assignment_execution(new.course_id, new.profile_id, false);
    with cancelled as (
      update private.assignment_generations as generation
      set slot = null, status = 'cancelled', cancelled_at = clock_timestamp(),
          terminal_reason = 'assignment membership revoked'
      where generation.course_id = new.course_id and generation.profile_id = new.profile_id
        and generation.slot = 'pending'
      returning generation.generation_id
    )
    update private.assignment_generation_operations as operation
    set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'assignment membership revoked'
    where operation.generation_id in (select generation_id from cancelled)
      and operation.status in ('queued', 'claimed');
    update private.assignment_instances as instance
    set state = 'cleanup_pending', failure_reason = 'assignment membership revoked'
    where instance.course_id = new.course_id and instance.profile_id = new.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending');
  end if;
  return new;
end
$function$;

create trigger course_memberships_revoke_assignment_execution
after update of role, status on public.course_memberships
for each row execute function private.revoke_assignment_execution();

comment on table private.assignment_instance_control_operations is
  'Durable stop/restart requests and fenced cleanup outcomes.';
comment on function private.emit_assignment_instance_cleanup(uuid, integer) is
  'Create or release exactly one PGMQ cleanup delivery for one control operation.';
comment on function private.ensure_assignment_instance_cleanup(uuid, integer) is
  'Persist one idempotent automatic cleanup control and its delayed PGMQ delivery.';
comment on function private.schedule_assignment_instance_cleanup() is
  'Schedule expiry cleanup or immediately release cleanup after an explicit event.';
comment on function public.get_my_assignment_instance(uuid) is
  'Return one authorized instance record and a non-secret connection descriptor.';
comment on function public.list_my_assignment_instances(text, text) is
  'List learner-owned instance records and their non-secret connection descriptors.';
comment on function public.request_assignment_instance_stop(uuid, text) is
  'Persist an immediate stop event and release any scheduled cleanup delivery.';
comment on function public.request_assignment_instance_restart(uuid, text) is
  'Persist a replacement generation and an immediate cleanup event.';
comment on function private.renew_assignment_instance_cleanup(uuid, uuid, integer) is
  'Renew a running cleanup operation lease; this is not instance health reporting.';
comment on function private.claim_assignment_instance_cleanup(uuid, uuid, integer) is
  'Claim one cleanup event on the worker that owns the resource.';
comment on function private.complete_assignment_instance_cleanup(uuid, uuid, uuid, uuid) is
  'Commit idempotent instance destruction; an already-missing instance is a worker success.';
