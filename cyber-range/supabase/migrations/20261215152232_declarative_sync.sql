SET local check_function_bodies = off;

DROP FUNCTION "private"."range_manifest_registered"(text, text);

DROP FUNCTION "private"."range_worker_recent"(timestamp WITH time zone);

CREATE OR REPLACE FUNCTION private.claim_next_task_work (
  p_process_generation uuid,
  p_operation_kind     text,
  p_lease_seconds      integer DEFAULT 300,
  p_buildable          jsonb   DEFAULT NULL::jsonb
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
    or p_operation_kind not in ('build_task_artifact', 'provision_instance', 'cleanup_instance')
    or not private.valid_worker_lease_seconds(p_lease_seconds)
    or (case when p_operation_kind = 'build_task_artifact'
      then not private.valid_task_buildable(p_buildable)
      else p_buildable is not null end) then
    raise sqlstate 'PT400' using message = 'invalid_task_delivery_request';
  end if;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  if not found or v_host.status <> 'active'
    or (p_operation_kind = 'build_task_artifact' and v_host.worker_kind <> 'artifact_builder')
    or (p_operation_kind <> 'build_task_artifact' and v_host.worker_kind <> 'instance_worker') then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  -- A static-only contract has no builds. Its authenticated poll can finish
  -- without scanning the queue or taking a lease.
  if p_buildable = '[]'::jsonb then
    return;
  end if;

  for v_candidate in
    select operation.operation_id as id, operation.offering_id, operation.profile_id,
      operation.requested_at
    from private.task_generation_operations as operation
    join private.task_generations as generation using (generation_id)
    where p_operation_kind <> 'cleanup_instance'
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
      and (
        p_operation_kind <> 'provision_instance'
        or (private.instance_worker_serves_generation(v_host.worker_host_id, generation.generation_id)
          and (operation.status = 'claimed' or not exists (select from private.managed_participants m
            where m.profile_id = generation.profile_id)
            or private.worker_route_ready(v_host.worker_host_id)))
      )
      and private.worker_supports_task_version(v_host.worker_host_id, generation.task_version_id)
      and (
        p_operation_kind <> 'build_task_artifact'
        or (private.worker_builds_release(v_host.worker_host_id, generation.track_release_id)
          and not exists (select 1 from private.managed_participants m
            where m.profile_id = generation.profile_id and m.deadline <= statement_timestamp())
          and case when not exists (select 1 from private.worker_release_registrations b
            where b.worker_host_id = v_host.worker_host_id and b.process_generation = p_process_generation) then
            private.task_version_buildable(generation.task_version_id, p_buildable)
          else exists (
            select 1 from private.task_versions v
            where v.id = generation.task_version_id and p_buildable @> jsonb_build_array(
              jsonb_build_object('track_key', v.track_key, 'task_key', v.task_key, 'version', v.task_version))
          ) end)
      )
    union all
    select control.control_operation_id, control.offering_id, control.profile_id,
      control.requested_at
    from private.task_instance_control_operations as control
    join private.task_instances as instance
      on instance.instance_id = control.instance_id
     and instance.instance_incarnation = control.instance_incarnation
    where p_operation_kind = 'cleanup_instance' and instance.worker_host_id = v_host.worker_host_id
      and private.instance_worker_serves_generation(v_host.worker_host_id, instance.generation_id)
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
      -- A busy participant is skipped, not waited for: the loop takes participants in
      -- delivery order, not lock order, so it never waits for one while it
      -- may hold another.
      if not private.try_lock_participant(v_candidate.offering_id, v_candidate.profile_id) then
        continue;
      end if;
      -- A new process generation has already fenced its predecessor in the
      -- domain rows. Release only that predecessor's PGMQ visibility before
      -- reading, so recovery is immediate instead of waiting for the old
      -- visibility timeout. A lease belonging to another host is never
      -- released here.
      if p_operation_kind = 'cleanup_instance' then
        if exists (
          select 1
          from private.task_instance_control_operations as control
          where control.control_operation_id = v_candidate.id
            and control.status = 'claimed'
            and control.worker_host_id = v_host.worker_host_id
            and control.process_generation is distinct from p_process_generation
        ) then
          perform private.task_queue_delivery(p_operation_kind, v_candidate.id, 'release');
        end if;
      elsif exists (
        select 1
        from private.task_generation_operations as operation
        where operation.operation_id = v_candidate.id
          and operation.status = 'claimed'
          and operation.worker_host_id = v_host.worker_host_id
          and operation.process_generation is distinct from p_process_generation
      ) then
        perform private.task_queue_delivery(p_operation_kind, v_candidate.id, 'release');
      end if;
      if not private.task_queue_delivery(p_operation_kind, v_candidate.id, 'read', p_lease_seconds) then
        continue;
      end if;
      if p_operation_kind = 'build_task_artifact' then
        select to_jsonb(result) into v_claim
        from private.claim_task_artifact_build(v_candidate.id, p_process_generation, p_lease_seconds) as result;
        -- One managed profile per run. Replacement builds need the same flag
        -- scope while normal teaching generations retain generation scope.
        if exists (select 1 from private.managed_participants as participant
                   where participant.profile_id = v_candidate.profile_id
                     and participant.offering_id = v_candidate.offering_id) then
          v_claim := v_claim || jsonb_build_object('managed_profile_id', v_candidate.profile_id);
        end if;
      elsif p_operation_kind = 'provision_instance' then
        select to_jsonb(result) into v_claim
        from private.claim_task_instance_provision(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      else
        select to_jsonb(result) into v_claim
        from private.claim_task_instance_cleanup(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      end if;
      if v_claim is null then
        continue;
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
  if exists (select from private.managed_participants m where m.profile_id = v_generation.profile_id)
    and not private.worker_route_ready(v_worker_host_id)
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
  v_expires_at := least(v_now + pg_catalog.make_interval(secs => v_capacity.max_lifetime_seconds),
    v_now + pg_catalog.make_interval(secs => v_capacity.max_absolute_lifetime_seconds), v_deadline);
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

CREATE OR REPLACE FUNCTION private.claim_worker_ingress_session (
  p_session_id         uuid,
  p_process_generation uuid
)
  RETURNS TABLE (
    claimed                   boolean,
    result_code               text,
    instance_id               uuid,
    instance_incarnation      uuid,
    service_name              text,
    hard_deadline_at          timestamp with time zone,
    idle_timeout_seconds      integer,
    max_input_bytes           bigint,
    max_output_bytes          bigint,
    worker_lease_expires_at   timestamp with time zone,
    expected_ingress_peer_uid bigint,
    managed_image_digest      text,
    managed_deadline_epoch    bigint
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz;
  v_worker private.worker_hosts%rowtype;
  v_session private.ingress_sessions%rowtype;
  v_instance private.task_instances%rowtype;
  v_route record;
begin
  if p_session_id is null or p_process_generation is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_session_claim';
  end if;
  select host.* into v_worker from private.worker_hosts as host
  where host.worker_host_id = private.current_worker_host_id();
  if not found or v_worker.status <> 'active' or v_worker.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_worker.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  select session.* into v_session
  from private.ingress_sessions as session
  where session.session_id = p_session_id;
  if not found then
    raise sqlstate 'PT404' using message = 'ingress_session_not_found';
  end if;
  perform private.lock_participant(v_session.offering_id, v_session.profile_id);
  select session.* into strict v_session
  from private.ingress_sessions as session
  where session.session_id = p_session_id for update;
  if v_session.worker_host_id <> v_worker.worker_host_id then
    raise sqlstate 'PT403' using message = 'ingress_session_worker_mismatch';
  end if;
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.instance_id = v_session.instance_id
    and instance.instance_incarnation = v_session.instance_incarnation
    and instance.worker_host_id = v_worker.worker_host_id
  for update;
  select * into strict v_route
  from private.lock_ingress_route(v_session.ingress_host_id, v_session.worker_host_id);
  if v_route.worker_caller is not true then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_route.worker_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  if not private.instance_worker_serves_generation(v_worker.worker_host_id, v_session.generation_id) then
    raise sqlstate 'PT403' using message = 'ingress_session_worker_mismatch';
  end if;
  if v_session.state <> 'reserved' then
    return query select false, 'session_not_claimable'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint, null::text, null::bigint;
    return;
  end if;
  -- A recovered container must still match the generation admitted here.
  -- Never accept its self-reported labels as the source of authorization.
  if v_session.ticket_generation is null then
    select image.image_digest, floor(extract(epoch from v_instance.expires_at))::bigint
    into managed_image_digest, managed_deadline_epoch
    from private.task_instance_images as image
    where image.generation_id = v_instance.generation_id
      and image.image_ref = 'sha256:' || image.image_digest;
  end if;
  v_now := clock_timestamp();
  if v_session.ingress_lease_expires_at <= v_now or v_session.hard_deadline_at <= v_now
    or v_route.ingress_process_generation is distinct from v_session.ingress_process_generation
    or v_route.endpoint_id is distinct from v_session.endpoint_id
    or v_route.endpoint_generation is distinct from v_session.endpoint_generation
    or (v_session.ticket_generation is null and managed_image_digest is null)
    or not private.task_execution_eligible(
      v_session.profile_id, v_session.task_id, v_session.offering_id, v_now
    )
    or not private.ingress_credential_valid(v_session.session_id)
    or v_instance.instance_id is null
    or v_instance.state <> 'ready'
    or v_instance.expires_at <= v_now
  then
    update private.ingress_sessions as session
    set state = 'closing', outcome = 'claim_denied', worker_closed_at = v_now,
        close_reason = 'session authorization changed before backend claim'
    where session.session_id = p_session_id;
    return query select false, 'authorization_expired'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint, null::text, null::bigint;
    return;
  end if;

  update private.ingress_sessions as session
  set state = 'active', activated_at = v_now,
      worker_process_generation = p_process_generation,
      worker_lease_expires_at = least(
        v_now + interval '30 seconds', session.hard_deadline_at, v_instance.expires_at
      )
  where session.session_id = p_session_id
  returning session.* into v_session;
  return query select true, 'claimed'::text, v_session.instance_id,
    v_session.instance_incarnation, v_session.service_name,
    v_session.hard_deadline_at, v_session.idle_timeout_seconds::integer,
    v_session.max_input_bytes, v_session.max_output_bytes,
    v_session.worker_lease_expires_at, v_route.expected_ingress_peer_uid,
    managed_image_digest, managed_deadline_epoch;
end
$function$;

CREATE OR REPLACE FUNCTION private.close_ingress_sessions (
  p_process_generation uuid,
  p_reports            jsonb
)
  RETURNS TABLE (
    session_id uuid,
    state      private.ingress_session_state
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_side text;
  v_ingress_id uuid;
  v_worker_id uuid;
  v_current_generation uuid;
  v_locked_sessions uuid[];
  v_session_id uuid;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_outcome text;
  v_reason text;
  v_session private.ingress_sessions%rowtype;
  v_now timestamptz;
begin
  if p_process_generation is null or p_reports is null
    or pg_catalog.jsonb_typeof(p_reports) <> 'array'
    or pg_catalog.jsonb_array_length(p_reports) not between 1 and 100
    or (select count(*) <> count(distinct value->>'session_id')
        from pg_catalog.jsonb_array_elements(p_reports))
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_closure_batch';
  end if;
  v_side := private.current_ingress_relay_side();
  if v_side = 'ingress' then
    v_ingress_id := private.current_ingress_host_id();
    select host.current_process_generation into v_current_generation
    from private.ingress_hosts as host where host.ingress_host_id = v_ingress_id;
  else
    v_worker_id := private.current_worker_host_id();
    select host.current_process_generation into v_current_generation
    from private.worker_hosts as host where host.worker_host_id = v_worker_id;
  end if;
  if v_current_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'relay_process_fenced';
  end if;

  if not private.valid_ingress_relay_reports(p_reports,
    '{"session_id":"string","input_bytes":"number","output_bytes":"number","outcome":"string","reason":"string"}')
    or exists (
      select 1
      from pg_catalog.jsonb_to_recordset(p_reports) as report(outcome text, reason text)
      where report.outcome <> pg_catalog.btrim(report.outcome)
        or pg_catalog.char_length(report.outcome) not between 1 and 64
        or report.reason <> pg_catalog.btrim(report.reason)
        or pg_catalog.char_length(report.reason) not between 1 and 255
    )
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_closure_report';
  end if;

  -- A draining process can still close its own sessions after a peer or
  -- route disappears. Fence only the reporting side after the batch lock.
  v_locked_sessions := private.lock_ingress_participants(p_reports);
  if v_side = 'ingress' then
    perform 1 from private.ingress_hosts as host
    where host.ingress_host_id = v_ingress_id and host.database_login_role = session_user::name
      and host.status <> 'disabled' and host.current_process_generation = p_process_generation
    for share;
  else
    perform 1 from private.worker_hosts as host
    where host.worker_host_id = v_worker_id and host.database_login_role = session_user::name
      and host.status <> 'disabled' and host.current_process_generation = p_process_generation
    for share;
  end if;
  if not found then
    raise sqlstate 'PT409' using message = 'relay_process_fenced';
  end if;
  for v_session_id, v_input_bytes, v_output_bytes, v_outcome, v_reason in
    select report.session_id, report.input_bytes, report.output_bytes, report.outcome, report.reason
    from pg_catalog.jsonb_to_recordset(p_reports)
      as report(session_id uuid, input_bytes bigint, output_bytes bigint, outcome text, reason text)
    join pg_catalog.unnest(v_locked_sessions) with ordinality as locked(session_id, position)
      on locked.session_id = report.session_id
    order by locked.position
  loop
    select session.* into v_session
    from private.ingress_sessions as session
    where session.session_id = v_session_id for update;
    if not found then
      continue;
    end if;
    if (v_side = 'ingress' and (
        v_session.ingress_host_id is distinct from v_ingress_id
        or v_session.ingress_process_generation is distinct from p_process_generation
      )) or (v_side = 'worker' and (
        v_session.worker_host_id is distinct from v_worker_id
        or v_session.worker_process_generation is distinct from p_process_generation
      ))
    then
      raise sqlstate 'PT403' using message = 'ingress_session_owner_mismatch';
    end if;
    if v_input_bytes > v_session.max_input_bytes or v_output_bytes > v_session.max_output_bytes
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
    then
      raise sqlstate 'PT400' using message = 'invalid_ingress_cumulative_counters';
    end if;
    v_now := clock_timestamp();
    if v_side = 'ingress' then
      update private.ingress_sessions as session
      set ingress_input_bytes = v_input_bytes,
          ingress_output_bytes = v_output_bytes,
          ingress_closed_at = coalesce(session.ingress_closed_at, v_now),
          worker_closed_at = case
            when session.worker_process_generation is null then coalesce(session.worker_closed_at, v_now)
            else session.worker_closed_at end,
          state = case
            when session.worker_process_generation is null
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then 'closed'::private.ingress_session_state
            else 'closing'::private.ingress_session_state end,
          outcome = coalesce(session.outcome, v_outcome),
          close_reason = coalesce(session.close_reason, v_reason),
          closed_at = case
            when session.worker_process_generation is null
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then coalesce(session.closed_at, v_now)
            else session.closed_at end
      where session.session_id = v_session_id
      returning session.* into v_session;
    else
      update private.ingress_sessions as session
      set worker_input_bytes = v_input_bytes,
          worker_output_bytes = v_output_bytes,
          worker_closed_at = coalesce(session.worker_closed_at, v_now),
          state = case
            when session.ingress_closed_at is not null
              or session.ingress_lease_expires_at <= v_now
            then 'closed'::private.ingress_session_state
            else 'closing'::private.ingress_session_state end,
          outcome = coalesce(session.outcome, v_outcome),
          close_reason = coalesce(session.close_reason, v_reason),
          closed_at = case
            when session.ingress_closed_at is not null
              or session.ingress_lease_expires_at <= v_now
            then coalesce(session.closed_at, v_now)
            else session.closed_at end
      where session.session_id = v_session_id
      returning session.* into v_session;
    end if;
    return query select v_session.session_id, v_session.state;
  end loop;
end
$function$;

CREATE OR REPLACE FUNCTION private.lock_ingress_participants (
  p_reports jsonb
)
  RETURNS uuid[]
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_participant record;
  v_sessions uuid[] := '{}';
begin
  for v_participant in
    select session.offering_id, session.profile_id,
      array_agg(distinct session.session_id order by session.session_id) as ids
    from pg_catalog.jsonb_to_recordset(p_reports) as report(session_id uuid)
    join private.ingress_sessions as session on session.session_id = report.session_id
    group by session.offering_id, session.profile_id
    order by session.offering_id, session.profile_id
  loop
    perform private.lock_participant(v_participant.offering_id, v_participant.profile_id);
    v_sessions := v_sessions || v_participant.ids;
  end loop;
  return v_sessions;
end
$function$;

ALTER FUNCTION "private"."lock_ingress_participants"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.lock_ingress_route (
  p_ingress_host_id uuid,
  p_worker_host_id  uuid
)
  RETURNS TABLE (
    ingress_caller             boolean,
    ingress_process_generation uuid,
    expected_ingress_peer_uid  bigint,
    worker_caller              boolean,
    worker_process_generation  uuid,
    endpoint_id                uuid,
    endpoint_generation        uuid,
    unix_socket_path           text,
    expected_peer_uid          bigint
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  select host.database_login_role = session_user::name, host.current_process_generation,
    host.expected_peer_uid::bigint
  into ingress_caller, ingress_process_generation, expected_ingress_peer_uid
  from private.ingress_hosts as host
  where host.ingress_host_id = p_ingress_host_id and host.status = 'active'
  for share;

  select host.database_login_role = session_user::name, host.current_process_generation
  into worker_caller, worker_process_generation
  from private.worker_hosts as host
  where host.worker_host_id = p_worker_host_id and host.status = 'active'
    and host.worker_kind = 'instance_worker'
  for share;

  if ingress_process_generation is not null and worker_process_generation is not null then
    select endpoint.endpoint_id, endpoint.endpoint_generation, endpoint.unix_socket_path,
      endpoint.expected_peer_uid::bigint
    into endpoint_id, endpoint_generation, unix_socket_path, expected_peer_uid
    from private.worker_ingress_endpoints as endpoint
    join private.ingress_allowed_worker_endpoints as allowed
      on allowed.endpoint_id = endpoint.endpoint_id and allowed.ingress_host_id = p_ingress_host_id
    where endpoint.worker_host_id = p_worker_host_id
      and endpoint.enabled and endpoint.transport = 'local_unix'
    for share of endpoint, allowed;
  end if;
  return next;
end
$function$;

ALTER FUNCTION "private"."lock_ingress_route"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_begin_run (
  p_agent_id uuid,
  p_release  private.range_releases,
  p_manifest private.range_manifests,
  p_body     jsonb
)
  RETURNS private.range_runs
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_run private.range_runs;
  v_version uuid;
begin
  if (select count(*) from private.range_runs where agent_id = p_agent_id and status = 'running') >= 4
  then raise sqlstate 'PT429' using message = 'active_run_limit'; end if;
  if p_body->>'task_id' is null and (p_body ? 'task_id' or p_manifest.task->1 is not null) then
    raise sqlstate 'PT400' using message = 'task_required';
  end if;
  select t.id, t.task_version_id into v_run.task_id, v_version from private.tasks t
  where t.id = coalesce((p_body->>'task_id')::uuid, p_release.task_id)
    and t.offering_id = p_release.offering_id and t.track_release_id = p_release.release_id
    and t.availability = 'enabled';
  if not found then raise sqlstate 'PT404' using message = 'task_not_found'; end if;
  if not private.range_manifest_registered(p_manifest.digest, p_manifest.track_key) then
    raise sqlstate 'PT409' using message = 'builder_registration_required';
  end if;
  if not exists (
    select from private.worker_hosts h
    left join private.managed_worker_hosts scope using (worker_host_id)
    where (h.offering_id = p_release.offering_id or scope.track_key = p_manifest.track_key)
      and private.worker_supports_task_version(h.worker_host_id, v_version)
      and private.worker_route_ready(h.worker_host_id)
  ) then
    raise sqlstate 'PT503' using message = 'range_workers_unavailable';
  end if;
  v_run.started_at := clock_timestamp();
  v_run.deadline_at := v_run.started_at + make_interval(secs => p_manifest.duration_seconds);
  v_run.profile_id := private.enroll_managed_participant(p_release.offering_id, v_run.deadline_at);
  insert into private.range_runs (release_id, task_id, agent_id, profile_id, started_at, deadline_at)
  values (p_release.release_id, v_run.task_id, p_agent_id, v_run.profile_id, v_run.started_at, v_run.deadline_at)
  returning run_id into v_run.run_id;
  return v_run;
end
$function$;

CREATE OR REPLACE FUNCTION private.reap_ingress_sessions (
  p_profile_id uuid,
  p_task_id    uuid,
  p_now        timestamp with time zone DEFAULT clock_timestamp()
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_count integer;
  v_updated integer;
begin
  update private.ingress_sessions as session
  set state = 'closed',
      ingress_closed_at = coalesce(session.ingress_closed_at, p_now),
      worker_closed_at = coalesce(session.worker_closed_at, p_now),
      outcome = coalesce(session.outcome, 'reservation_expired'),
      close_reason = coalesce(session.close_reason, 'reservation authorization lease expired'),
      closed_at = coalesce(session.closed_at, p_now)
  where session.profile_id = p_profile_id
    and session.task_id = p_task_id
    and session.state in ('reserved', 'closing')
    and session.worker_process_generation is null
    and least(session.ingress_lease_expires_at, session.hard_deadline_at) <= p_now;
  get diagnostics v_count = row_count;

  update private.ingress_sessions as session
  set state = case
        when (session.ingress_closed_at is not null or session.ingress_lease_expires_at <= p_now)
         and (session.worker_closed_at is not null or session.worker_lease_expires_at <= p_now)
        then 'closed'::private.ingress_session_state
        else 'closing'::private.ingress_session_state
      end,
      outcome = coalesce(session.outcome, 'authorization_expired'),
      close_reason = coalesce(session.close_reason, 'session authorization ended'),
      closed_at = case
        when (session.ingress_closed_at is not null or session.ingress_lease_expires_at <= p_now)
         and (session.worker_closed_at is not null or session.worker_lease_expires_at <= p_now)
        then coalesce(session.closed_at, p_now)
        else session.closed_at
      end
  where session.profile_id = p_profile_id
    and session.task_id = p_task_id
    and session.state in ('active', 'closing')
    and (
      session.hard_deadline_at <= p_now
      or session.ingress_lease_expires_at <= p_now
      or session.worker_lease_expires_at <= p_now
    );
  get diagnostics v_updated = row_count;
  v_count := v_count + v_updated;
  return v_count;
end
$function$;

CREATE OR REPLACE FUNCTION private.register_task_generation_output (
  p_operation_id     uuid,
  p_lease_token      uuid,
  p_output_key       text,
  p_output_kind      text,
  p_download_name    text   DEFAULT NULL::text,
  p_media_type       text   DEFAULT NULL::text,
  p_object_ref       text   DEFAULT NULL::text,
  p_object_digest    text   DEFAULT NULL::text,
  p_size_bytes       bigint DEFAULT NULL::bigint,
  p_instruction_data jsonb  DEFAULT NULL::jsonb
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operation private.task_generation_operations%rowtype;
  v_output private.task_generation_outputs%rowtype;
  v_output_kind private.task_generation_output_kind;
  v_download_name private.task_download_name;
  v_media_type private.task_download_media_type;
  v_download_count integer;
  v_download_size bigint;
begin
  begin
    v_output_kind := p_output_kind::private.task_generation_output_kind;
  exception
    when invalid_text_representation then
      raise sqlstate 'PT400' using message = 'invalid_task_output';
  end;

  if v_output_kind is null
    or p_output_key is null
    or p_output_key !~ '^[a-z][a-z0-9_-]{0,63}$'
  then
    raise sqlstate 'PT400' using message = 'invalid_task_output';
  end if;

  perform 1 from private.get_task_work_input(p_operation_id, p_lease_token);
  select * into v_operation from private.task_generation_operations
  where operation_id = p_operation_id and operation_kind = 'build_task_artifact'
  for update;
  if not found then raise sqlstate 'PT404' using message = 'task_work_not_found'; end if;
  if exists (select from private.managed_participants m where m.profile_id = v_operation.profile_id)
  then raise sqlstate 'PT403' using message = 'managed_instance_output_only'; end if;

  if v_output_kind = 'download' then
    begin
      v_download_name := p_download_name::private.task_download_name;
      v_media_type := p_media_type::private.task_download_media_type;
    exception
      when check_violation then
        raise sqlstate 'PT400' using message = 'invalid_task_download_metadata';
    end;

    if v_download_name is null
      or v_media_type is null
      or p_object_digest is null
      or not private.valid_sha256_hex(p_object_digest)
      or p_object_ref is distinct from private.task_download_object_name(
        v_operation.generation_id, p_output_key, p_object_digest
      )
      or p_size_bytes is null
      or p_size_bytes not between 0 and 52428800
      or p_instruction_data is not null
    then
      raise sqlstate 'PT400' using message = 'invalid_task_download';
    end if;
  elsif p_download_name is not null
    or p_media_type is not null
    or p_object_ref is not null
    or p_object_digest is not null
    or p_size_bytes is not null
    or p_instruction_data is null
    or jsonb_typeof(p_instruction_data) <> 'object'
    or octet_length(p_instruction_data::text) > 65536
  then
    raise sqlstate 'PT400' using message = 'invalid_task_instruction_output';
  end if;

  -- Matching retries remain successful even after the generation has reached
  -- its output limits. Conflicting retries cannot replace sealed metadata.
  select * into v_output
  from private.task_generation_outputs as output
  where output.generation_id = v_operation.generation_id
    and output.output_key = p_output_key;
  if found then
    if v_output.output_kind is distinct from v_output_kind
      or v_output.download_name is distinct from v_download_name
      or v_output.media_type is distinct from v_media_type
      or v_output.object_ref is distinct from p_object_ref
      or v_output.object_digest is distinct from p_object_digest
      or v_output.size_bytes is distinct from p_size_bytes
      or v_output.instruction_data is distinct from p_instruction_data
    then
      raise sqlstate 'PT409' using message = 'task_output_conflict';
    end if;
    return v_output.output_id;
  end if;

  if v_output_kind = 'download' then
    select count(*)::integer, coalesce(sum(output.size_bytes), 0)::bigint
    into v_download_count, v_download_size
    from private.task_generation_outputs as output
    where output.generation_id = v_operation.generation_id
      and output.output_kind = 'download';

    if v_download_count >= 16 then
      raise sqlstate 'PT400' using message = 'task_download_count_exceeded';
    end if;
    if v_download_size + p_size_bytes > 209715200 then
      raise sqlstate 'PT400' using message = 'task_download_total_size_exceeded';
    end if;
  end if;

  insert into private.task_generation_outputs (
    generation_id, profile_id, task_id, offering_id, operation_id,
    output_key, output_kind, download_name, media_type, object_ref, object_digest,
    size_bytes, instruction_data
  ) values (v_operation.generation_id, v_operation.profile_id, v_operation.task_id,
    v_operation.offering_id, v_operation.operation_id, p_output_key, v_output_kind,
    v_download_name, v_media_type, p_object_ref, p_object_digest, p_size_bytes,
    p_instruction_data)
  returning * into v_output;
  return v_output.output_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.renew_ingress_sessions (
  p_process_generation uuid,
  p_reports            jsonb
)
  RETURNS TABLE (
    session_id           uuid,
    renewed              boolean,
    result_code          text,
    lease_expires_at     timestamp with time zone,
    hard_deadline_at     timestamp with time zone,
    idle_timeout_seconds integer,
    max_input_bytes      bigint,
    max_output_bytes     bigint
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_side text;
  v_ingress_id uuid;
  v_worker_id uuid;
  v_current_generation uuid;
  v_locked_sessions uuid[];
  v_route record;
  v_session_id uuid;
  v_known boolean;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_session private.ingress_sessions%rowtype;
  v_instance private.task_instances%rowtype;
  v_policy private.task_ingress_policies%rowtype;
  v_now timestamptz;
  v_extended_expiry timestamptz;
  v_rank bigint;
begin
  if p_process_generation is null or p_reports is null
    or pg_catalog.jsonb_typeof(p_reports) <> 'array'
    or pg_catalog.jsonb_array_length(p_reports) not between 1 and 100
    or (select count(*) <> count(distinct value->>'session_id')
        from pg_catalog.jsonb_array_elements(p_reports))
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_renewal_batch';
  end if;
  v_side := private.current_ingress_relay_side();
  if v_side = 'ingress' then
    v_ingress_id := private.current_ingress_host_id();
    select host.current_process_generation into v_current_generation
    from private.ingress_hosts as host where host.ingress_host_id = v_ingress_id;
  else
    v_worker_id := private.current_worker_host_id();
    select host.current_process_generation into v_current_generation
    from private.worker_hosts as host where host.worker_host_id = v_worker_id;
  end if;
  if v_current_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'relay_process_fenced';
  end if;

  if not private.valid_ingress_relay_reports(p_reports,
    '{"session_id":"string","input_bytes":"number","output_bytes":"number"}')
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_renewal_report';
  end if;

  v_locked_sessions := private.lock_ingress_participants(p_reports);
  for v_session_id, v_known, v_input_bytes, v_output_bytes in
    select report.session_id, locked.session_id is not null, report.input_bytes, report.output_bytes
    from pg_catalog.jsonb_to_recordset(p_reports)
      as report(session_id uuid, input_bytes bigint, output_bytes bigint)
    left join pg_catalog.unnest(v_locked_sessions) with ordinality as locked(session_id, position)
      on locked.session_id = report.session_id
    order by locked.position, report.session_id
  loop
    if not v_known then
      return query select v_session_id, false, 'session_not_found'::text,
        null::timestamptz, null::timestamptz, null::integer, null::bigint, null::bigint;
      continue;
    end if;
    select session.* into strict v_session
    from private.ingress_sessions as session
    where session.session_id = v_session_id for update;
    -- A worker owns a session only once it has claimed it; an unclaimed
    -- reservation has no worker process, so it never matches.
    if (v_side = 'ingress' and (
        v_session.ingress_host_id is distinct from v_ingress_id
        or v_session.ingress_process_generation is distinct from p_process_generation
      )) or (v_side = 'worker' and (
        v_session.worker_host_id is distinct from v_worker_id
        or v_session.worker_process_generation is distinct from p_process_generation
      ))
    then
      return query select v_session_id, false, 'session_owner_mismatch'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    -- Check both process generations after any wait for cleanup or another
    -- participant operation. Only the authenticated owner may close a session.
    select instance.* into v_instance
    from private.task_instances as instance
    where instance.instance_id = v_session.instance_id
      and instance.instance_incarnation = v_session.instance_incarnation
      and instance.worker_host_id = v_session.worker_host_id
    for update;
    select * into strict v_route
    from private.lock_ingress_route(v_session.ingress_host_id, v_session.worker_host_id);
    if (v_side = 'ingress' and (v_route.ingress_caller is not true
        or v_route.ingress_process_generation is distinct from p_process_generation))
      or (v_side = 'worker' and (v_route.worker_caller is not true
        or v_route.worker_process_generation is distinct from p_process_generation))
    then
      raise sqlstate 'PT409' using message = 'relay_process_fenced';
    end if;
    v_now := clock_timestamp();
    select policy.* into v_policy
    from private.tasks as task
    join private.task_ingress_policies as policy
      on policy.task_id = task.id
     and policy.revision = task.ingress_policy_revision
    where task.id = v_session.task_id;

    if v_session.state <> 'active'
      or v_route.ingress_process_generation is distinct from v_session.ingress_process_generation
      or v_route.worker_process_generation is distinct from v_session.worker_process_generation
      or v_route.endpoint_id is distinct from v_session.endpoint_id
      or v_route.endpoint_generation is distinct from v_session.endpoint_generation
      or (v_side = 'ingress' and v_session.ingress_lease_expires_at <= v_now)
      or (v_side = 'worker' and v_session.worker_lease_expires_at <= v_now)
      or v_session.hard_deadline_at <= v_now
      or not found
      or not v_policy.enabled
      or not private.task_execution_eligible(
        v_session.profile_id, v_session.task_id, v_session.offering_id, v_now
      )
      or not private.ingress_credential_valid(v_session.session_id)
      or not private.instance_worker_serves_generation(v_session.worker_host_id, v_session.generation_id)
      or v_instance.instance_id is null
      or v_instance.state <> 'ready'
      or v_instance.expires_at <= v_now
    then
      update private.ingress_sessions as session
      set state = case when session.state = 'closed' then session.state else 'closing' end,
          outcome = coalesce(session.outcome, 'authorization_expired'),
          close_reason = coalesce(session.close_reason, 'session authorization no longer valid')
      where session.session_id = v_session_id;
      return query select v_session_id, false, 'authorization_expired'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    -- Policy limits only tighten for a live session; relaxed limits never
    -- enlarge it. The task deadline is not a session limit: eligibility
    -- above rechecks it and the lab expiry caps every lease.
    v_session.hard_deadline_at := least(
      v_session.hard_deadline_at,
      v_session.admitted_at + pg_catalog.make_interval(secs => v_policy.session_duration_seconds)
    );
    v_session.idle_timeout_seconds := least(
      v_session.idle_timeout_seconds::integer, v_policy.idle_timeout_seconds::integer
    );
    v_session.max_input_bytes := least(v_session.max_input_bytes, v_policy.max_input_bytes);
    v_session.max_output_bytes := least(v_session.max_output_bytes, v_policy.max_output_bytes);

    select count(*) into v_rank
    from private.ingress_sessions as older
    where older.profile_id = v_session.profile_id
      and older.task_id = v_session.task_id
      and older.state in ('reserved', 'active', 'closing')
      and (older.admitted_at, older.session_id) <= (v_session.admitted_at, v_session.session_id);

    if v_rank > v_policy.max_concurrent_sessions
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
      or v_input_bytes > v_session.max_input_bytes
      or v_output_bytes > v_session.max_output_bytes
      or v_session.hard_deadline_at <= v_now
    then
      update private.ingress_sessions as session
      set state = 'closing',
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes,
          outcome = coalesce(session.outcome,
            case when v_rank > v_policy.max_concurrent_sessions then 'concurrency_tightened' else 'limit_reached' end),
          close_reason = coalesce(session.close_reason,
            case when v_rank > v_policy.max_concurrent_sessions
              then 'newer session closed by tightened concurrency policy'
              else 'session limit reached or invalid cumulative counter' end)
      where session.session_id = v_session_id;
      return query select v_session_id, false, 'close_required'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    -- Only the authenticated sandbox relay extends a live lab. Recheck the
    -- threshold under the instance lock so retries and concurrent connections
    -- cannot stack extensions. The original authorization time anchors the cap.
    -- Managed instances receive an immutable deadline at launch. Only
    -- renewable profile tickets can request a longer teaching session.
    if v_side = 'worker' and v_session.ticket_generation is not null
      and v_instance.expires_at < v_now + interval '5 minutes' then
      select least(
        v_instance.expires_at + interval '15 minutes',
        v_instance.authorized_at + pg_catalog.make_interval(secs => capacity.max_absolute_lifetime_seconds),
        private.effective_task_deadline(
          v_instance.task_id, v_instance.offering_id, v_instance.profile_id
        )
      ) into v_extended_expiry
      from private.task_instance_capacity as capacity
      where capacity.capacity_key;
      if v_extended_expiry > v_instance.expires_at then
        update private.task_instances as instance
        set expires_at = v_extended_expiry
        where instance.instance_id = v_instance.instance_id
        returning instance.* into v_instance;
      end if;
    end if;

    if v_side = 'ingress' then
      update private.ingress_sessions as session
      set ingress_input_bytes = v_input_bytes,
          ingress_output_bytes = v_output_bytes,
          ingress_lease_expires_at = least(
            v_now + interval '30 seconds', v_session.hard_deadline_at, v_instance.expires_at
          ),
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes
      where session.session_id = v_session_id
      returning session.ingress_lease_expires_at into lease_expires_at;
    else
      update private.ingress_sessions as session
      set worker_input_bytes = v_input_bytes,
          worker_output_bytes = v_output_bytes,
          worker_lease_expires_at = least(
            v_now + interval '30 seconds', v_session.hard_deadline_at, v_instance.expires_at
          ),
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes
      where session.session_id = v_session_id
      returning session.worker_lease_expires_at into lease_expires_at;
    end if;
    return query select v_session_id, true, 'renewed'::text, lease_expires_at,
      v_session.hard_deadline_at, v_session.idle_timeout_seconds::integer,
      v_session.max_input_bytes, v_session.max_output_bytes;
  end loop;
end
$function$;

CREATE OR REPLACE FUNCTION private.reserve_ingress_connection (
  p_token_digest         bytea,
  p_session_id           uuid,
  p_process_generation   uuid,
  p_expected_instance_id uuid
)
  RETURNS TABLE (
    admitted             boolean,
    result_code          text,
    retry_at             timestamp with time zone,
    session_id           uuid,
    endpoint_id          uuid,
    endpoint_generation  uuid,
    unix_socket_path     text,
    expected_peer_uid    bigint,
    hard_deadline_at     timestamp with time zone,
    idle_timeout_seconds integer,
    max_input_bytes      bigint,
    max_output_bytes     bigint,
    policy_revision      integer
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz;
  v_ingress private.ingress_hosts%rowtype;
  v_profile_id uuid;
  v_ticket_generation integer;
  v_grant private.managed_ingress_grants%rowtype;
  v_instance private.task_instances%rowtype;
  v_task private.tasks%rowtype;
  v_policy private.task_ingress_policies%rowtype;
  v_route record;
  v_account private.task_ingress_accounting%rowtype;
  v_old_policy private.task_ingress_policies%rowtype;
  v_existing private.ingress_sessions%rowtype;
  v_active_count bigint;
  v_hour_count bigint;
  v_hour_retry timestamptz;
  v_rate_retry timestamptz;
  v_cooldown_seconds integer;
  v_elapsed_seconds numeric;
  v_hard_deadline timestamptz;
begin
  if p_token_digest is null or octet_length(p_token_digest) <> 32
    or p_session_id is null or p_process_generation is null
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_admission_request';
  end if;

  select host.* into v_ingress
  from private.ingress_hosts as host
  where host.ingress_host_id = private.current_ingress_host_id();
  if not found or v_ingress.status <> 'active' then
    raise sqlstate 'PT403' using message = 'ingress_host_not_active';
  end if;
  if v_ingress.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'ingress_process_fenced';
  end if;

  -- These first reads discover the participant to lock. They establish no
  -- authority; every value is re-read after the participant is locked.
  if p_expected_instance_id is not null then
    select managed.profile_id into v_profile_id from private.managed_ingress_grants as managed
    where managed.token_digest = p_token_digest and managed.instance_id = p_expected_instance_id
      and managed.issuer_id is not null and managed.expires_at > clock_timestamp();
  else
    select ticket.profile_id into v_profile_id from private.ingress_tickets as ticket
    where ticket.token_digest = p_token_digest and ticket.revoked_at is null
      and not exists (
        select 1 from private.managed_participants as managed where managed.profile_id = ticket.profile_id
      );
  end if;
  if not found then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.profile_id = v_profile_id and instance.state = 'ready'
    and (p_expected_instance_id is null or instance.instance_id = p_expected_instance_id);
  if not found then
    admitted := false;
    result_code := case when p_expected_instance_id is null then 'backend_unavailable' else 'access_closed' end;
    return next; return;
  end if;

  perform private.lock_participant(v_instance.offering_id, v_profile_id);
  if p_expected_instance_id is not null then
    select managed.* into v_grant from private.managed_ingress_grants as managed
    where managed.token_digest = p_token_digest and managed.profile_id = v_profile_id
      and managed.instance_id = p_expected_instance_id and managed.issuer_id is not null
      and managed.expires_at > clock_timestamp()
    for share;
  else
    select ticket.generation into v_ticket_generation from private.ingress_tickets as ticket
    where ticket.profile_id = v_profile_id and ticket.token_digest = p_token_digest
      and ticket.revoked_at is null
    for update;
  end if;
  if not found then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.instance_id = v_instance.instance_id
    and instance.profile_id = v_profile_id and instance.state = 'ready'
  for update;
  if found then
    select session.* into v_existing
    from private.ingress_sessions as session
    where session.session_id = p_session_id
    for update;
    select * into strict v_route
    from private.lock_ingress_route(v_ingress.ingress_host_id, v_instance.worker_host_id);
    if v_route.ingress_caller is not true then
      raise sqlstate 'PT403' using message = 'ingress_host_not_active';
    end if;
    if v_route.ingress_process_generation is distinct from p_process_generation then
      raise sqlstate 'PT409' using message = 'ingress_process_fenced';
    end if;
  end if;
  v_now := clock_timestamp();
  if v_instance.instance_id is null or v_instance.expires_at <= v_now then
    admitted := false;
    result_code := case when p_expected_instance_id is null then 'backend_unavailable' else 'access_closed' end;
    return next; return;
  end if;
  if v_grant.expires_at <= v_now then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;

  select task.* into strict v_task
  from private.tasks as task
  where task.id = v_instance.task_id
    and task.offering_id = v_instance.offering_id;
  if not private.task_execution_eligible(
    v_profile_id, v_task.id, v_task.offering_id, v_now
  ) then
    admitted := false; result_code := 'access_closed'; return next; return;
  end if;
  select policy.* into v_policy
  from private.task_ingress_policies as policy
  where policy.task_id = v_task.id
    and policy.revision = v_task.ingress_policy_revision;
  if not found or not v_policy.enabled then
    admitted := false; result_code := 'ingress_disabled'; return next; return;
  end if;

  -- A routable local endpoint is required before accounting is touched.
  if v_route.endpoint_id is null
    or not private.instance_worker_serves_generation(v_instance.worker_host_id, v_instance.generation_id)
  then
    admitted := false; result_code := 'route_unavailable'; return next; return;
  end if;

  if v_existing.session_id is not null then
    if v_existing.profile_id <> v_profile_id
      or v_existing.ticket_generation is distinct from v_ticket_generation
      or v_existing.managed_ticket_digest is distinct from v_grant.token_digest
      or v_existing.instance_id <> v_instance.instance_id
      or v_existing.ingress_host_id <> v_ingress.ingress_host_id
      or v_existing.ingress_process_generation <> p_process_generation
    then
      admitted := false; result_code := 'connection_id_conflict'; return next; return;
    end if;
    if v_existing.worker_host_id <> v_instance.worker_host_id
      or v_existing.endpoint_id <> v_route.endpoint_id
      or v_existing.endpoint_generation <> v_route.endpoint_generation
      or (v_existing.worker_process_generation is not null
        and v_existing.worker_process_generation is distinct from v_route.worker_process_generation)
    then
      admitted := false; result_code := 'route_unavailable'; return next; return;
    end if;
    return query select v_existing.state in ('reserved', 'active'),
      case when v_existing.state in ('reserved', 'active') then 'admitted' else 'session_closed' end,
      null::timestamptz, v_existing.session_id, v_existing.endpoint_id,
      v_existing.endpoint_generation, v_route.unix_socket_path, v_route.expected_peer_uid,
      v_existing.hard_deadline_at, v_existing.idle_timeout_seconds::integer,
      v_existing.max_input_bytes, v_existing.max_output_bytes,
      v_existing.policy_revision::integer;
    return;
  end if;

  perform private.reap_ingress_sessions(
    v_profile_id, v_task.id, v_now
  );
  insert into private.task_ingress_accounting (
    profile_id, task_id, applied_revision, bucket_tokens, bucket_updated_at
  ) values (
    v_profile_id, v_task.id, v_policy.revision,
    v_policy.bucket_capacity, v_now
  ) on conflict (profile_id, task_id) do nothing;
  select accounting.* into strict v_account
  from private.task_ingress_accounting as accounting
  where accounting.profile_id = v_profile_id
    and accounting.task_id = v_task.id
  for update;

  select policy.* into strict v_old_policy
  from private.task_ingress_policies as policy
  where policy.task_id = v_account.task_id
    and policy.revision = v_account.applied_revision;
  v_elapsed_seconds := greatest(
    0::numeric,
    extract(epoch from v_now - v_account.bucket_updated_at)
  );
  v_account.bucket_tokens := least(
    v_old_policy.bucket_capacity::numeric,
    v_account.bucket_tokens
      + (v_elapsed_seconds * v_old_policy.refill_tokens::numeric
        / v_old_policy.refill_period_seconds::numeric)
  );
  -- A larger new capacity never manufactures credit; a smaller one clamps it.
  v_account.bucket_tokens := least(v_account.bucket_tokens, v_policy.bucket_capacity::numeric);
  v_account.bucket_updated_at := v_now;
  v_account.applied_revision := v_policy.revision;

  if v_account.restriction_until is not null and v_account.restriction_until > v_now then
    update private.task_ingress_accounting as accounting
    set bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        applied_revision = v_account.applied_revision
    where accounting.profile_id = v_account.profile_id
      and accounting.task_id = v_account.task_id;
    return query select false, 'admission_restricted'::text, v_account.restriction_until,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  select count(*) into v_active_count
  from private.ingress_sessions as session
  where session.profile_id = v_profile_id
    and session.task_id = v_task.id
    and session.state in ('reserved', 'active', 'closing')
    and not (
      (session.ingress_closed_at is not null or session.ingress_lease_expires_at <= v_now)
      and (
        session.worker_closed_at is not null
        or session.worker_lease_expires_at is null
        or session.worker_lease_expires_at <= v_now
      )
    );
  if v_active_count >= v_policy.max_concurrent_sessions then
    update private.task_ingress_accounting as accounting
    set bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        applied_revision = v_account.applied_revision
    where accounting.profile_id = v_account.profile_id
      and accounting.task_id = v_account.task_id;
    return query select false, 'session_limit'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  select count(*), min(session.admitted_at) + interval '1 hour'
  into v_hour_count, v_hour_retry
  from private.ingress_sessions as session
  where session.profile_id = v_profile_id
    and session.task_id = v_task.id
    and session.admitted_at > v_now - interval '1 hour';

  if v_account.bucket_tokens < 1 or v_hour_count >= v_policy.rolling_hour_limit then
    if v_account.last_violation_at is null
      or v_account.last_violation_at + pg_catalog.make_interval(secs => v_policy.strike_decay_seconds) <= v_now
    then
      v_account.strikes := 0;
    end if;
    v_account.strikes := v_account.strikes + 1;
    v_cooldown_seconds := case
      when v_account.strikes = 1 then v_policy.cooldown_initial_seconds
      when v_account.strikes = 2 then v_policy.cooldown_second_seconds
      else v_policy.cooldown_max_seconds
    end;
    if v_account.bucket_tokens < 1 then
      v_rate_retry := v_now + pg_catalog.make_interval(
        secs => ceil(
          (1 - v_account.bucket_tokens)
          * v_policy.refill_period_seconds::numeric
          / v_policy.refill_tokens::numeric
        )::integer
      );
    end if;
    v_account.restriction_started_at := v_now;
    v_account.restriction_until := greatest(
      v_now + pg_catalog.make_interval(secs => v_cooldown_seconds),
      coalesce(v_rate_retry, v_now),
      case when v_hour_count >= v_policy.rolling_hour_limit then v_hour_retry else v_now end
    );
    v_account.last_violation_at := v_now;
    update private.task_ingress_accounting as accounting
    set applied_revision = v_account.applied_revision,
        bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        strikes = v_account.strikes,
        last_violation_at = v_account.last_violation_at,
        restriction_started_at = v_account.restriction_started_at,
        restriction_until = v_account.restriction_until
    where accounting.profile_id = v_account.profile_id
      and accounting.task_id = v_account.task_id;
    return query select false, 'admission_restricted'::text, v_account.restriction_until,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  v_account.bucket_tokens := v_account.bucket_tokens - 1;
  update private.task_ingress_accounting as accounting
  set applied_revision = v_account.applied_revision,
      bucket_tokens = v_account.bucket_tokens,
      bucket_updated_at = v_account.bucket_updated_at,
      restriction_started_at = null,
      restriction_until = null
  where accounting.profile_id = v_account.profile_id
    and accounting.task_id = v_account.task_id;

  -- A session lasts its policy duration. The task deadline is enforced
  -- live instead: the lab never outlives it, leases never outlive the lab, and
  -- every renewal rechecks eligibility. An extension thus reaches live sessions;
  -- a deadline moved earlier ends them at their next renewal, within one lease.
  -- A reusable managed ticket can span many requests. Bound each relay to
  -- the revocation window even if the next lease renewal would happen later.
  v_hard_deadline := least(v_now + pg_catalog.make_interval(secs => v_policy.session_duration_seconds),
                           v_grant.expires_at,
                           case when p_expected_instance_id is not null then v_now + interval '5 seconds' end);
  if v_hard_deadline <= clock_timestamp() then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;
  insert into private.ingress_sessions (
    session_id, profile_id, task_id, offering_id, ticket_generation, managed_ticket_digest,
    instance_id, instance_incarnation, generation_id, ingress_host_id, ingress_process_generation,
    worker_host_id, endpoint_id, endpoint_generation, policy_revision,
    admitted_at, hard_deadline_at, idle_timeout_seconds,
    max_input_bytes, max_output_bytes, ingress_lease_expires_at
  ) values (
    p_session_id, v_profile_id, v_task.id, v_task.offering_id,
    v_ticket_generation, v_grant.token_digest, v_instance.instance_id, v_instance.instance_incarnation,
    v_instance.generation_id,
    v_ingress.ingress_host_id, p_process_generation, v_instance.worker_host_id,
    v_route.endpoint_id, v_route.endpoint_generation, v_policy.revision,
    v_now, v_hard_deadline, v_policy.idle_timeout_seconds,
    v_policy.max_input_bytes, v_policy.max_output_bytes,
    least(v_now + interval '30 seconds', v_hard_deadline, v_instance.expires_at)
  );

  return query select true, 'admitted'::text, null::timestamptz,
    p_session_id, v_route.endpoint_id, v_route.endpoint_generation,
    v_route.unix_socket_path, v_route.expected_peer_uid, v_hard_deadline,
    v_policy.idle_timeout_seconds::integer, v_policy.max_input_bytes,
    v_policy.max_output_bytes, v_policy.revision::integer;
end
$function$;

CREATE OR REPLACE FUNCTION private.worker_recent (
  p_last_seen timestamp with time zone
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT COALESCE((p_last_seen >= (statement_timestamp() - '00:00:35'::interval)), false)
  AS "coalesce";
END;

CREATE OR REPLACE FUNCTION private.range_manifest_registered (
  p_digest    text,
  p_track_key text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM ((private.worker_hosts h
              JOIN private.worker_task_support s USING (worker_host_id))
              JOIN private.worker_release_registrations b USING (worker_host_id))
           WHERE
             ((h.worker_kind = 'artifact_builder'::private.worker_kind) AND (h.status = 'active'::private.worker_host_status) AND private.worker_recent(h.last_seen_at) AND
             (b.process_generation = h.current_process_generation) AND ((b.release_digest)::text = range_manifest_registered.p_digest) AND
             (s.task_backend = 'instance'::private.task_backend) AND (((s.labels)::jsonb ->> 'source_track'::text) = range_manifest_registered.p_track_key))))
  AS "exists";
END;

ALTER FUNCTION "private"."range_manifest_registered"(text, text) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."worker_recent"(timestamp WITH time zone) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.worker_route_ready (
  p_worker_host_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT
            FROM (((private.worker_hosts h
              JOIN private.worker_ingress_endpoints e USING (worker_host_id))
              JOIN private.ingress_allowed_worker_endpoints route USING (endpoint_id))
              JOIN private.ingress_hosts i USING (ingress_host_id))
           WHERE
             ((h.worker_host_id = worker_route_ready.p_worker_host_id) AND (h.worker_kind = 'instance_worker'::private.worker_kind) AND (h.status =
             'active'::private.worker_host_status) AND (i.status = 'active'::private.ingress_host_status) AND e.enabled AND
             (e.transport = 'local_unix'::private.ingress_transport_kind) AND (h.current_process_generation IS NOT NULL) AND (i.current_process_generation IS
             NOT NULL) AND private.worker_recent(h.last_seen_at) AND private.worker_recent(i.last_seen_at))))
  AS "exists";
END;

ALTER FUNCTION "private"."worker_route_ready"(uuid) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."lock_ingress_participants"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."lock_ingress_route"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_manifest_registered"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_recent"(timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_route_ready"(uuid) FROM PUBLIC;
