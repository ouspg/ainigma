SET local check_function_bodies = off;

ALTER TABLE "private"."assignment_vm_capacity"
  DROP CONSTRAINT "assignment_vm_capacity_lifetime_check";

ALTER TABLE "private"."assignment_vm_capacity"
  DROP CONSTRAINT "assignment_vm_capacity_provisioning_limit_check";

ALTER TABLE "private"."assignment_vm_instances"
  DROP CONSTRAINT "assignment_vm_instances_expiry_check";

DROP FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer);

DROP FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer);

ALTER TABLE "private"."assignment_vm_capacity"
  ADD COLUMN "provisioning_timeout_seconds" private.positive_integer NOT NULL DEFAULT 120;

ALTER TABLE "private"."assignment_vm_instances"
  ADD COLUMN "provisioning_deadline_at" timestamp WITH time zone NOT NULL;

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

  if not exists (
    select 1
    from private.worker_assignment_support as support
    where support.worker_host_id = v_worker_host_id
      and support.assignment_backend = 'vm'
      and private.assignment_version_satisfies_range(
        v_assignment_version.assignment_version,
        support.assignment_version_range
      )
      and support.capabilities @> v_assignment_version.required_capabilities
      and support.labels @> v_assignment_version.required_labels
  ) then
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

ALTER FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.configure_assignment_vm_capacity (
  p_global_resource_limit         integer,
  p_max_concurrent_provisioning   integer,
  p_provisioning_timeout_seconds  integer,
  p_max_lifetime_seconds          integer,
  p_max_absolute_lifetime_seconds integer,
  p_capacity_wait_seconds         integer
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_global_resource_limit is null
    or p_max_concurrent_provisioning is null
    or p_provisioning_timeout_seconds is null
    or p_max_lifetime_seconds is null
    or p_max_absolute_lifetime_seconds is null
    or p_capacity_wait_seconds is null
    or p_global_resource_limit not between 1 and 1000
    or p_max_concurrent_provisioning not between 1 and 20
    or p_max_concurrent_provisioning > p_global_resource_limit
    or p_provisioning_timeout_seconds not between 30 and 900
    or p_max_lifetime_seconds not between 60 and 7200
    or p_max_absolute_lifetime_seconds not between 60 and 7200
    or p_max_lifetime_seconds > p_max_absolute_lifetime_seconds
    or p_capacity_wait_seconds not between 60 and 900
  then
    raise sqlstate 'PT400' using message = 'invalid_vm_capacity_configuration';
  end if;

  insert into private.assignment_vm_capacity (capacity_key)
  values (true)
  on conflict (capacity_key) do nothing;

  update private.assignment_vm_capacity as capacity
  set global_resource_limit = p_global_resource_limit,
      max_concurrent_provisioning = p_max_concurrent_provisioning,
      provisioning_timeout_seconds = p_provisioning_timeout_seconds,
      max_lifetime_seconds = p_max_lifetime_seconds,
      max_absolute_lifetime_seconds = p_max_absolute_lifetime_seconds,
      capacity_wait_seconds = p_capacity_wait_seconds,
      updated_at = clock_timestamp()
  where capacity.capacity_key;
end
$function$;

ALTER FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer, integer) OWNER TO "ainigma_function_owner";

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

ALTER TABLE "private"."assignment_vm_capacity"
  ADD CONSTRAINT "assignment_vm_capacity_provisioning_timeout_check" CHECK ((((provisioning_timeout_seconds)::integer >= 30) AND ((provisioning_timeout_seconds)::integer <= 900)));

ALTER TABLE "private"."assignment_vm_instances"
  ADD CONSTRAINT "assignment_vm_instances_expiry_check" CHECK (((provisioning_deadline_at > authorized_at) AND (expires_at > authorized_at)));

COMMENT ON FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer) IS 'Atomically reserve VM capacity and one learner-scoped instance incarnation for a fenced VM operation.';

COMMENT ON FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer, integer) IS 'Set bounded VM fleet capacity, provisioning timeout, execution lifetime, and queue wait defaults.';

REVOKE ALL ON FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer, integer) TO "ainigma_maintenance";
