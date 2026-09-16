-- VM execution owns a physical-resource reservation separately from the
-- learner generation and the durable provisioning operation. A worker may
-- report observations, but only the fenced completion RPC can make a VM and its
-- pending generation ready.

create table private.assignment_vm_capacity (
  capacity_key boolean primary key default true,
  global_resource_limit private.positive_integer not null default 20,
  max_concurrent_provisioning private.positive_integer not null default 2,
  provisioning_timeout_seconds private.positive_integer not null default 120,
  max_lifetime_seconds private.positive_integer not null default 2700,
  max_absolute_lifetime_seconds private.positive_integer not null default 7200,
  capacity_wait_seconds private.positive_integer not null default 900,
  updated_at timestamptz not null default clock_timestamp(),
  constraint assignment_vm_capacity_singleton_check check (capacity_key),
  constraint assignment_vm_capacity_global_limit_check check (
    global_resource_limit >= 1
    and global_resource_limit <= 1000
  ),
  constraint assignment_vm_capacity_provisioning_limit_check check (
    max_concurrent_provisioning >= 1
    and max_concurrent_provisioning <= 20
    and max_concurrent_provisioning <= global_resource_limit
  ),
  constraint assignment_vm_capacity_provisioning_timeout_check check (
    provisioning_timeout_seconds >= 30
    and provisioning_timeout_seconds <= 900
  ),
  constraint assignment_vm_capacity_lifetime_check check (
    max_lifetime_seconds >= 60
    and max_lifetime_seconds <= 7200
    and max_absolute_lifetime_seconds >= 60
    and max_absolute_lifetime_seconds <= 7200
    and max_lifetime_seconds <= max_absolute_lifetime_seconds
  ),
  constraint assignment_vm_capacity_wait_check check (
    capacity_wait_seconds >= 60
    and capacity_wait_seconds <= 900
  )
);

create function private.configure_assignment_vm_capacity(
  p_global_resource_limit integer,
  p_max_concurrent_provisioning integer,
  p_provisioning_timeout_seconds integer,
  p_max_lifetime_seconds integer,
  p_max_absolute_lifetime_seconds integer,
  p_capacity_wait_seconds integer
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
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

create table private.assignment_vm_instances (
  instance_id uuid primary key default gen_random_uuid(),
  generation_id uuid not null,
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  operation_id uuid not null,
  operation_kind private.assignment_generation_operation_kind not null default 'provision_vm',
  worker_host_id uuid not null references private.worker_hosts (worker_host_id) on delete restrict,
  process_generation uuid not null,
  provision_lease_token uuid not null,
  runtime_lease_token uuid not null default gen_random_uuid(),
  instance_incarnation uuid not null default gen_random_uuid(),
  state private.assignment_vm_instance_state not null,
  desired_state private.assignment_vm_desired_state not null,
  observed_state private.assignment_vm_observed_state not null,
  cleanup_state private.assignment_vm_cleanup_state not null,
  resource_units private.positive_integer not null default 1,
  provider_instance_ref text,
  authorized_at timestamptz not null default clock_timestamp(),
  provisioning_deadline_at timestamptz not null,
  expires_at timestamptz not null,
  ready_at timestamptz,
  last_heartbeat_at timestamptz,
  stopped_at timestamptz,
  cleanup_confirmed_at timestamptz,
  failure_reason text,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint assignment_vm_instances_operation_kind_check check (
    operation_kind = 'provision_vm'
  ),
  constraint assignment_vm_instances_generation_fkey foreign key (
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ) references private.assignment_generations (
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ) on delete restrict,
  constraint assignment_vm_instances_operation_fkey foreign key (
    operation_id,
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_kind
  ) references private.assignment_generation_operations (
    operation_id,
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_kind
  ) on delete restrict,
  constraint assignment_vm_instances_generation_unique unique (generation_id),
  constraint assignment_vm_instances_identity_unique unique (
    instance_id,
    instance_incarnation,
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ),
  constraint assignment_vm_instances_operation_unique unique (
    operation_id,
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_kind
  ),
  constraint assignment_vm_instances_provider_ref_check check (
    provider_instance_ref is null
    or (
      provider_instance_ref = btrim(provider_instance_ref)
      and char_length(provider_instance_ref) between 1 and 255
      and provider_instance_ref !~ '[[:cntrl:]]'
    )
  ),
  constraint assignment_vm_instances_failure_reason_check check (
    failure_reason is null
    or (
      failure_reason = btrim(failure_reason)
      and char_length(failure_reason) between 1 and 2000
    )
  ),
  constraint assignment_vm_instances_expiry_check check (
    provisioning_deadline_at > authorized_at
    and
    expires_at > authorized_at
  ),
  constraint assignment_vm_instances_lifecycle_check check (
    (
      state = 'provisioning'
      and desired_state = 'running'
      and observed_state = 'provisioning'
      and cleanup_state = 'not_needed'
      and provider_instance_ref is null
      and ready_at is null
      and stopped_at is null
      and cleanup_confirmed_at is null
    )
    or (
      state = 'running'
      and desired_state = 'running'
      and observed_state = 'running'
      and cleanup_state = 'not_needed'
      and provider_instance_ref is not null
      and ready_at is not null
      and stopped_at is null
      and cleanup_confirmed_at is null
    )
    or (
      state = 'stopping'
      and desired_state = 'stop_requested'
      and observed_state in ('stopping', 'unknown')
      and cleanup_state = 'pending'
      and cleanup_confirmed_at is null
    )
    or (
      state = 'unknown'
      and desired_state in ('running', 'cleanup_requested')
      and observed_state = 'unknown'
      and cleanup_state in ('not_needed', 'pending')
      and cleanup_confirmed_at is null
    )
    or (
      state = 'cleanup_pending'
      and desired_state = 'cleanup_requested'
      and observed_state in ('unknown', 'missing', 'stopping')
      and cleanup_state = 'pending'
      and cleanup_confirmed_at is null
    )
    or (
      state = 'stopped'
      and desired_state = 'stopped'
      and observed_state = 'stopped'
      and cleanup_state = 'confirmed'
      and cleanup_confirmed_at is not null
      and stopped_at is not null
    )
  )
);

create index assignment_vm_instances_generation_idx
  on private.assignment_vm_instances (generation_id, created_at desc);
create index assignment_vm_instances_worker_state_idx
  on private.assignment_vm_instances (worker_host_id, state, expires_at);
create unique index assignment_vm_instances_provider_ref_uidx
  on private.assignment_vm_instances (provider_instance_ref)
  where provider_instance_ref is not null;
create unique index assignment_vm_instances_open_profile_uidx
  on private.assignment_vm_instances (profile_id)
  where state in ('provisioning', 'running', 'stopping', 'unknown', 'cleanup_pending');

create index assignment_generations_pending_vm_profile_idx
  on private.assignment_generations (profile_id, created_at desc)
  where backend = 'vm' and slot = 'pending';
create unique index assignment_generations_pending_vm_profile_uidx
  on private.assignment_generations (profile_id)
  where backend = 'vm' and slot = 'pending';

create trigger assignment_vm_instances_set_updated_at
before update on private.assignment_vm_instances
for each row execute function private.set_updated_at();

create function private.assignment_generation_vm_prerequisites_complete(
  p_generation_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
begin atomic
  select exists (
    select 1
    from private.assignment_generations as generation
    join private.assignment_generation_artifacts as artifact
      on artifact.generation_id = generation.generation_id
     and artifact.profile_id = generation.profile_id
     and artifact.assignment_id = generation.assignment_id
     and artifact.course_id = generation.course_id
    join private.assignment_generation_operations as builder_operation
      on builder_operation.operation_id = artifact.operation_id
     and builder_operation.generation_id = artifact.generation_id
     and builder_operation.profile_id = artifact.profile_id
     and builder_operation.assignment_id = artifact.assignment_id
     and builder_operation.course_id = artifact.course_id
     and builder_operation.operation_kind = 'build_assignment_artifact'
     and builder_operation.status = 'completed'
    where generation.generation_id = p_generation_id
      and generation.backend = 'vm'
      and generation.slot = 'pending'
      and generation.status = 'pending'
      and not exists (
        select 1
        from private.assignment_version_subparts as subpart
        where subpart.assignment_version_id = generation.assignment_version_id
          and subpart.assignment_definition_id = generation.assignment_definition_id
          and subpart.assignment_key = generation.assignment_key
          and subpart.subpart_type in ('learner_answer', 'shared_answer')
          and not exists (
            select 1
            from private.assignment_verifiers as verifier
            where verifier.assignment_version_id = subpart.assignment_version_id
              and verifier.assignment_definition_id = subpart.assignment_definition_id
              and verifier.assignment_key = subpart.assignment_key
              and verifier.subpart_id = subpart.id
              and verifier.subpart_key = subpart.subpart_key
              and (
                (
                  subpart.verifier_kind = 'shared'
                  and verifier.verifier_kind = 'shared'
                  and verifier.generation_id is null
                )
                or (
                  subpart.verifier_kind = 'generated'
                  and verifier.verifier_kind = 'generated'
                  and verifier.generation_id = generation.generation_id
                  and verifier.profile_id = generation.profile_id
                  and verifier.assignment_id = generation.assignment_id
                  and verifier.course_id = generation.course_id
                )
              )
          )
      )
  );
end;

create function private.renew_assignment_vm_provision(
  p_operation_id uuid,
  p_provision_lease_token uuid,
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
  v_operation private.assignment_generation_operations%rowtype;
  v_lease_expires_at timestamptz;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_provision_lease_token is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_vm_provision_renewal';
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
    or v_operation.status <> 'claimed'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  update private.assignment_generation_operations as operation
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where operation.operation_id = v_operation.operation_id
    and operation.status = 'claimed'
    and operation.worker_host_id = v_worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_provision_lease_token
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  return v_lease_expires_at;
end
$function$;

create function private.claim_assignment_vm_provision(
  p_operation_id uuid,
  p_process_generation uuid,
  p_lease_seconds integer default 300
)
returns table (
  instance_id uuid,
  operation_id uuid,
  generation_id uuid,
  assignment_id uuid,
  assignment_version text,
  instance_incarnation uuid,
  provision_lease_token uuid,
  runtime_lease_token uuid,
  provisioning_deadline_at timestamptz,
  expires_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.complete_assignment_vm_provision(
  p_operation_id uuid,
  p_provision_lease_token uuid,
  p_instance_id uuid,
  p_instance_incarnation uuid,
  p_provider_instance_ref text
)
returns table (
  instance_id uuid,
  operation_id uuid,
  generation_id uuid,
  operation_status text,
  generation_status text,
  slot text,
  instance_state text,
  instance_incarnation uuid,
  runtime_lease_token uuid,
  expires_at timestamptz,
  provider_instance_ref text
)
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.fail_assignment_vm_provision(
  p_operation_id uuid,
  p_provision_lease_token uuid,
  p_instance_id uuid,
  p_instance_incarnation uuid,
  p_reason text
)
returns table (
  instance_id uuid,
  operation_id uuid,
  generation_id uuid,
  operation_status text,
  generation_status text,
  instance_state text,
  cleanup_state text
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
  v_reason text;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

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

create function private.heartbeat_assignment_vm_instance(
  p_instance_id uuid,
  p_instance_incarnation uuid,
  p_runtime_lease_token uuid,
  p_observed_state private.assignment_vm_observed_state
)
returns table (
  instance_id uuid,
  instance_incarnation uuid,
  instance_state text,
  observed_state text,
  expires_at timestamptz,
  last_heartbeat_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_vm_instances as target
  where target.instance_id = p_instance_id;

  if p_instance_id is null or p_instance_incarnation is null
    or p_runtime_lease_token is null or p_observed_state is null
  then
    raise sqlstate 'PT400' using message = 'vm_heartbeat_required';
  end if;

  if p_observed_state not in ('running', 'unknown') then
    raise sqlstate 'PT400' using message = 'invalid_vm_heartbeat_state';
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

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  where instance.instance_id = p_instance_id
    and instance.instance_incarnation = p_instance_incarnation
    and instance.runtime_lease_token = p_runtime_lease_token
    and instance.worker_host_id = v_worker_host_id
    and instance.process_generation = v_host.current_process_generation
    and instance.state in ('running', 'unknown')
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'vm_instance_lease_conflict';
  end if;

  if v_instance.expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'vm_execution_window_closed';
  end if;

  update private.assignment_vm_instances as instance
  set state = case
        when p_observed_state = 'running' then 'running'::private.assignment_vm_instance_state
        else 'unknown'::private.assignment_vm_instance_state
      end,
      observed_state = p_observed_state,
      last_heartbeat_at = clock_timestamp()
  where instance.instance_id = v_instance.instance_id
  returning instance.* into v_instance;

  return query
  select v_instance.instance_id,
         v_instance.instance_incarnation,
         v_instance.state::text,
         v_instance.observed_state::text,
         v_instance.expires_at,
         v_instance.last_heartbeat_at;
end
$function$;

comment on table private.assignment_vm_capacity is
  'Operator-managed VM resource defaults and bounded provisioning capacity.';
comment on table private.assignment_vm_instances is
  'Private VM reservations with separate desired, observed, cleanup, and incarnation state.';
comment on function private.configure_assignment_vm_capacity(integer, integer, integer, integer, integer, integer) is
  'Set bounded VM fleet capacity, provisioning timeout, execution lifetime, and queue wait defaults.';
comment on function private.assignment_generation_vm_prerequisites_complete(uuid) is
  'Check that a pending VM generation has committed artifact provenance and every verifier.';
comment on function private.renew_assignment_vm_provision(uuid, uuid, integer) is
  'Renew an active VM provisioning lease without accepting a caller-supplied host identity.';
comment on function private.claim_assignment_vm_provision(uuid, uuid, integer) is
  'Atomically reserve VM capacity and one learner-scoped instance incarnation for a fenced VM operation.';
comment on function private.complete_assignment_vm_provision(uuid, uuid, uuid, uuid, text) is
  'Commit VM readiness and promote its generation only after exact worker and prerequisite checks.';
comment on function private.fail_assignment_vm_provision(uuid, uuid, uuid, uuid, text) is
  'Fence a failed VM provision and retain a cleanup-pending physical-resource reservation.';
comment on function private.heartbeat_assignment_vm_instance(uuid, uuid, uuid, private.assignment_vm_observed_state) is
  'Record a bounded VM observation using the worker host, process generation, and runtime lease.';
