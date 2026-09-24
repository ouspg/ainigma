-- instance provisioning records a one-time readiness result. It deliberately does
-- not imply that the database continuously knows whether the instance is healthy.

create table private.assignment_instance_capacity (
  capacity_key boolean primary key default true,
  global_resource_limit private.positive_integer not null default 20,
  max_concurrent_provisioning private.positive_integer not null default 2,
  provisioning_timeout_seconds private.positive_integer not null default 120,
  max_lifetime_seconds private.positive_integer not null default 2700,
  max_absolute_lifetime_seconds private.positive_integer not null default 7200,
  updated_at timestamptz not null default clock_timestamp(),
  constraint assignment_instance_capacity_singleton_check check (capacity_key),
  constraint assignment_instance_capacity_global_limit_check check (global_resource_limit between 1 and 1000),
  constraint assignment_instance_capacity_provisioning_limit_check check (
    max_concurrent_provisioning::integer >= 1
    and max_concurrent_provisioning::integer <= 20
    and max_concurrent_provisioning::integer <= global_resource_limit::integer
  ),
  constraint assignment_instance_capacity_provisioning_timeout_check check (
    provisioning_timeout_seconds between 30 and 900
  ),
  constraint assignment_instance_capacity_lifetime_check check (
    max_lifetime_seconds::integer >= 60
    and max_lifetime_seconds::integer <= 7200
    and max_absolute_lifetime_seconds::integer >= 60
    and max_absolute_lifetime_seconds::integer <= 7200
    and max_lifetime_seconds::integer <= max_absolute_lifetime_seconds::integer
  )
);

create function private.configure_assignment_instance_capacity(
  p_global_resource_limit integer,
  p_max_concurrent_provisioning integer,
  p_provisioning_timeout_seconds integer,
  p_max_lifetime_seconds integer,
  p_max_absolute_lifetime_seconds integer
)
returns void language plpgsql security definer set search_path = '' as $function$
begin
  if p_global_resource_limit is null or p_max_concurrent_provisioning is null
    or p_provisioning_timeout_seconds is null or p_max_lifetime_seconds is null
    or p_max_absolute_lifetime_seconds is null
    or p_global_resource_limit not between 1 and 1000
    or p_max_concurrent_provisioning not between 1 and 20
    or p_max_concurrent_provisioning > p_global_resource_limit
    or p_provisioning_timeout_seconds not between 30 and 900
    or p_max_lifetime_seconds not between 60 and 7200
    or p_max_absolute_lifetime_seconds not between 60 and 7200
    or p_max_lifetime_seconds > p_max_absolute_lifetime_seconds
  then
    raise sqlstate 'PT400' using message = 'invalid_instance_capacity_configuration';
  end if;

  insert into private.assignment_instance_capacity (capacity_key)
  values (true) on conflict (capacity_key) do nothing;
  update private.assignment_instance_capacity as capacity
  set global_resource_limit = p_global_resource_limit,
      max_concurrent_provisioning = p_max_concurrent_provisioning,
      provisioning_timeout_seconds = p_provisioning_timeout_seconds,
      max_lifetime_seconds = p_max_lifetime_seconds,
      max_absolute_lifetime_seconds = p_max_absolute_lifetime_seconds,
      updated_at = clock_timestamp()
  where capacity.capacity_key;
end
$function$;

create table private.assignment_instances (
  instance_id uuid primary key default gen_random_uuid(),
  generation_id uuid not null,
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  operation_id uuid not null,
  operation_kind private.assignment_generation_operation_kind not null default 'provision_instance',
  worker_host_id uuid not null references private.worker_hosts (worker_host_id) on delete restrict,
  process_generation uuid not null,
  provision_lease_token uuid not null,
  instance_incarnation uuid not null default gen_random_uuid(),
  state private.assignment_instance_state not null,
  resource_units private.positive_integer not null default 1,
  provider_instance_ref text,
  connection_protocol text,
  connection_host text,
  connection_port integer,
  authorized_at timestamptz not null default clock_timestamp(),
  provisioning_deadline_at timestamptz not null,
  expires_at timestamptz not null,
  ready_at timestamptz,
  stopped_at timestamptz,
  failure_reason text,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint assignment_instances_operation_kind_check check (operation_kind = 'provision_instance'),
  constraint assignment_instances_generation_fkey foreign key (
    generation_id, profile_id, assignment_id, course_id
  ) references private.assignment_generations (
    generation_id, profile_id, assignment_id, course_id
  ) on delete restrict,
  constraint assignment_instances_operation_fkey foreign key (
    operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind
  ) references private.assignment_generation_operations (
    operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind
  ) on delete restrict,
  constraint assignment_instances_generation_unique unique (generation_id),
  constraint assignment_instances_identity_unique unique (
    instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id
  ),
  constraint assignment_instances_operation_unique unique (
    operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind
  ),
  constraint assignment_instances_provider_ref_check check (
    provider_instance_ref is null or (
      provider_instance_ref = btrim(provider_instance_ref)
      and char_length(provider_instance_ref) between 1 and 255
      and provider_instance_ref !~ '[[:cntrl:]]'
    )
  ),
  constraint assignment_instances_connection_check check (
    (connection_protocol is null and connection_host is null and connection_port is null)
    or (
      connection_protocol = btrim(connection_protocol)
      and char_length(connection_protocol) between 1 and 32
      and connection_protocol ~ '^[A-Za-z][A-Za-z0-9+.-]*$'
      and connection_host = btrim(connection_host)
      and char_length(connection_host) between 1 and 255
      and connection_host !~ '[[:cntrl:][:space:]]'
      and connection_port between 1 and 65535
    )
  ),
  constraint assignment_instances_failure_reason_check check (
    failure_reason is null or (
      failure_reason = btrim(failure_reason)
      and char_length(failure_reason) between 1 and 2000
    )
  ),
  constraint assignment_instances_expiry_check check (
    provisioning_deadline_at > authorized_at and expires_at > authorized_at
  ),
  constraint assignment_instances_lifecycle_check check (
    (state = 'provisioning' and provider_instance_ref is null
      and connection_protocol is null and connection_host is null and connection_port is null
      and ready_at is null and stopped_at is null)
    or (state = 'ready' and provider_instance_ref is not null and ready_at is not null and stopped_at is null)
    or (state = 'cleanup_pending' and stopped_at is null)
    or (state = 'stopped' and stopped_at is not null)
  )
);

create index assignment_instances_generation_idx
  on private.assignment_instances (generation_id, created_at desc);
create index assignment_instances_worker_state_idx
  on private.assignment_instances (worker_host_id, state, expires_at);
create unique index assignment_instances_provider_ref_uidx
  on private.assignment_instances (provider_instance_ref)
  where provider_instance_ref is not null;
create unique index assignment_instances_open_profile_uidx
  on private.assignment_instances (profile_id)
  where state in ('provisioning', 'ready', 'cleanup_pending');
create index assignment_generations_pending_instance_profile_idx
  on private.assignment_generations (profile_id, created_at desc)
  where backend = 'instance' and slot = 'pending';
create unique index assignment_generations_pending_instance_profile_uidx
  on private.assignment_generations (profile_id)
  where backend = 'instance' and slot = 'pending';

create trigger assignment_instances_set_updated_at
before update on private.assignment_instances
for each row execute function private.set_updated_at();

create function private.assignment_generation_instance_prerequisites_complete(
  p_generation_id uuid
)
returns boolean language sql stable security definer set search_path = '' begin atomic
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
     and builder_operation.operation_kind = 'build_assignment_artifact'
     and builder_operation.status = 'completed'
    where generation.generation_id = p_generation_id
      and generation.backend = 'instance'
      and generation.slot = 'pending'
      and generation.status = 'pending'
      and not exists (
        select 1 from private.assignment_version_subparts as subpart
        where subpart.assignment_version_id = generation.assignment_version_id
          and subpart.assignment_definition_id = generation.assignment_definition_id
          and subpart.assignment_key = generation.assignment_key
          and subpart.subpart_type in ('learner_answer', 'shared_answer')
          and subpart.grading_mode = 'automatic'
          and not exists (
            select 1 from private.assignment_verifiers as verifier
            where verifier.assignment_version_id = subpart.assignment_version_id
              and verifier.assignment_definition_id = subpart.assignment_definition_id
              and verifier.assignment_key = subpart.assignment_key
              and verifier.subpart_id = subpart.id
              and verifier.subpart_key = subpart.subpart_key
              and ((subpart.verifier_kind = 'shared' and verifier.verifier_kind = 'shared'
                    and verifier.generation_id is null)
                or (subpart.verifier_kind = 'generated' and verifier.verifier_kind = 'generated'
                    and verifier.generation_id = generation.generation_id
                    and verifier.profile_id = generation.profile_id
                    and verifier.assignment_id = generation.assignment_id
                    and verifier.course_id = generation.course_id))
          )
      )
  );
end;

create function private.renew_assignment_instance_provision(
  p_operation_id uuid,
  p_provision_lease_token uuid,
  p_lease_seconds integer default 300
)
returns timestamptz language plpgsql security definer set search_path = '' as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_lease_expires_at timestamptz;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_provision_renewal'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.course_id is distinct from (
    select operation.course_id
    from private.assignment_generation_operations as operation
    where operation.operation_id = p_operation_id
  ) then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  update private.assignment_generation_operations as operation
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where operation.operation_id = p_operation_id and operation.operation_kind = 'provision_instance'
    and operation.status = 'claimed' and operation.worker_host_id = v_worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_provision_lease_token
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;
  if not found then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  return v_lease_expires_at;
end
$function$;

create function private.claim_assignment_instance_provision(
  p_operation_id uuid,
  p_process_generation uuid,
  p_lease_seconds integer default 300
)
returns table (
  instance_id uuid, operation_id uuid, generation_id uuid, assignment_id uuid,
  assignment_version text, instance_incarnation uuid, provision_lease_token uuid,
  provisioning_deadline_at timestamptz, expires_at timestamptz
)
language plpgsql security definer set search_path = '' as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_assignment_version private.assignment_versions%rowtype;
  v_instance private.assignment_instances%rowtype;
  v_capacity private.assignment_instance_capacity%rowtype;
  v_reserved_units bigint;
  v_provisioning_count bigint;
  v_deadline timestamptz;
  v_terminal_reason text;
  v_now timestamptz;
  v_expires_at timestamptz;
  v_lease_token uuid;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_provision_claim'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_operation.operation_kind <> 'provision_instance' then
    raise sqlstate 'PT403' using message = 'instance_provision_operation_required';
  end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  select instance.* into v_instance from private.assignment_instances as instance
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
      update private.assignment_instances as instance
      set state = 'cleanup_pending', failure_reason = 'instance_provisioning_deadline_expired'
      where instance.instance_id = v_instance.instance_id;
      update private.assignment_generations as generation
      set slot = null, status = 'failed', failed_at = clock_timestamp(),
          terminal_reason = 'instance_provisioning_deadline_expired'
      where generation.generation_id = v_operation.generation_id
        and generation.status = 'pending';
      update private.assignment_generation_operations as operation
      set status = 'failed', failed_at = clock_timestamp(),
          terminal_reason = 'instance_provisioning_deadline_expired'
      where operation.operation_id = v_operation.operation_id;
      return;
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
    update private.assignment_instances as instance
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
  if not found or v_generation.backend <> 'instance' or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if not private.assignment_generation_instance_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'instance_generation_prerequisites_incomplete';
  end if;
  if not private.worker_supports_assignment_version(v_worker_host_id, v_generation.assignment_version_id) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;
  if exists (select 1 from private.assignment_instances as instance
    where instance.profile_id = v_generation.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending')) then
    raise sqlstate 'PT409' using message = 'learner_instance_instance_exists';
  end if;
  insert into private.assignment_instance_capacity (capacity_key) values (true)
  on conflict (capacity_key) do nothing;
  select capacity.* into v_capacity from private.assignment_instance_capacity as capacity
  where capacity.capacity_key for update;
  select coalesce(sum(instance.resource_units), 0)::bigint,
    coalesce(sum(case when instance.state = 'provisioning' then 1 else 0 end), 0)::bigint
  into v_reserved_units, v_provisioning_count
  from private.assignment_instances as instance
  where instance.state in ('provisioning', 'ready', 'cleanup_pending');
  if v_reserved_units + 1 > v_capacity.global_resource_limit then
    raise sqlstate 'PT409' using message = 'instance_capacity_unavailable';
  end if;
  if v_provisioning_count >= v_capacity.max_concurrent_provisioning then
    raise sqlstate 'PT409' using message = 'instance_provisioning_capacity_unavailable';
  end if;
  v_deadline := private.effective_assignment_deadline(v_generation.assignment_id, v_generation.course_id, v_generation.profile_id);
  -- A sandbox lifetime is bounded by the assignment deadline, so a pending
  -- generation whose deadline is missing or already closed can never be
  -- provisioned.  Fail it terminally; a rejection here would only be skipped
  -- by the delivery loop and leave the learner waiting indefinitely.
  if v_deadline is null or v_deadline <= clock_timestamp() then
    v_terminal_reason := case when v_deadline is null
      then 'instance_execution_deadline_required'
      else 'assignment_deadline_closed'
    end;
    update private.assignment_generations as generation
    set slot = null, status = 'failed', failed_at = clock_timestamp(),
        terminal_reason = v_terminal_reason
    where generation.generation_id = v_operation.generation_id
      and generation.status = 'pending';
    update private.assignment_generation_operations as operation
    set status = 'failed', failed_at = clock_timestamp(),
        terminal_reason = v_terminal_reason
    where operation.operation_id = v_operation.operation_id
      and operation.status in ('queued', 'claimed');
    return;
  end if;
  v_now := clock_timestamp();
  v_expires_at := least(v_now + pg_catalog.make_interval(secs => v_capacity.max_lifetime_seconds),
    v_now + pg_catalog.make_interval(secs => v_capacity.max_absolute_lifetime_seconds), v_deadline);
  if v_expires_at <= v_now then raise sqlstate 'PT409' using message = 'instance_execution_window_closed'; end if;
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
  insert into private.assignment_instances (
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

create function private.complete_assignment_instance_provision(
  p_operation_id uuid,
  p_provision_lease_token uuid,
  p_instance_id uuid,
  p_instance_incarnation uuid,
  p_provider_instance_ref text,
  p_connection_protocol text default null,
  p_connection_host text default null,
  p_connection_port integer default null
)
returns table (
  instance_id uuid, operation_id uuid, generation_id uuid, operation_status text,
  generation_status text, slot text, instance_state text, instance_incarnation uuid,
  expires_at timestamptz, provider_instance_ref text, connection_protocol text,
  connection_host text, connection_port integer
)
language plpgsql security definer set search_path = '' as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_instance private.assignment_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null or p_instance_id is null
    or p_instance_incarnation is null or p_provider_instance_ref is null
  then raise sqlstate 'PT400' using message = 'instance_provision_completion_required'; end if;
  if p_provider_instance_ref <> btrim(p_provider_instance_ref)
    or char_length(p_provider_instance_ref) not between 1 and 255
    or p_provider_instance_ref ~ '[[:cntrl:]]'
  then raise sqlstate 'PT400' using message = 'invalid_provider_instance_ref'; end if;
  if (p_connection_protocol is null) <> (p_connection_host is null)
    or (p_connection_protocol is null) <> (p_connection_port is null)
    or (p_connection_protocol is not null and (
      p_connection_protocol <> btrim(p_connection_protocol)
      or p_connection_protocol !~ '^[A-Za-z][A-Za-z0-9+.-]*$'
      or p_connection_host <> btrim(p_connection_host)
      or p_connection_host ~ '[[:cntrl:][:space:]]'
      or p_connection_port not between 1 and 65535
    ))
  then raise sqlstate 'PT400' using message = 'invalid_instance_connection_descriptor'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  if v_operation.operation_kind <> 'provision_instance' or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'instance_instance_not_found'; end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if v_operation.status = 'completed' then
    if v_instance.provider_instance_ref <> p_provider_instance_ref or v_instance.state <> 'ready'
      or v_instance.connection_protocol is distinct from p_connection_protocol
      or v_instance.connection_host is distinct from p_connection_host
      or v_instance.connection_port is distinct from p_connection_port
    then raise sqlstate 'PT409' using message = 'instance_completion_conflict'; end if;
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.status::text, v_generation.status::text, v_generation.slot::text,
      v_instance.state::text, v_instance.instance_incarnation, v_instance.expires_at,
      v_instance.provider_instance_ref, v_instance.connection_protocol,
      v_instance.connection_host, v_instance.connection_port;
    return;
  end if;
  if v_operation.status <> 'claimed' or v_operation.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'provisioning' or v_instance.provision_lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed'; end if;
  if v_instance.provisioning_deadline_at <= clock_timestamp() or v_instance.expires_at <= clock_timestamp()
  then raise sqlstate 'PT409' using message = 'instance_provisioning_deadline_expired'; end if;
  if v_generation.backend <> 'instance' or v_generation.slot <> 'pending' or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if not private.assignment_generation_instance_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'instance_generation_prerequisites_incomplete';
  end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  if not private.challenge_execution_eligible(
    v_operation.profile_id, v_operation.assignment_id, v_operation.course_id, clock_timestamp()
  ) then
    raise sqlstate 'PT409' using message = 'instance_execution_window_closed';
  end if;
  update private.assignment_instances as instance
  set state = 'ready', provider_instance_ref = p_provider_instance_ref,
      connection_protocol = p_connection_protocol, connection_host = p_connection_host,
      connection_port = p_connection_port, ready_at = clock_timestamp(), failure_reason = null
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.assignment_generations as generation
  set slot = null, status = 'superseded', superseded_at = clock_timestamp()
  where generation.profile_id = v_generation.profile_id and generation.assignment_id = v_generation.assignment_id
    and generation.slot = 'current';
  update private.assignment_generations as generation
  set slot = 'current', status = 'ready', ready_at = clock_timestamp()
  where generation.generation_id = v_generation.generation_id returning generation.* into v_generation;
  update private.assignment_generation_operations as operation
  set status = 'completed', completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.status::text, v_generation.status::text, v_generation.slot::text,
    v_instance.state::text, v_instance.instance_incarnation, v_instance.expires_at,
    v_instance.provider_instance_ref, v_instance.connection_protocol,
    v_instance.connection_host, v_instance.connection_port;
end
$function$;

create function private.fail_assignment_instance_provision(
  p_operation_id uuid,
  p_provision_lease_token uuid,
  p_instance_id uuid,
  p_instance_incarnation uuid,
  p_reason text
)
returns table (
  instance_id uuid, operation_id uuid, generation_id uuid, operation_status text,
  generation_status text, instance_state text
)
language plpgsql security definer set search_path = '' as $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_instance private.assignment_instances%rowtype;
  v_reason text;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null or p_instance_id is null
    or p_instance_incarnation is null or p_reason is null
  then raise sqlstate 'PT400' using message = 'instance_provision_failure_required'; end if;
  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_instance_failure_reason';
  end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  if v_operation.operation_kind <> 'provision_instance' or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'instance_instance_not_found'; end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if v_operation.status = 'failed' then
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.status::text, v_generation.status::text, v_instance.state::text;
    return;
  end if;
  if v_operation.status <> 'claimed' or v_operation.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'provisioning'
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed'; end if;
  update private.assignment_instances as instance
  set state = 'cleanup_pending', failure_reason = v_reason
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.assignment_generations as generation
  set slot = null, status = 'failed', failed_at = clock_timestamp(), terminal_reason = v_reason
  where generation.generation_id = v_generation.generation_id returning generation.* into v_generation;
  update private.assignment_generation_operations as operation
  set status = 'failed', failed_at = clock_timestamp(), terminal_reason = v_reason
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.status::text, v_generation.status::text, v_instance.state::text;
end
$function$;

comment on table private.assignment_instance_capacity is
  'Operator-managed instance capacity, provisioning timeout, and bounded lifetime.';
comment on table private.assignment_instances is
  'Fenced instance reservations; ready means verified during provisioning only.';
comment on function private.configure_assignment_instance_capacity(integer, integer, integer, integer, integer) is
  'Set bounded instance fleet capacity, provisioning timeout, and execution lifetime.';
comment on function private.assignment_generation_instance_prerequisites_complete(uuid) is
  'Check that a pending instance generation has committed artifact provenance and every verifier.';
comment on function private.renew_assignment_instance_provision(uuid, uuid, integer) is
  'Renew an active provisioning lease; this is not instance health reporting.';
comment on function private.claim_assignment_instance_provision(uuid, uuid, integer) is
  'Claim or recover one fenced, idempotent instance provision operation.';
comment on function private.complete_assignment_instance_provision(uuid, uuid, uuid, uuid, text, text, text, integer) is
  'Commit one verified instance readiness event and a non-secret connection descriptor.';
comment on function private.fail_assignment_instance_provision(uuid, uuid, uuid, uuid, text) is
  'Record a terminal provisioning failure; a later event trigger queues cleanup.';
