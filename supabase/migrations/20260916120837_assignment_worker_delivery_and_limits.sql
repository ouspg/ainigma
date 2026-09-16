SET local check_function_bodies = off;

CREATE TABLE "private"."assignment_generation_outputs" (
  "output_id"        uuid                                         NOT NULL DEFAULT gen_random_uuid(),
  "generation_id"    uuid                                         NOT NULL,
  "profile_id"       uuid                                         NOT NULL,
  "assignment_id"    uuid                                         NOT NULL,
  "course_id"        uuid                                         NOT NULL,
  "operation_id"     uuid                                         NOT NULL,
  "operation_kind"   private.assignment_generation_operation_kind NOT NULL DEFAULT 'build_assignment_artifact'::private.assignment_generation_operation_kind,
  "output_key"       text                                         NOT NULL,
  "output_kind"      text                                         NOT NULL,
  "object_ref"       text,
  "object_digest"    text,
  "size_bytes"       bigint,
  "instruction_data" jsonb,
  CONSTRAINT "assignment_generation_outputs_check" CHECK ((((output_kind = 'download'::text) AND (object_ref IS
    NOT NULL) AND (object_ref = btrim(object_ref)) AND ((char_length(object_ref) >= 1) AND (char_length(object_ref) <= 2048)) AND (object_ref !~ '[[:cntrl:]]'::text) AND
    (object_digest ~ '^[0-9a-f]{64}$'::text) AND (object_digest IS NOT NULL) AND (size_bytes IS
    NOT NULL) AND (size_bytes >= 0) AND (instruction_data IS NULL)) OR
    ((output_kind = 'instruction_data'::text) AND (object_ref IS NULL) AND (object_digest IS NULL) AND (size_bytes IS NULL) AND (instruction_data IS
    NOT NULL) AND (jsonb_typeof(instruction_data) = 'object'::text) AND (octet_length((instruction_data)::text) <= 65536)))),
  CONSTRAINT "assignment_generation_outputs_generation_id_output_key_key" UNIQUE (generation_id, output_key),
  CONSTRAINT "assignment_generation_outputs_operation_kind_check" CHECK ((operation_kind = 'build_assignment_artifact'::private.assignment_generation_operation_kind)),
  CONSTRAINT "assignment_generation_outputs_output_key_check" CHECK ((output_key ~ '^[a-z][a-z0-9_-]{0,63}$'::text)),
  CONSTRAINT "assignment_generation_outputs_output_kind_check" CHECK ((output_kind = ANY (ARRAY['download'::text, 'instruction_data'::text]))),
  CONSTRAINT "assignment_generation_outputs_pkey" PRIMARY KEY (output_id)
);

ALTER TABLE "private"."assignment_generation_outputs"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_generation_outputs"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_request_limits" (
  "profile_id"      uuid                       NOT NULL,
  "scope_key"       text                       NOT NULL,
  "recent_requests" timestamp with time zone[] NOT NULL DEFAULT '{}'::timestamp WITH time zone[],
  CONSTRAINT "assignment_request_limits_pkey" PRIMARY KEY (profile_id, scope_key),
  CONSTRAINT "assignment_request_limits_recent_requests_check" CHECK ((cardinality(recent_requests) <= 6)),
  CONSTRAINT "assignment_request_limits_scope_key_check" CHECK (((scope_key = 'generation'::text) OR (scope_key ~ '^submission:[0-9a-f-]{36}$'::text)))
);

ALTER TABLE "private"."assignment_request_limits"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_request_limits"
  FORCE ROW LEVEL SECURITY;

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
    or p_action not in ('read', 'exists', 'renew', 'archive')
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
    end if;
  end loop;
  return v_found;
end
$function$;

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
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_build_claim';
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

  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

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
    runtime_lease_token      uuid,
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
  v_existing_instance private.assignment_vm_instances%rowtype;
  v_capacity private.assignment_vm_capacity%rowtype;
  v_reserved_units bigint;
  v_provisioning_count bigint;
  v_deadline timestamptz;
  v_authorized_at timestamptz;
  v_expires_at timestamptz;
  v_provision_lease_token uuid;
  v_runtime_lease_token uuid;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_process_generation is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_vm_provision_claim';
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

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'provision_vm' then
    raise sqlstate 'PT403' using message = 'vm_provision_operation_required';
  end if;

  insert into private.assignment_vm_capacity (capacity_key)
  values (true)
  on conflict (capacity_key) do nothing;

  select instance.*
  into v_existing_instance
  from private.assignment_vm_instances as instance
  where instance.operation_id = v_operation.operation_id
    and instance.generation_id = v_operation.generation_id
    and instance.profile_id = v_operation.profile_id
    and instance.assignment_id = v_operation.assignment_id
    and instance.course_id = v_operation.course_id
    and instance.operation_kind = v_operation.operation_kind
  for update;

  if v_operation.status = 'claimed'
    and v_operation.worker_host_id = v_worker_host_id
    and v_operation.process_generation = p_process_generation
    and v_operation.lease_expires_at > clock_timestamp()
  then
    if not found or v_existing_instance.state <> 'provisioning' then
      raise sqlstate 'PT409' using message = 'vm_instance_state_conflict';
    end if;

    return query
    select v_existing_instance.instance_id,
           v_operation.operation_id,
           v_operation.generation_id,
           v_operation.assignment_id,
           (
             select version.assignment_version::text
             from private.assignment_generations as generation
             join private.assignment_versions as version
               on version.id = generation.assignment_version_id
              and version.assignment_definition_id = generation.assignment_definition_id
              and version.assignment_key = generation.assignment_key
             where generation.generation_id = v_operation.generation_id
               and generation.profile_id = v_operation.profile_id
               and generation.assignment_id = v_operation.assignment_id
               and generation.course_id = v_operation.course_id
           ),
           v_existing_instance.instance_incarnation,
           v_existing_instance.provision_lease_token,
           v_existing_instance.runtime_lease_token,
           v_existing_instance.provisioning_deadline_at,
           v_existing_instance.expires_at;
    return;
  end if;

  if found then
    raise sqlstate 'PT409' using message = 'vm_instance_recovery_required';
  end if;

  if v_operation.status not in ('queued', 'claimed') then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimable';
  end if;

  if v_operation.status = 'claimed'
    and v_operation.lease_expires_at > clock_timestamp()
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_leased';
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
    or v_generation.backend <> 'vm'
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  if not private.assignment_generation_vm_prerequisites_complete(
    v_generation.generation_id
  ) then
    raise sqlstate 'PT409' using message = 'vm_generation_prerequisites_incomplete';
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

  if exists (
    select 1
    from private.assignment_vm_instances as instance
    where instance.profile_id = v_generation.profile_id
      and instance.state in ('provisioning', 'running', 'stopping', 'unknown', 'cleanup_pending')
  ) then
    raise sqlstate 'PT409' using message = 'learner_vm_instance_exists';
  end if;

  select capacity.*
  into v_capacity
  from private.assignment_vm_capacity as capacity
  where capacity.capacity_key
  for update;

  if not found then
    raise sqlstate 'PT500' using message = 'vm_capacity_configuration_missing';
  end if;

  select coalesce(sum(instance.resource_units), 0)::bigint,
         coalesce(sum(case when instance.state = 'provisioning' then 1 else 0 end), 0)::bigint
  into v_reserved_units, v_provisioning_count
  from private.assignment_vm_instances as instance
  where instance.state in ('provisioning', 'running', 'stopping', 'unknown', 'cleanup_pending');

  if v_reserved_units + 1 > v_capacity.global_resource_limit then
    raise sqlstate 'PT409' using message = 'vm_capacity_unavailable';
  end if;

  if v_provisioning_count >= v_capacity.max_concurrent_provisioning then
    raise sqlstate 'PT409' using message = 'vm_provisioning_capacity_unavailable';
  end if;

  v_deadline := private.effective_assignment_deadline(
    v_generation.assignment_id,
    v_generation.course_id,
    v_generation.profile_id
  );

  if v_deadline is null or v_deadline <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'vm_execution_deadline_required';
  end if;

  v_authorized_at := clock_timestamp();
  v_expires_at := least(
    v_authorized_at + pg_catalog.make_interval(secs => v_capacity.max_lifetime_seconds),
    v_authorized_at + pg_catalog.make_interval(secs => v_capacity.max_absolute_lifetime_seconds),
    v_deadline
  );

  if v_expires_at <= v_authorized_at then
    raise sqlstate 'PT409' using message = 'vm_execution_window_closed';
  end if;

  v_provision_lease_token := gen_random_uuid();
  v_runtime_lease_token := gen_random_uuid();

  update private.assignment_generation_operations as operation
  set status = 'claimed',
      worker_host_id = v_worker_host_id,
      process_generation = p_process_generation,
      lease_token = v_provision_lease_token,
      lease_expires_at = v_authorized_at + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = operation.attempt_count + 1,
      claimed_at = v_authorized_at,
      completed_at = null,
      failed_at = null,
      cancelled_at = null,
      terminal_reason = null
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  insert into private.assignment_vm_instances (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_id,
    operation_kind,
    worker_host_id,
    process_generation,
    provision_lease_token,
    runtime_lease_token,
    state,
    desired_state,
    observed_state,
    cleanup_state,
    resource_units,
    authorized_at,
    provisioning_deadline_at,
    expires_at
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    v_operation.operation_id,
    v_operation.operation_kind,
    v_worker_host_id,
    p_process_generation,
    v_provision_lease_token,
    v_runtime_lease_token,
    'provisioning',
    'running',
    'provisioning',
    'not_needed',
    1,
    v_authorized_at,
    v_authorized_at + pg_catalog.make_interval(secs => v_capacity.provisioning_timeout_seconds),
    v_expires_at
  )
  returning * into v_existing_instance;

  return query
  select v_existing_instance.instance_id,
         v_operation.operation_id,
         v_operation.generation_id,
         v_operation.assignment_id,
         v_assignment_version.assignment_version::text,
         v_existing_instance.instance_incarnation,
         v_existing_instance.provision_lease_token,
         v_existing_instance.runtime_lease_token,
         v_existing_instance.provisioning_deadline_at,
         v_existing_instance.expires_at;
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
        (operation.status = 'claimed' and operation.lease_expires_at <= clock_timestamp()))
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
        (control.status = 'claimed' and control.lease_expires_at <= clock_timestamp()))
    order by requested_at, id
    limit 100
  loop
    begin
      perform 1 from public.courses where id = v_candidate.course_id for update skip locked;
      if not found then continue; end if;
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

ALTER FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_assignment_vm_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_instance_id           uuid,
  p_instance_incarnation  uuid,
  p_provider_instance_ref text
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
    runtime_lease_token   uuid,
    expires_at            timestamp with time zone,
    provider_instance_ref text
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
  v_instance private.assignment_vm_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_provision_lease_token is null
    or p_instance_id is null or p_instance_incarnation is null
    or p_provider_instance_ref is null
  then
    raise sqlstate 'PT400' using message = 'vm_provision_completion_required';
  end if;

  if p_provider_instance_ref <> btrim(p_provider_instance_ref)
    or char_length(p_provider_instance_ref) not between 1 and 255
    or p_provider_instance_ref ~ '[[:cntrl:]]'
  then
    raise sqlstate 'PT400' using message = 'invalid_provider_instance_ref';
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

  if v_operation.status = 'completed' then
    if v_instance.provider_instance_ref <> p_provider_instance_ref
      or v_instance.state <> 'running'
    then
      raise sqlstate 'PT409' using message = 'vm_completion_conflict';
    end if;

    select generation.*
    into v_generation
    from private.assignment_generations as generation
    where generation.generation_id = v_operation.generation_id
      and generation.profile_id = v_operation.profile_id
      and generation.assignment_id = v_operation.assignment_id
      and generation.course_id = v_operation.course_id;

    return query
    select v_instance.instance_id,
           v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text,
           v_generation.slot::text,
           v_instance.state::text,
           v_instance.instance_incarnation,
           v_instance.runtime_lease_token,
           v_instance.expires_at,
           v_instance.provider_instance_ref;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  if v_instance.provisioning_deadline_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'vm_provisioning_timeout';
  end if;

  if v_instance.state <> 'provisioning'
    or v_instance.provision_lease_token <> p_provision_lease_token
  then
    raise sqlstate 'PT409' using message = 'vm_instance_state_conflict';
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
    or v_generation.backend <> 'vm'
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  if not private.worker_supports_assignment_version(v_worker_host_id, v_generation.assignment_version_id) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  if v_instance.expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'vm_execution_window_closed';
  end if;

  if not private.assignment_generation_vm_prerequisites_complete(
    v_generation.generation_id
  ) then
    raise sqlstate 'PT409' using message = 'vm_generation_prerequisites_incomplete';
  end if;

  update private.assignment_vm_instances as instance
  set state = 'running',
      desired_state = 'running',
      observed_state = 'running',
      cleanup_state = 'not_needed',
      provider_instance_ref = p_provider_instance_ref,
      ready_at = clock_timestamp(),
      last_heartbeat_at = clock_timestamp()
  where instance.instance_id = v_instance.instance_id
  returning instance.* into v_instance;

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

  update private.assignment_generation_operations as operation
  set status = 'completed',
      completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  return query
  select v_instance.instance_id,
         v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text,
         v_generation.slot::text,
         v_instance.state::text,
         v_instance.instance_incarnation,
         v_instance.runtime_lease_token,
         v_instance.expires_at,
         v_instance.provider_instance_ref;
end
$function$;

CREATE OR REPLACE FUNCTION private.consume_assignment_request_limit (
  p_profile_id    uuid,
  p_assignment_id uuid DEFAULT NULL::uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_scope text := case when p_assignment_id is null then 'generation'
    else 'submission:' || p_assignment_id::text end;
  v_limit integer := case when p_assignment_id is null then 6 else 2 end;
  v_window interval := case when p_assignment_id is null then interval '1 hour' else interval '1 minute' end;
  v_recent timestamptz[];
  v_now timestamptz;
begin
  insert into private.assignment_request_limits(profile_id, scope_key)
  values (p_profile_id, v_scope) on conflict do nothing;
  select recent_requests into v_recent from private.assignment_request_limits
  where profile_id = p_profile_id and scope_key = v_scope for update;
  v_now := clock_timestamp();
  select coalesce(array_agg(requested_at), '{}'::timestamptz[]) into v_recent
  from unnest(v_recent) as request(requested_at)
  where requested_at > v_now - v_window;
  if cardinality(v_recent) >= v_limit then
    raise sqlstate 'PT429' using message = 'assignment_request_rate_limited';
  end if;
  update private.assignment_request_limits
  set recent_requests = array_append(v_recent, v_now)
  where profile_id = p_profile_id and scope_key = v_scope;
end
$function$;

ALTER FUNCTION "private"."consume_assignment_request_limit"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.enqueue_assignment_generation_operation (
  p_generation_id uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  return private.enqueue_assignment_operation(p_generation_id, 'build_assignment_artifact');
end
$function$;

CREATE OR REPLACE FUNCTION private.enqueue_assignment_operation (
  p_generation_id  uuid,
  p_operation_kind private.assignment_generation_operation_kind
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_generation private.assignment_generations%rowtype;
  v_operation_id uuid;
  v_assignment_version text;
  v_inserted boolean := false;
  v_queue text;
begin
  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = p_generation_id
    and generation.slot = 'pending'
    and generation.status = 'pending';

  if not found then
    raise sqlstate 'PT404' using message = 'pending_generation_not_found';
  end if;

  if p_operation_kind = 'build_assignment_artifact'
    and v_generation.backend not in ('artifact', 'vm')
  then
    raise sqlstate 'PT400' using message = 'artifact_operation_backend_mismatch';
  elsif p_operation_kind = 'provision_vm'
    and v_generation.backend <> 'vm'
  then
    raise sqlstate 'PT400' using message = 'vm_operation_backend_mismatch';
  end if;

  v_queue := case p_operation_kind
    when 'build_assignment_artifact' then 'build_assignment_artifact'
    when 'provision_vm' then 'provision_vm'
  end;

  select version.assignment_version::text
  into v_assignment_version
  from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id
    and version.assignment_definition_id = v_generation.assignment_definition_id
    and version.assignment_key = v_generation.assignment_key;

  insert into private.assignment_generation_operations (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_kind
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    p_operation_kind
  )
  on conflict (generation_id, operation_kind) do nothing
  returning operation_id into v_operation_id;

  if v_operation_id is null then
    select operation.operation_id
    into strict v_operation_id
    from private.assignment_generation_operations as operation
    where operation.generation_id = v_generation.generation_id
      and operation.operation_kind = p_operation_kind;
  else
    v_inserted := true;
  end if;

  if v_inserted then
    perform private.send_work(
      v_queue,
      pg_catalog.jsonb_build_object(
        'queue_message_schema_version', 1,
        'operation_id', v_operation_id,
        'generation_id', v_generation.generation_id,
        'assignment_id', v_generation.assignment_id,
        'assignment_version', v_assignment_version,
        'backend', v_generation.backend::text,
        'operation', p_operation_kind::text
      )
    );
  end if;

  return v_operation_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.get_assignment_work_input (
  p_operation_id uuid,
  p_lease_token  uuid
)
  RETURNS TABLE (
    input_schema_version integer,
    generation_id        uuid,
    assignment_key       text,
    assignment_version   text,
    backend              text,
    source_ref           text,
    source_digest        text,
    image_ref            text,
    image_digest         text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operation private.assignment_generation_operations%rowtype;
  v_host private.worker_hosts%rowtype;
begin
  perform private.lock_assignment_execution(operation.course_id, operation.profile_id, true)
  from private.assignment_generation_operations as operation where operation.operation_id = p_operation_id;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  select * into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id and operation.status = 'claimed'
    and operation.worker_host_id = v_host.worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_lease_token and operation.lease_expires_at > clock_timestamp()
    and v_host.status = 'active'
    and ((v_host.worker_kind = 'artifact_builder' and operation.operation_kind = 'build_assignment_artifact')
      or (v_host.worker_kind = 'vm_worker' and operation.operation_kind = 'provision_vm'));
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
  return query
  select 1, generation.generation_id, generation.assignment_key::text,
    version.assignment_version::text, generation.backend::text,
    case when v_host.worker_kind = 'artifact_builder' then release.artifact_ref end,
    case when v_host.worker_kind = 'artifact_builder' then release.course_release_digest end,
    case when v_host.worker_kind = 'vm_worker' then artifact.artifact_ref end,
    case when v_host.worker_kind = 'vm_worker' then artifact.artifact_digest end
  from private.assignment_generations as generation
  join private.assignment_versions as version on version.id = generation.assignment_version_id
  join private.course_definition_releases as release on release.id = generation.course_definition_release_id
  left join private.assignment_generation_artifacts as artifact on artifact.generation_id = generation.generation_id
  where generation.generation_id = v_operation.generation_id
    and generation.slot = 'pending' and generation.status = 'pending'
    and private.worker_supports_assignment_version(v_host.worker_host_id, version.id);
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
end
$function$;

ALTER FUNCTION "private"."get_assignment_work_input"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.reconcile_assignment_generation_work (
  p_limit integer DEFAULT 100
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_candidate record;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_deadline timestamptz;
  v_reason text;
  v_wait_seconds integer;
  v_processed integer := 0;
begin
  if p_limit is null or p_limit not between 1 and 1000 then
    raise sqlstate 'PT400' using message = 'invalid_generation_reconciliation_batch_size';
  end if;
  select capacity_wait_seconds into v_wait_seconds from private.assignment_vm_capacity where capacity_key;
  v_wait_seconds := coalesce(v_wait_seconds, 900);
  for v_candidate in
    select operation_id, course_id from private.assignment_generation_operations
    where status in ('queued', 'claimed') order by requested_at, operation_id limit p_limit
  loop
    perform 1 from public.courses where id = v_candidate.course_id for update skip locked;
    if not found then continue; end if;
    select * into v_operation from private.assignment_generation_operations
    where operation_id = v_candidate.operation_id for update;
    if v_operation.status not in ('queued', 'claimed') then continue; end if;
    select * into strict v_generation from private.assignment_generations
    where generation_id = v_operation.generation_id for update;
    v_deadline := private.effective_assignment_deadline(v_generation.assignment_id, v_generation.course_id, v_generation.profile_id);
    v_reason := null;
    if v_generation.status <> 'pending' or v_generation.slot is distinct from 'pending' then
      v_reason := 'generation no longer pending';
    elsif not exists (select 1 from public.course_memberships
      where course_id = v_generation.course_id and profile_id = v_generation.profile_id
        and role = 'learner' and status = 'active') then
      v_reason := 'assignment membership revoked';
    elsif v_deadline is not null and v_deadline <= clock_timestamp() then
      v_reason := 'assignment deadline closed';
    elsif exists (select 1 from private.assignment_learner_states
      where profile_id = v_generation.profile_id and assignment_id = v_generation.assignment_id
        and generation_locked_at is not null) then
      v_reason := 'required_subparts_verified';
    elsif exists (select 1 from private.assignment_vm_instances where operation_id = v_operation.operation_id) then
      continue; -- Never discard a physical reservation or re-place an existing VM.
    elsif v_operation.status = 'queued'
      and v_operation.requested_at <= clock_timestamp() - make_interval(secs => v_wait_seconds) then
      v_reason := 'assignment queue wait expired';
    elsif v_operation.status = 'claimed' and v_operation.lease_expires_at <= clock_timestamp()
      and v_operation.attempt_count >= 3 then
      v_reason := 'assignment worker retry limit reached';
    end if;

    if v_reason is not null then
      update private.assignment_generations set slot = null, status = 'cancelled',
        cancelled_at = clock_timestamp(), terminal_reason = v_reason
      where generation_id = v_generation.generation_id and status = 'pending';
      update private.assignment_generation_operations set status = 'cancelled',
        cancelled_at = clock_timestamp(), terminal_reason = v_reason
      where generation_id = v_generation.generation_id and status in ('queued', 'claimed');
      update private.assignment_vm_instances set state = 'cleanup_pending',
        desired_state = 'cleanup_requested', observed_state = 'unknown', cleanup_state = 'pending',
        failure_reason = v_reason
      where generation_id = v_generation.generation_id
        and state in ('provisioning', 'running', 'unknown', 'stopping', 'cleanup_pending');
      v_processed := v_processed + 1;
      continue;
    end if;
    if v_operation.status = 'claimed' then
      if v_operation.lease_expires_at > clock_timestamp() then continue; end if;
      update private.assignment_generation_operations set status = 'queued', worker_host_id = null,
        process_generation = null, lease_token = null, lease_expires_at = null, claimed_at = null
      where operation_id = v_operation.operation_id;
    end if;
    if not private.assignment_queue_delivery(v_operation.operation_kind::text, v_operation.operation_id, 'exists') then
      perform private.send_work(v_operation.operation_kind::text, jsonb_build_object(
        'queue_message_schema_version', 1, 'operation_id', v_operation.operation_id));
      v_processed := v_processed + 1;
    end if;
  end loop;
  return v_processed;
end
$function$;

ALTER FUNCTION "private"."reconcile_assignment_generation_work"(integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.reconcile_assignment_vm_instances (
  p_limit integer DEFAULT 100
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_limit integer;
  v_now timestamptz;
  v_processed integer := 0;
  v_cleanup_required boolean;
  v_access_revoked boolean;
  v_deadline timestamptz;
  v_reason text;
  v_pending_generation_id uuid;
  v_control_kind private.assignment_vm_control_kind;
  v_successor_generation_id uuid;
  v_reconcile_key private.assignment_idempotency_key;
  v_instance private.assignment_vm_instances%rowtype;
  v_open_control private.assignment_vm_control_operations%rowtype;
  v_latest_control private.assignment_vm_control_operations%rowtype;
  v_new_control private.assignment_vm_control_operations%rowtype;
begin
  v_limit := coalesce(p_limit, 100);
  if v_limit < 1 or v_limit > 1000 then
    raise sqlstate 'PT400' using message = 'invalid_vm_reconciliation_batch_size';
  end if;

  v_now := clock_timestamp();

  for v_instance in
    select instance.*
    from private.assignment_vm_instances as instance
    where (
      (instance.state in ('provisioning', 'running', 'unknown') and not exists (
        select 1 from public.course_memberships as membership
        where membership.course_id = instance.course_id
          and membership.profile_id = instance.profile_id
          and membership.role = 'learner' and membership.status = 'active'
      ))
      or
      (
        instance.state = 'provisioning'
        and (
          instance.provisioning_deadline_at <= v_now
          or instance.expires_at <= v_now
        )
      )
      or (
        instance.state in ('running', 'unknown')
        and instance.expires_at <= v_now
      )
      or (
        instance.state in ('stopping', 'cleanup_pending')
        and instance.cleanup_state = 'pending'
      )
      or (
        instance.state = 'running'
        and coalesce(
          instance.last_heartbeat_at,
          instance.ready_at,
          instance.created_at
        ) <= v_now - interval '5 minutes'
      )
    )
    order by instance.expires_at, instance.created_at, instance.instance_id
    limit v_limit
  loop
    -- Membership transitions and worker RPCs lock the course first. Re-read
    -- the instance after acquiring it; a candidate may have changed meanwhile.
    perform 1 from public.courses where id = v_instance.course_id
    for update skip locked;
    if not found then
      continue;
    end if;
    select instance.* into v_instance
    from private.assignment_vm_instances as instance
    where instance.instance_id = v_instance.instance_id
    for update;

    v_access_revoked := not exists (
      select 1 from public.course_memberships as membership
      where membership.course_id = v_instance.course_id
        and membership.profile_id = v_instance.profile_id
        and membership.role = 'learner' and membership.status = 'active'
    );
    v_cleanup_required :=
      (v_access_revoked and v_instance.state in ('provisioning', 'running', 'unknown')) or
      (
        v_instance.state = 'provisioning'
        and (
          v_instance.provisioning_deadline_at <= v_now
          or v_instance.expires_at <= v_now
        )
      )
      or (
        v_instance.state in ('running', 'unknown')
        and v_instance.expires_at <= v_now
      )
      or (
        v_instance.state in ('stopping', 'cleanup_pending')
        and v_instance.cleanup_state = 'pending'
      );

    if v_cleanup_required then
      v_deadline := private.effective_assignment_deadline(
        v_instance.assignment_id,
        v_instance.course_id,
        v_instance.profile_id
      );

      if v_access_revoked then
        v_reason := 'assignment membership revoked';
        perform private.cancel_assignment_vm_generation(v_instance.generation_id, v_reason);
      elsif v_instance.state = 'provisioning'
        and (
          v_instance.provisioning_deadline_at <= v_now
          or v_instance.expires_at <= v_now
        )
      then
        v_reason := 'vm provisioning expired';
        perform private.cancel_assignment_vm_generation(
          v_instance.generation_id,
          v_reason
        );
      elsif v_instance.state in ('running', 'unknown')
        and v_instance.expires_at <= v_now
      then
        v_reason := 'vm execution window expired';
      else
        v_reason := 'vm cleanup remains unconfirmed';
      end if;

      -- A closed submission deadline abandons only the pending generation
      -- belonging to this instance. Other assignments for the same learner
      -- remain independent and are not cancelled by this sweep.
      if v_access_revoked or (v_deadline is not null and v_deadline <= v_now) then
        for v_pending_generation_id in
          select generation.generation_id
          from private.assignment_generations as generation
          where generation.profile_id = v_instance.profile_id
            and generation.assignment_id = v_instance.assignment_id
            and generation.course_id = v_instance.course_id
            and generation.slot = 'pending'
          for update
        loop
          perform private.cancel_assignment_vm_generation(
            v_pending_generation_id,
            case when v_access_revoked then 'assignment membership revoked' else 'assignment deadline closed' end
          );
        end loop;
      end if;

      update private.assignment_vm_instances as instance
      set state = 'cleanup_pending',
          desired_state = 'cleanup_requested',
          observed_state = 'unknown',
          cleanup_state = 'pending',
          failure_reason = coalesce(instance.failure_reason, v_reason)
      where instance.instance_id = v_instance.instance_id
        and instance.instance_incarnation = v_instance.instance_incarnation;

      select control.*
      into v_open_control
      from private.assignment_vm_control_operations as control
      where control.instance_id = v_instance.instance_id
        and control.instance_incarnation = v_instance.instance_incarnation
        and control.status in ('queued', 'claimed')
      order by control.requested_at desc, control.control_operation_id desc
      limit 1
      for update;

      if found then
        if (
          v_open_control.status = 'queued'
          and (
            v_open_control.last_enqueued_at is null
            or v_open_control.last_enqueued_at <= v_now - interval '5 minutes'
          )
        )
          or (
            v_open_control.status = 'claimed'
            and v_open_control.lease_expires_at <= v_now
            and (
              v_open_control.last_enqueued_at is null
              or v_open_control.last_enqueued_at <= v_now - interval '5 minutes'
            )
          )
        then
          perform private.send_work(
            'cleanup_vm',
            pg_catalog.jsonb_build_object(
              'queue_message_schema_version', 1,
              'control_operation_id', v_open_control.control_operation_id,
              'instance_id', v_open_control.instance_id,
              'instance_incarnation', v_open_control.instance_incarnation,
              'operation', 'cleanup_vm'
            )
          );
          update private.assignment_vm_control_operations as control
          set last_enqueued_at = v_now
          where control.control_operation_id = v_open_control.control_operation_id;
        end if;
      else
        -- A failed cleanup is retried with a new durable control operation.
        -- A failed restart retains its pending successor; a stop or a
        -- deadline-closed successor becomes a dominating stop retry.
        select control.*
        into v_latest_control
        from private.assignment_vm_control_operations as control
        where control.instance_id = v_instance.instance_id
          and control.instance_incarnation = v_instance.instance_incarnation
        order by control.requested_at desc, control.control_operation_id desc
        limit 1
        for update;

        v_control_kind := 'stop';
        v_successor_generation_id := null;
        if found
          and v_latest_control.control_kind = 'restart'
          and v_latest_control.successor_generation_id is not null
          and (v_deadline is null or v_deadline > v_now)
          and exists (
            select 1
            from private.assignment_generations as successor
            where successor.generation_id = v_latest_control.successor_generation_id
              and successor.slot = 'pending'
              and successor.status = 'pending'
          )
        then
          v_control_kind := 'restart';
          v_successor_generation_id := v_latest_control.successor_generation_id;
        elsif found
          and v_latest_control.successor_generation_id is not null
          and exists (
            select 1
            from private.assignment_generations as successor
            where successor.generation_id = v_latest_control.successor_generation_id
              and successor.slot = 'pending'
              and successor.status = 'pending'
          )
          and v_deadline is not null
          and v_deadline <= v_now
        then
          perform private.cancel_assignment_vm_generation(
            v_latest_control.successor_generation_id,
            'assignment deadline closed'
          );
        end if;

        v_reconcile_key := (
          'reconcile-' || v_instance.instance_id::text || '-' ||
          v_instance.instance_incarnation::text || '-' ||
          coalesce(v_latest_control.control_operation_id::text, 'initial')
        )::private.assignment_idempotency_key;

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
          v_control_kind,
          'queued',
          v_successor_generation_id,
          v_reconcile_key
        )
        on conflict (profile_id, request_idempotency_key) do nothing
        returning * into v_new_control;

        if not found then
          select control.*
          into strict v_new_control
          from private.assignment_vm_control_operations as control
          where control.profile_id = v_instance.profile_id
            and control.request_idempotency_key = v_reconcile_key
          for update;
        end if;

        perform private.send_work(
          'cleanup_vm',
          pg_catalog.jsonb_build_object(
            'queue_message_schema_version', 1,
            'control_operation_id', v_new_control.control_operation_id,
            'instance_id', v_new_control.instance_id,
            'instance_incarnation', v_new_control.instance_incarnation,
            'operation', 'cleanup_vm'
          )
        );
        update private.assignment_vm_control_operations as control
        set last_enqueued_at = v_now
        where control.control_operation_id = v_new_control.control_operation_id;
      end if;

      v_processed := v_processed + 1;
    elsif v_instance.state = 'running'
      and coalesce(
        v_instance.last_heartbeat_at,
        v_instance.ready_at,
        v_instance.created_at
      ) <= v_now - interval '5 minutes'
    then
      -- A missed heartbeat changes only the observation. The reservation
      -- remains held and no replacement is admitted until explicit expiry
      -- or confirmed cleanup.
      update private.assignment_vm_instances as instance
      set state = 'unknown',
          observed_state = 'unknown'
      where instance.instance_id = v_instance.instance_id
        and instance.instance_incarnation = v_instance.instance_incarnation;
      v_processed := v_processed + 1;
    end if;
  end loop;

  return v_processed;
end
$function$;

CREATE OR REPLACE FUNCTION private.register_assignment_generation_output (
  p_operation_id     uuid,
  p_lease_token      uuid,
  p_output_key       text,
  p_output_kind      text,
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
  v_operation private.assignment_generation_operations%rowtype;
  v_output private.assignment_generation_outputs%rowtype;
begin
  perform 1 from private.get_assignment_work_input(p_operation_id, p_lease_token);
  select * into v_operation from private.assignment_generation_operations
  where operation_id = p_operation_id and operation_kind = 'build_assignment_artifact';
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
  insert into private.assignment_generation_outputs (
    generation_id, profile_id, assignment_id, course_id, operation_id,
    output_key, output_kind, object_ref, object_digest, size_bytes, instruction_data
  ) values (v_operation.generation_id, v_operation.profile_id, v_operation.assignment_id,
    v_operation.course_id, v_operation.operation_id, p_output_key, p_output_kind,
    p_object_ref, p_object_digest, p_size_bytes, p_instruction_data)
  on conflict (generation_id, output_key) do nothing returning * into v_output;
  if not found then
    select * into strict v_output from private.assignment_generation_outputs
    where generation_id = v_operation.generation_id and output_key = p_output_key;
    if v_output.output_kind is distinct from p_output_kind or v_output.object_ref is distinct from p_object_ref
      or v_output.object_digest is distinct from p_object_digest or v_output.size_bytes is distinct from p_size_bytes
      or v_output.instruction_data is distinct from p_instruction_data then
      raise sqlstate 'PT409' using message = 'assignment_output_conflict';
    end if;
  end if;
  return v_output.output_id;
end
$function$;

ALTER FUNCTION "private"."register_assignment_generation_output"(uuid, uuid, text, text, text, text, bigint, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.sync_assignment_queue_delivery()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_queue text;
  v_id uuid;
begin
  if tg_table_name = 'assignment_vm_control_operations' then
    v_queue := 'cleanup_vm';
    v_id := new.control_operation_id;
  else
    v_queue := new.operation_kind::text;
    v_id := new.operation_id;
  end if;
  if new.status::text in ('completed', 'failed', 'cancelled') then
    perform private.assignment_queue_delivery(v_queue, v_id, 'archive');
  elsif new.status::text = 'claimed' then
    perform private.assignment_queue_delivery(v_queue, v_id, 'renew',
      greatest(1, least(3600, ceil(extract(epoch from new.lease_expires_at - clock_timestamp()))::integer)));
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."sync_assignment_queue_delivery"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.worker_supports_assignment_version (
  p_worker_host_id uuid,
  p_version_id     uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (private.assignment_versions VERSION
              JOIN private.worker_assignment_support SUPPORT
                ON
                (((support.worker_host_id = worker_supports_assignment_version.p_worker_host_id) AND (support.assignment_backend = version.backend) AND
                private.assignment_version_satisfies_range(version.assignment_version, support.assignment_version_range) AND (support.capabilities @> version.required_capabilities)
                AND (support.labels @> version.required_labels))))
           WHERE (version.id = worker_supports_assignment_version.p_version_id)))
  AS "exists";
END;

ALTER FUNCTION "private"."worker_supports_assignment_version"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_outputs (
  p_assignment_id uuid
)
  RETURNS TABLE (
    output_id        uuid,
    output_key       text,
    output_kind      text,
    object_digest    text,
    size_bytes       bigint,
    instruction_data jsonb
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_profile_id uuid := private.current_profile_id();
begin
  if not exists (
    select 1 from private.assignments as assignment
    join public.course_memberships as membership on membership.course_id = assignment.course_id
      and membership.profile_id = v_profile_id and membership.role = 'learner' and membership.status = 'active'
    where assignment.id = p_assignment_id
  ) then raise sqlstate 'PT404' using message = 'assignment_not_found'; end if;
  return query
  select output.output_id, output.output_key, output.output_kind,
    output.object_digest, output.size_bytes, output.instruction_data
  from private.assignment_generation_outputs as output
  join private.assignment_generations as generation on generation.generation_id = output.generation_id
  join private.assignment_generation_artifacts as artifact on artifact.generation_id = output.generation_id
  where output.profile_id = v_profile_id and output.assignment_id = p_assignment_id
    and generation.slot = 'current' and generation.status = 'ready'
  order by output.output_key;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_outputs"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_assignment_generation (
  p_assignment_id      uuid,
  p_assignment_version text,
  p_idempotency_key    text
)
  RETURNS TABLE (
    assignment_id      uuid,
    assignment_key     text,
    assignment_version text,
    backend            text,
    generation_id      uuid,
    status             text,
    slot               text,
    requested_at       timestamp with time zone,
    ready_at           timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_requested_version private.assignment_semver;
  v_idempotency_key private.assignment_idempotency_key;
  v_assignment private.assignments%rowtype;
  v_assignment_version private.assignment_semver;
  v_backend private.assignment_backend;
  v_state private.assignment_learner_states%rowtype;
  v_existing_generation private.assignment_generations%rowtype;
  v_current_generation private.assignment_generations%rowtype;
  v_deadline timestamptz;
  v_generation private.assignment_generations%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_assignment_execution(assignment.course_id, v_actor_profile_id, false)
  from private.assignments as assignment where assignment.id = p_assignment_id;

  -- Resolve membership before validating caller-supplied version/key domains.
  -- An unauthorized assignment therefore has one stable outward error.
  select assignment.*
  into v_assignment
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id
  for update of course, assignment;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  if p_assignment_version is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'generation_request_required';
  end if;

  v_requested_version := p_assignment_version::private.assignment_semver;
  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;

  select version.assignment_version, version.backend
  into v_assignment_version, v_backend
  from private.assignment_versions as version
  where version.id = v_assignment.assignment_version_id
    and version.assignment_definition_id = v_assignment.assignment_definition_id
    and version.assignment_key = v_assignment.assignment_key;

  -- This row is the serialization point for current/pending replacement
  -- requests and the future grading/promotion transaction.
  insert into private.assignment_learner_states (
    profile_id,
    assignment_id,
    course_id
  )
  values (
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id
  )
  on conflict on constraint assignment_learner_states_pkey do nothing;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_actor_profile_id
    and state.assignment_id = v_assignment.id
  for update;

  -- Matching retries are returned after current authorization, even when the
  -- original generation is now superseded or the deadline has passed.
  select generation.*
  into v_existing_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.request_idempotency_key = v_idempotency_key;

  if found then
    if not exists (
      select 1
      from private.assignment_versions as version
      where version.id = v_existing_generation.assignment_version_id
        and version.assignment_definition_id = v_existing_generation.assignment_definition_id
        and version.assignment_key = v_existing_generation.assignment_key
        and version.assignment_version = v_requested_version
    ) then
      raise sqlstate 'PT409' using message = 'generation_idempotency_conflict';
    end if;

    return query
    select v_existing_generation.assignment_id,
           v_existing_generation.assignment_key::text,
           version.assignment_version::text,
           v_existing_generation.backend::text,
           v_existing_generation.generation_id,
           v_existing_generation.status::text,
           v_existing_generation.slot::text,
           v_existing_generation.requested_at,
           v_existing_generation.ready_at
    from private.assignment_versions as version
    where version.id = v_existing_generation.assignment_version_id
      and version.assignment_definition_id = v_existing_generation.assignment_definition_id
      and version.assignment_key = v_existing_generation.assignment_key;
    return;
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  if v_assignment.availability <> 'enabled' then
    raise sqlstate 'PT409' using message = 'assignment_unavailable';
  end if;

  if v_requested_version <> v_assignment_version then
    raise sqlstate 'PT409' using message = 'assignment_version_mismatch';
  end if;

  v_deadline := private.effective_assignment_deadline(
    v_assignment.id,
    v_assignment.course_id,
    v_actor_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'assignment_deadline_closed';
  end if;

  if exists (
    select 1
    from private.assignment_generations as generation
    where generation.profile_id = v_actor_profile_id
      and generation.assignment_id = v_assignment.id
      and generation.slot = 'pending'
  ) then
    raise sqlstate 'PT409' using message = 'generation_already_pending';
  end if;

  if v_backend = 'vm' then
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(
        'pending-vm-generation:' || v_actor_profile_id::text,
        0
      )
    );

    if exists (
      select 1
      from private.assignment_generations as generation
      where generation.profile_id = v_actor_profile_id
        and generation.backend = 'vm'
        and generation.slot = 'pending'
    ) then
      raise sqlstate 'PT409' using message = 'vm_generation_already_pending';
    end if;
  end if;

  select generation.*
  into v_current_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.slot = 'current'
  for update;

  perform private.consume_assignment_request_limit(v_actor_profile_id);

  insert into private.assignment_generations (
    profile_id,
    assignment_id,
    course_id,
    course_definition_key,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    assignment_key,
    backend,
    slot,
    status,
    request_idempotency_key
  )
  values (
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id,
    v_assignment.course_definition_key,
    v_assignment.course_definition_release_id,
    v_assignment.assignment_definition_id,
    v_assignment.assignment_version_id,
    v_assignment.assignment_key,
    v_backend,
    'pending',
    'pending',
    v_idempotency_key
  )
  returning * into v_generation;

  -- Static assignments have no external work, so their candidate is
  -- completed and promoted within this same transaction. Artifact and VM
  -- candidates remain pending until the orchestration stage completes them.
  if v_backend = 'static' then
    if v_current_generation.generation_id is not null then
      update private.assignment_generations as generation
      set slot = null,
          status = 'superseded',
          superseded_at = clock_timestamp()
      where generation.generation_id = v_current_generation.generation_id;
    end if;

    update private.assignment_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning * into v_generation;
  else
    perform private.enqueue_assignment_generation_operation(v_generation.generation_id);
  end if;

  return query
  select v_generation.assignment_id,
         v_generation.assignment_key::text,
         v_assignment_version::text,
         v_generation.backend::text,
         v_generation.generation_id,
         v_generation.status::text,
         v_generation.slot::text,
         v_generation.requested_at,
         v_generation.ready_at;
end
$function$;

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
    and control.request_idempotency_key = v_idempotency_key
  for update;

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
    and control.request_idempotency_key = v_idempotency_key
  for update;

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

CREATE OR REPLACE FUNCTION public.submit_assignment_answer (
  p_assignment_id   uuid,
  p_answer          text,
  p_idempotency_key text,
  p_subpart_key     text DEFAULT NULL::text
)
  RETURNS TABLE (
    submission_id  uuid,
    assignment_id  uuid,
    subpart_key    text,
    verdict        text,
    points_awarded integer,
    attempt_number integer,
    generation_id  uuid,
    submitted_at   timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_requested_subpart_key private.assignment_subpart_key;
  v_idempotency_key private.assignment_idempotency_key;
  v_assignment private.assignments%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_subpart private.assignment_version_subparts%rowtype;
  v_existing_submission private.assignment_submissions%rowtype;
  v_existing_answer private.assignment_submission_answers%rowtype;
  v_verifier private.assignment_verifiers%rowtype;
  v_fingerprint_pepper_key_id uuid;
  v_submission_fingerprint bytea;
  v_normalized_answer text;
  v_computed_digest bytea;
  v_submission_verdict private.assignment_submission_verdict;
  v_submitted_verifier_id uuid;
  v_points_awarded integer := 0;
  v_attempt_number integer;
  v_answer_subpart_count integer;
  v_already_completed boolean := false;
  v_grading_event_id bigint;
  v_deadline timestamptz;
  v_retention_until timestamptz;
  v_submission private.assignment_submissions%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_assignment_execution(assignment.course_id, v_actor_profile_id, false)
  from private.assignments as assignment where assignment.id = p_assignment_id;

  -- Assignment and active learner membership are resolved before validating
  -- any answer, idempotency, or subpart input.
  select assignment.*
  into v_assignment
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id
  for update of course, assignment;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  if p_answer is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'submission_required';
  end if;

  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;
  if p_subpart_key is not null then
    v_requested_subpart_key := p_subpart_key::private.assignment_subpart_key;
  end if;

  -- All mutable grading operations serialize on this row. A missing row means
  -- the learner has not requested a generation, so no answer can be graded.
  perform 1
  from private.assignment_learner_states as state
  where state.profile_id = v_actor_profile_id
    and state.assignment_id = v_assignment.id
    and state.course_id = v_assignment.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_generation_required';
  end if;

  -- Matching retries are authorized first and returned before generation,
  -- deadline, or verifier checks. This preserves the original outcome after
  -- a supersession or a closed deadline.
  select submission.*
  into v_existing_submission
  from private.assignment_submissions as submission
  where submission.profile_id = v_actor_profile_id
    and submission.assignment_id = v_assignment.id
    and submission.idempotency_key = v_idempotency_key;

  if found then
    if v_requested_subpart_key is not null
      and v_existing_submission.subpart_key <> v_requested_subpart_key
    then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    select answer.*
    into v_existing_answer
    from private.assignment_submission_answers as answer
    where answer.submission_id = v_existing_submission.submission_id;

    if found then
      if v_existing_answer.submitted_answer is distinct from p_answer then
        raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
      end if;
    elsif private.assignment_submission_fingerprint(
      v_existing_submission.fingerprint_pepper_key_id,
      v_existing_submission.assignment_id::text || ':' || v_existing_submission.subpart_id::text,
      p_answer
    ) is distinct from v_existing_submission.submission_fingerprint then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    return query
    select v_existing_submission.submission_id,
         v_existing_submission.assignment_id,
         v_existing_submission.subpart_key::text,
         v_existing_submission.verdict::text,
         v_existing_submission.points_awarded::integer,
         v_existing_submission.attempt_number::integer,
           v_existing_submission.generation_id,
           v_existing_submission.submitted_at;
    return;
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.course_id = v_assignment.course_id
    and generation.slot = 'current'
    and generation.status = 'ready'
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_generation_required';
  end if;

  if v_requested_subpart_key is null then
    select count(*)::integer
    into v_answer_subpart_count
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    if v_answer_subpart_count <> 1 then
      raise sqlstate 'PT400' using message = 'answer_subpart_required';
    end if;

    select subpart.*
    into v_subpart
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');
  else
    select subpart.*
    into v_subpart
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_key = v_requested_subpart_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    if not found then
      raise sqlstate 'PT404' using message = 'assignment_subpart_not_found';
    end if;
  end if;

  v_deadline := private.effective_assignment_deadline(
    v_assignment.id,
    v_assignment.course_id,
    v_actor_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'assignment_deadline_closed';
  end if;

  perform private.consume_assignment_request_limit(v_actor_profile_id, v_assignment.id);

  if octet_length(p_answer) > 65536 then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  select pepper.pepper_key_id
  into v_fingerprint_pepper_key_id
  from private.assignment_verifier_peppers as pepper
  where pepper.status = 'active'
  order by pepper.created_at desc, pepper.pepper_key_id desc
  limit 1;

  if not found then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  v_normalized_answer := private.normalize_assignment_answer(
    v_subpart.normalizer,
    p_answer
  );

  if octet_length(p_answer) > v_subpart.max_answer_bytes
    or octet_length(v_normalized_answer) > v_subpart.max_answer_bytes
  then
    v_submission_verdict := 'invalid_format';
  else
    if v_subpart.verifier_kind = 'shared' then
      select verifier.*
      into v_verifier
      from private.assignment_verifiers as verifier
      where verifier.verifier_kind = 'shared'
        and verifier.assignment_version_id = v_generation.assignment_version_id
        and verifier.assignment_definition_id = v_generation.assignment_definition_id
        and verifier.assignment_key = v_generation.assignment_key
        and verifier.subpart_id = v_subpart.id
        and verifier.subpart_key = v_subpart.subpart_key
        and verifier.generation_id is null;
    else
      select verifier.*
      into v_verifier
      from private.assignment_verifiers as verifier
      where verifier.verifier_kind = 'generated'
        and verifier.assignment_version_id = v_generation.assignment_version_id
        and verifier.assignment_definition_id = v_generation.assignment_definition_id
        and verifier.assignment_key = v_generation.assignment_key
        and verifier.subpart_id = v_subpart.id
        and verifier.subpart_key = v_subpart.subpart_key
        and verifier.generation_id = v_generation.generation_id
        and verifier.profile_id = v_actor_profile_id
        and verifier.assignment_id = v_assignment.id
        and verifier.course_id = v_assignment.course_id;
    end if;

    if not found then
      v_submission_verdict := 'verifier_error';
    else
      v_computed_digest := private.assignment_hmac_digest(
        v_verifier.pepper_key_id,
        v_normalized_answer
      );

      if v_computed_digest is null then
        v_submission_verdict := 'verifier_error';
      elsif v_computed_digest = v_verifier.expected_digest then
        v_submission_verdict := 'correct';
        v_submitted_verifier_id := v_verifier.verifier_id;
      else
        v_submission_verdict := 'incorrect';
        v_submitted_verifier_id := v_verifier.verifier_id;
      end if;
    end if;
  end if;

  v_submission_fingerprint := private.assignment_submission_fingerprint(
    v_fingerprint_pepper_key_id,
    v_assignment.id::text || ':' || v_subpart.id::text,
    p_answer
  );

  if v_submission_fingerprint is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  select coalesce(max(submission.attempt_number), 0) + 1
  into v_attempt_number
  from private.assignment_submissions as submission
  where submission.profile_id = v_actor_profile_id
    and submission.assignment_id = v_assignment.id
    and submission.subpart_key = v_subpart.subpart_key;

  select exists (
    select 1
    from private.assignment_subpart_progress as progress
    where progress.profile_id = v_actor_profile_id
      and progress.assignment_id = v_assignment.id
      and progress.subpart_key = v_subpart.subpart_key
  )
  into v_already_completed;

  if v_submission_verdict = 'correct' and not v_already_completed then
    v_points_awarded := v_subpart.points;
  end if;

  v_retention_until := coalesce(v_deadline, clock_timestamp()) + interval '90 days';

  insert into private.assignment_submissions (
    profile_id,
    assignment_id,
    course_id,
    course_definition_key,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    assignment_key,
    generation_id,
    subpart_id,
    subpart_key,
    idempotency_key,
    fingerprint_pepper_key_id,
    submission_fingerprint,
    verdict,
    verifier_id,
    attempt_number,
    points_awarded,
    answer_retention_until
  )
  values (
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id,
    v_assignment.course_definition_key,
    v_generation.course_definition_release_id,
    v_assignment.assignment_definition_id,
    v_generation.assignment_version_id,
    v_assignment.assignment_key,
    v_generation.generation_id,
    v_subpart.id,
    v_subpart.subpart_key,
    v_idempotency_key,
    v_fingerprint_pepper_key_id,
    v_submission_fingerprint,
    v_submission_verdict,
    case
      when v_submission_verdict in ('correct', 'incorrect') then v_submitted_verifier_id
      else null
    end,
    v_attempt_number,
    v_points_awarded,
    v_retention_until
  )
  returning * into v_submission;

  insert into private.assignment_submission_answers (
    submission_id,
    profile_id,
    assignment_id,
    course_id,
    submitted_answer,
    normalized_answer
  )
  values (
    v_submission.submission_id,
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id,
    p_answer,
    v_normalized_answer
  );

  if v_submission_verdict = 'correct' and not v_already_completed then
    v_grading_event_id := null;

    insert into private.assignment_grading_events (
      event_kind,
      profile_id,
      assignment_id,
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      generation_id,
      subpart_id,
      subpart_key,
      source_submission_id,
      attempt_number,
      points_awarded
    )
    values (
      'award',
      v_actor_profile_id,
      v_assignment.id,
      v_assignment.course_id,
      v_assignment.course_definition_key,
      v_generation.course_definition_release_id,
      v_assignment.assignment_definition_id,
      v_generation.assignment_version_id,
      v_assignment.assignment_key,
      v_generation.generation_id,
      v_subpart.id,
      v_subpart.subpart_key,
      v_submission.submission_id,
      v_attempt_number,
      v_subpart.points
    )
    on conflict do nothing
    returning grading_event_id into v_grading_event_id;

    if v_grading_event_id is null then
      select event_row.grading_event_id
      into strict v_grading_event_id
      from private.assignment_grading_events as event_row
      where event_row.event_kind = 'award'
        and event_row.profile_id = v_actor_profile_id
        and event_row.assignment_id = v_assignment.id
        and event_row.subpart_key = v_subpart.subpart_key;
    end if;

    insert into private.assignment_subpart_progress (
      profile_id,
      assignment_id,
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      subpart_id,
      subpart_key,
      source_generation_id,
      source_grading_event_id,
      points_earned
    )
    values (
      v_actor_profile_id,
      v_assignment.id,
      v_assignment.course_id,
      v_assignment.course_definition_key,
      v_generation.course_definition_release_id,
      v_assignment.assignment_definition_id,
      v_generation.assignment_version_id,
      v_assignment.assignment_key,
      v_subpart.id,
      v_subpart.subpart_key,
      v_generation.generation_id,
      v_grading_event_id,
      v_subpart.points
    )
    on conflict on constraint assignment_subpart_progress_pkey do nothing;

    if private.assignment_required_answers_complete(v_assignment.id, v_actor_profile_id) then
      update private.assignment_learner_states as state
      set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
      where state.profile_id = v_actor_profile_id
        and state.assignment_id = v_assignment.id
        and state.course_id = v_assignment.course_id;

      update private.assignment_generations as generation
      set slot = null,
          status = 'cancelled',
          cancelled_at = clock_timestamp(),
          terminal_reason = 'required_subparts_verified'
      where generation.profile_id = v_actor_profile_id
        and generation.assignment_id = v_assignment.id
        and generation.slot = 'pending';
    end if;
  end if;

  return query
  select v_submission.submission_id,
         v_submission.assignment_id,
         v_submission.subpart_key::text,
         v_submission.verdict::text,
         v_submission.points_awarded::integer,
         v_submission.attempt_number::integer,
         v_submission.generation_id,
         v_submission.submitted_at;
end
$function$;

ALTER TABLE "private"."assignment_generation_outputs"
  ADD CONSTRAINT "assignment_generation_outputs_operation_id_generation_id_p_fkey" FOREIGN KEY (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind)
    REFERENCES private.assignment_generation_operations(operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_request_limits"
  ADD CONSTRAINT "assignment_request_limits_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

CREATE TRIGGER assignment_operations_sync_delivery
  AFTER UPDATE OF status, lease_expires_at ON private.assignment_generation_operations
  FOR EACH ROW
  EXECUTE FUNCTION private.sync_assignment_queue_delivery();

CREATE TRIGGER assignment_generation_outputs_immutable
  BEFORE DELETE OR UPDATE ON private.assignment_generation_outputs
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_controls_sync_delivery
  AFTER UPDATE OF status, lease_expires_at ON private.assignment_vm_control_operations
  FOR EACH ROW
  EXECUTE FUNCTION private.sync_assignment_queue_delivery();

CREATE POLICY "assignment_generation_outputs_function_access" ON "private"."assignment_generation_outputs"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_request_limits_function_access" ON "private"."assignment_request_limits"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."assignment_queue_delivery"(text, uuid, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."assignment_queue_delivery"(text, uuid, text, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer) TO "ainigma_artifact_builder", "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."consume_assignment_request_limit"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."get_assignment_work_input"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."get_assignment_work_input"(uuid, uuid) TO "ainigma_artifact_builder", "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."reconcile_assignment_generation_work"(integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reconcile_assignment_generation_work"(integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_assignment_generation_output"(uuid, uuid, text, text, text, text, bigint, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_assignment_generation_output"(uuid, uuid, text, text, text, text, bigint, jsonb) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."sync_assignment_queue_delivery"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_supports_assignment_version"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_outputs"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_outputs"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_outputs"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_outputs"(uuid) TO "authenticated";

GRANT INSERT, SELECT ON TABLE "private"."assignment_generation_outputs" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_generation_outputs" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_request_limits" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_request_limits" TO "postgres";

SELECT cron.schedule_in_database('reconcile-assignment-generation-work', '* * * * *', 'select private.reconcile_assignment_generation_work()', 'postgres', NULL, true);
