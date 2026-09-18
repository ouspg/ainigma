SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.assignment_queue_delivery (
  p_queue        text,
  p_operation_id uuid,
  p_action       text,
  p_visibility   integer DEFAULT 300
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_key text := case when p_queue = 'cleanup_vm' then 'control_operation_id' else 'operation_id' end;
  v_message_id bigint;
  v_found boolean := false;
begin
  if p_queue not in ('build_assignment_artifact', 'provision_vm', 'cleanup_vm')
    or p_action not in ('read', 'exists', 'renew', 'release', 'archive')
    or p_operation_id is null or p_visibility is null or p_visibility not between 1 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_queue_operation';
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then
    return false;
  end if;
  if p_action = 'read' then
    select msg.msg_id into v_message_id
    from pgmq.read(p_queue, p_visibility, 1, jsonb_build_object(v_key, p_operation_id)) as msg;
    return found;
  end if;
  for v_message_id in execute format(
    'select msg_id from pgmq.%I where message->>$1 = $2 order by msg_id', 'q_' || p_queue
  ) using v_key, p_operation_id::text loop
    v_found := true;
    if p_action = 'archive' then
      perform pgmq.archive(p_queue, v_message_id);
    elsif p_action = 'renew' then
      perform pgmq.set_vt(p_queue, v_message_id, p_visibility);
    elsif p_action = 'release' then
      perform pgmq.set_vt(p_queue, v_message_id, 0);
    end if;
  end loop;
  -- `release` makes a retry immediately visible.  Wake listeners after the
  -- visibility transition is part of the enclosing transaction; PostgreSQL
  -- emits the notification only if that transaction commits.
  if p_action = 'release' and v_found then
    perform pg_catalog.pg_notify(
      'ainigma_assignment_work',
      jsonb_build_object('queue', p_queue)::text
    );
  end if;
  return v_found;
end
$function$;

CREATE OR REPLACE FUNCTION private.claim_assignment_vm_cleanup (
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
  v_control private.assignment_vm_control_operations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_process_generation is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then raise sqlstate 'PT400' using message = 'invalid_vm_cleanup_claim'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  select control.* into v_control from private.assignment_vm_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'vm_control_operation_not_found'; end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.instance_id = v_control.instance_id and instance.instance_incarnation = v_control.instance_incarnation
    and instance.worker_host_id = v_worker_host_id for update;
  if not found then raise sqlstate 'PT403' using message = 'vm_cleanup_host_mismatch'; end if;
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
  then raise sqlstate 'PT409' using message = 'vm_cleanup_not_claimable'; end if;
  if v_instance.state = 'ready' and v_instance.expires_at > clock_timestamp() then
    raise sqlstate 'PT409' using message = 'vm_cleanup_not_due';
  end if;
  if v_instance.state not in ('ready', 'cleanup_pending') then
    raise sqlstate 'PT409' using message = 'vm_cleanup_not_claimable';
  end if;
  update private.assignment_vm_control_operations as control
  set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
      lease_token = gen_random_uuid(), lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = control.attempt_count + 1, claimed_at = clock_timestamp(),
      completed_at = null, cancelled_at = null, terminal_reason = null
  where control.control_operation_id = v_control.control_operation_id returning control.* into v_control;
  if v_instance.state = 'ready' then
    update private.assignment_vm_instances as instance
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

CREATE OR REPLACE FUNCTION private.claim_assignment_vm_provision (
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
  v_instance private.assignment_vm_instances%rowtype;
  v_capacity private.assignment_vm_capacity%rowtype;
  v_reserved_units bigint;
  v_provisioning_count bigint;
  v_deadline timestamptz;
  v_now timestamptz;
  v_expires_at timestamptz;
  v_lease_token uuid;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_process_generation is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then raise sqlstate 'PT400' using message = 'invalid_vm_provision_claim'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_operation.operation_kind <> 'provision_vm' then
    raise sqlstate 'PT403' using message = 'vm_provision_operation_required';
  end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.operation_id = v_operation.operation_id for update;

  if found then
    if v_instance.worker_host_id <> v_worker_host_id then
      raise sqlstate 'PT409' using message = 'vm_instance_host_conflict';
    end if;
    if v_instance.state <> 'provisioning' then
      raise sqlstate 'PT409' using message = 'vm_instance_state_conflict';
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
    update private.assignment_vm_instances as instance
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
  if not found or v_generation.backend <> 'vm' or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if not private.assignment_generation_vm_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'vm_generation_prerequisites_incomplete';
  end if;
  if not private.worker_supports_assignment_version(v_worker_host_id, v_generation.assignment_version_id) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;
  if exists (select 1 from private.assignment_vm_instances as instance
    where instance.profile_id = v_generation.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending')) then
    raise sqlstate 'PT409' using message = 'learner_vm_instance_exists';
  end if;
  insert into private.assignment_vm_capacity (capacity_key) values (true)
  on conflict (capacity_key) do nothing;
  select capacity.* into v_capacity from private.assignment_vm_capacity as capacity
  where capacity.capacity_key for update;
  select coalesce(sum(instance.resource_units), 0)::bigint,
    coalesce(sum(case when instance.state = 'provisioning' then 1 else 0 end), 0)::bigint
  into v_reserved_units, v_provisioning_count
  from private.assignment_vm_instances as instance
  where instance.state in ('provisioning', 'ready', 'cleanup_pending');
  if v_reserved_units + 1 > v_capacity.global_resource_limit then
    raise sqlstate 'PT409' using message = 'vm_capacity_unavailable';
  end if;
  if v_provisioning_count >= v_capacity.max_concurrent_provisioning then
    raise sqlstate 'PT409' using message = 'vm_provisioning_capacity_unavailable';
  end if;
  v_deadline := private.effective_assignment_deadline(v_generation.assignment_id, v_generation.course_id, v_generation.profile_id);
  if v_deadline is null or v_deadline <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'vm_execution_deadline_required';
  end if;
  v_now := clock_timestamp();
  v_expires_at := least(v_now + pg_catalog.make_interval(secs => v_capacity.max_lifetime_seconds),
    v_now + pg_catalog.make_interval(secs => v_capacity.max_absolute_lifetime_seconds), v_deadline);
  if v_expires_at <= v_now then raise sqlstate 'PT409' using message = 'vm_execution_window_closed'; end if;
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
  insert into private.assignment_vm_instances (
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

CREATE OR REPLACE FUNCTION private.claim_next_assignment_work (
  p_process_generation uuid,
  p_operation_kind     text,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    operation_id   uuid,
    operation_kind text,
    claim          jsonb
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts%rowtype;
  v_candidate record;
  v_claim jsonb;
begin
  if p_process_generation is null or p_operation_kind is null
    or p_operation_kind not in ('build_assignment_artifact', 'provision_vm', 'cleanup_vm')
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600 then
    raise sqlstate 'PT400' using message = 'invalid_assignment_delivery_request';
  end if;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  if not found or v_host.status <> 'active'
    or (p_operation_kind = 'build_assignment_artifact' and v_host.worker_kind <> 'artifact_builder')
    or (p_operation_kind <> 'build_assignment_artifact' and v_host.worker_kind <> 'vm_worker') then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  for v_candidate in
    select operation.operation_id as id, operation.course_id, operation.requested_at
    from private.assignment_generation_operations as operation
    join private.assignment_generations as generation using (generation_id)
    where p_operation_kind <> 'cleanup_vm'
      and operation.operation_kind::text = p_operation_kind
      and (operation.status = 'queued' or
        (operation.status = 'claimed' and (
          operation.lease_expires_at <= clock_timestamp()
          -- A new process generation on this *same host* fences its
          -- predecessor.  It may recover that predecessor's operation
          -- immediately; it never steals a live lease from another host.
          or (operation.worker_host_id = v_host.worker_host_id
              and operation.process_generation is distinct from p_process_generation)
        )))
      and generation.slot = 'pending' and generation.status = 'pending'
      and private.worker_supports_assignment_version(v_host.worker_host_id, generation.assignment_version_id)
    union all
    select control.control_operation_id, control.course_id, control.requested_at
    from private.assignment_vm_control_operations as control
    join private.assignment_vm_instances as instance
      on instance.instance_id = control.instance_id
     and instance.instance_incarnation = control.instance_incarnation
    where p_operation_kind = 'cleanup_vm' and instance.worker_host_id = v_host.worker_host_id
      and (control.status = 'queued' or
        (control.status = 'claimed' and (
          control.lease_expires_at <= clock_timestamp()
          or (control.worker_host_id = v_host.worker_host_id
              and control.process_generation is distinct from p_process_generation)
        )))
    order by requested_at, id
    limit 100
  loop
    begin
      perform 1 from public.courses where id = v_candidate.course_id for update skip locked;
      if not found then continue; end if;
      -- A new process generation has already fenced its predecessor in the
      -- domain rows. Release only that predecessor's PGMQ visibility before
      -- reading, so recovery is immediate instead of waiting for the old
      -- visibility timeout. A lease belonging to another host is never
      -- released here.
      if p_operation_kind = 'cleanup_vm' then
        if exists (
          select 1
          from private.assignment_vm_control_operations as control
          where control.control_operation_id = v_candidate.id
            and control.status = 'claimed'
            and control.worker_host_id = v_host.worker_host_id
            and control.process_generation is distinct from p_process_generation
        ) then
          perform private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'release');
        end if;
      elsif exists (
        select 1
        from private.assignment_generation_operations as operation
        where operation.operation_id = v_candidate.id
          and operation.status = 'claimed'
          and operation.worker_host_id = v_host.worker_host_id
          and operation.process_generation is distinct from p_process_generation
      ) then
        perform private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'release');
      end if;
      if not private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'read', p_lease_seconds) then
        continue;
      end if;
      if p_operation_kind = 'build_assignment_artifact' then
        select to_jsonb(result) into v_claim
        from private.claim_assignment_artifact_build(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      elsif p_operation_kind = 'provision_vm' then
        select to_jsonb(result) into v_claim
        from private.claim_assignment_vm_provision(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      else
        select to_jsonb(result) into v_claim
        from private.claim_assignment_vm_cleanup(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      end if;
      return query select v_candidate.id, p_operation_kind, v_claim;
      return;
    exception when sqlstate 'PT409' or sqlstate 'PT403' then
      -- Capacity/authorization may change between discovery and claim. The
      -- subtransaction rolls back visibility as well as partial reservations.
      continue;
    end;
  end loop;
end
$function$;

CREATE OR REPLACE FUNCTION private.send_work (
  p_queue         text,
  p_message       jsonb,
  p_delay_seconds integer DEFAULT 0
)
  RETURNS bigint
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_message_id bigint;
begin
  if p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_work_delay';
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('queue:' || p_queue, 0));
    perform pgmq.create(p_queue);
  end if;
  v_message_id := pgmq.send(p_queue, p_message, p_delay_seconds);
  -- A notification is only a wake-up hint.  The committed PGMQ message and
  -- fenced domain claim remain the source of truth, including after a missed
  -- notification or listener reconnect.
  perform pg_catalog.pg_notify(
    'ainigma_assignment_work',
    jsonb_build_object('queue', p_queue)::text
  );
  return v_message_id;
end
$function$;

COMMENT ON FUNCTION "private"."start_worker_process"(uuid) IS 'Install a host-local process fencing epoch. This is not a health lease: a newer epoch fences and may recover only that host''s in-flight work; per-operation leases remain authoritative.';
