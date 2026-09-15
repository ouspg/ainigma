SET local check_function_bodies = off;

CREATE TABLE "private"."assignment_vm_capacity" (
  "capacity_key"                  boolean                  NOT NULL DEFAULT true,
  "global_resource_limit"         private.positive_integer NOT NULL DEFAULT 20,
  "max_concurrent_provisioning"   private.positive_integer NOT NULL DEFAULT 2,
  "max_lifetime_seconds"          private.positive_integer NOT NULL DEFAULT 2700,
  "max_absolute_lifetime_seconds" private.positive_integer NOT NULL DEFAULT 7200,
  "capacity_wait_seconds"         private.positive_integer NOT NULL DEFAULT 900,
  "updated_at"                    timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_vm_capacity_global_limit_check" CHECK ((((global_resource_limit)::integer >= 1) AND ((global_resource_limit)::integer <= 1000))),
  CONSTRAINT "assignment_vm_capacity_lifetime_check"
    CHECK
    (((((max_lifetime_seconds)::integer >= 60) AND ((max_lifetime_seconds)::integer <= 7200)) AND (((max_absolute_lifetime_seconds)::integer >= 60) AND
    ((max_absolute_lifetime_seconds)::integer <= 7200)) AND ((max_lifetime_seconds)::integer <= (max_absolute_lifetime_seconds)::integer))),
  CONSTRAINT "assignment_vm_capacity_pkey" PRIMARY KEY (capacity_key),
  CONSTRAINT "assignment_vm_capacity_provisioning_limit_check"
    CHECK
    (((((max_concurrent_provisioning)::integer >= 1) AND ((max_concurrent_provisioning)::integer <= 20)) AND ((max_concurrent_provisioning)::integer <=
    (global_resource_limit)::integer))),
  CONSTRAINT "assignment_vm_capacity_singleton_check" CHECK (capacity_key),
  CONSTRAINT "assignment_vm_capacity_wait_check" CHECK ((((capacity_wait_seconds)::integer >= 60) AND ((capacity_wait_seconds)::integer <= 900)))
);

ALTER TABLE "private"."assignment_vm_capacity"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_vm_capacity"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_vm_instances" (
  "instance_id"           uuid                                         NOT NULL DEFAULT gen_random_uuid(),
  "generation_id"         uuid                                         NOT NULL,
  "profile_id"            uuid                                         NOT NULL,
  "assignment_id"         uuid                                         NOT NULL,
  "course_id"             uuid                                         NOT NULL,
  "operation_id"          uuid                                         NOT NULL,
  "operation_kind"        private.assignment_generation_operation_kind NOT NULL DEFAULT 'provision_vm'::private.assignment_generation_operation_kind,
  "worker_host_id"        uuid                                         NOT NULL,
  "process_generation"    uuid                                         NOT NULL,
  "provision_lease_token" uuid                                         NOT NULL,
  "runtime_lease_token"   uuid                                         NOT NULL DEFAULT gen_random_uuid(),
  "instance_incarnation"  uuid                                         NOT NULL DEFAULT gen_random_uuid(),
  "resource_units"        private.positive_integer                     NOT NULL DEFAULT 1,
  "provider_instance_ref" text,
  "authorized_at"         timestamp with time zone                     NOT NULL DEFAULT clock_timestamp(),
  "expires_at"            timestamp with time zone                     NOT NULL,
  "ready_at"              timestamp with time zone,
  "last_heartbeat_at"     timestamp with time zone,
  "stopped_at"            timestamp with time zone,
  "cleanup_confirmed_at"  timestamp with time zone,
  "failure_reason"        text,
  "created_at"            timestamp with time zone                     NOT NULL DEFAULT clock_timestamp(),
  "updated_at"            timestamp with time zone                     NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_vm_instances_expiry_check" CHECK ((expires_at > authorized_at)),
  CONSTRAINT "assignment_vm_instances_failure_reason_check"
    CHECK (((failure_reason IS NULL) OR ((failure_reason = btrim(failure_reason)) AND ((char_length(failure_reason) >= 1) AND (char_length(failure_reason) <= 2000))))),
  CONSTRAINT "assignment_vm_instances_generation_unique" UNIQUE (generation_id),
  CONSTRAINT "assignment_vm_instances_operation_kind_check" CHECK ((operation_kind = 'provision_vm'::private.assignment_generation_operation_kind)),
  CONSTRAINT "assignment_vm_instances_operation_unique" UNIQUE (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind),
  CONSTRAINT "assignment_vm_instances_pkey" PRIMARY KEY (instance_id),
  CONSTRAINT "assignment_vm_instances_provider_ref_check"
    CHECK
    (((provider_instance_ref IS NULL) OR ((provider_instance_ref = btrim(provider_instance_ref)) AND ((char_length(provider_instance_ref) >= 1) AND
    (char_length(provider_instance_ref) <= 255)) AND (provider_instance_ref !~ '[[:cntrl:]]'::text))))
);

ALTER TABLE "private"."assignment_vm_instances"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_vm_instances"
  FORCE ROW LEVEL SECURITY;

CREATE TYPE "private"."assignment_vm_cleanup_state" AS ENUM (
  'not_needed',
  'pending',
  'confirmed'
);

ALTER TABLE "private"."assignment_vm_instances"
  ADD COLUMN "cleanup_state" private.assignment_vm_cleanup_state NOT NULL;

CREATE TYPE "private"."assignment_vm_desired_state" AS ENUM (
  'running',
  'stop_requested',
  'cleanup_requested',
  'stopped'
);

ALTER TABLE "private"."assignment_vm_instances"
  ADD COLUMN "desired_state" private.assignment_vm_desired_state NOT NULL;

CREATE TYPE "private"."assignment_vm_instance_state" AS ENUM (
  'provisioning',
  'running',
  'stopping',
  'unknown',
  'cleanup_pending',
  'stopped'
);

ALTER TABLE "private"."assignment_vm_instances"
  ADD COLUMN "state" private.assignment_vm_instance_state NOT NULL;

CREATE TYPE "private"."assignment_vm_observed_state" AS ENUM (
  'provisioning',
  'running',
  'stopping',
  'stopped',
  'unknown',
  'missing'
);

ALTER TABLE "private"."assignment_vm_instances"
  ADD COLUMN "observed_state" private.assignment_vm_observed_state NOT NULL;

CREATE OR REPLACE FUNCTION private.assignment_generation_vm_prerequisites_complete (
  p_generation_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM ((private.assignment_generations generation
              JOIN private.assignment_generation_artifacts artifact
                ON
                (((artifact.generation_id = generation.generation_id) AND (artifact.profile_id = generation.profile_id) AND (artifact.assignment_id = generation.assignment_id) AND
                (artifact.course_id = generation.course_id))))
              JOIN private.assignment_generation_operations builder_operation
                ON
                (((builder_operation.operation_id = artifact.operation_id) AND (builder_operation.generation_id = artifact.generation_id) AND (builder_operation.profile_id =
                artifact.profile_id) AND (builder_operation.assignment_id = artifact.assignment_id) AND (builder_operation.course_id = artifact.course_id) AND
                (builder_operation.operation_kind = 'build_assignment_artifact'::private.assignment_generation_operation_kind) AND
                (builder_operation.status = 'completed'::private.assignment_generation_operation_status))))
           WHERE
             ((generation.generation_id = assignment_generation_vm_prerequisites_complete.p_generation_id) AND (generation.backend = 'vm'::private.assignment_backend) AND
             (generation.slot = 'pending'::private.assignment_generation_slot) AND (generation.status = 'pending'::private.assignment_generation_status) AND (NOT (EXISTS ( SELECT 1
                    FROM private.assignment_version_subparts subpart
                   WHERE
                     ((subpart.assignment_version_id = generation.assignment_version_id) AND (subpart.assignment_definition_id = generation.assignment_definition_id) AND
                     ((subpart.assignment_key)::text = (generation.assignment_key)::text) AND
                     (subpart.subpart_type = ANY (ARRAY['learner_answer'::private.assignment_subpart_type, 'shared_answer'::private.assignment_subpart_type])) AND
                     (NOT (EXISTS ( SELECT 1
                            FROM private.assignment_verifiers verifier
                           WHERE
                             ((verifier.assignment_version_id = subpart.assignment_version_id) AND (verifier.assignment_definition_id = subpart.assignment_definition_id) AND
                             ((verifier.assignment_key)::text = (subpart.assignment_key)::text) AND (verifier.subpart_id = subpart.id) AND
                             ((verifier.subpart_key)::text = (subpart.subpart_key)::text) AND
                             (((subpart.verifier_kind = 'shared'::private.assignment_verifier_kind) AND (verifier.verifier_kind = 'shared'::private.assignment_verifier_kind) AND
                             (verifier.generation_id IS NULL)) OR
                             ((subpart.verifier_kind = 'generated'::private.assignment_verifier_kind) AND (verifier.verifier_kind = 'generated'::private.assignment_verifier_kind)
                             AND (verifier.generation_id = generation.generation_id) AND (verifier.profile_id = generation.profile_id) AND
                             (verifier.assignment_id = generation.assignment_id) AND (verifier.course_id = generation.course_id))))))))))))))
  AS "exists";
END;

ALTER FUNCTION "private"."assignment_generation_vm_prerequisites_complete"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_assignment_vm_provision (
  p_operation_id       uuid,
  p_process_generation uuid,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    instance_id           uuid,
    operation_id          uuid,
    generation_id         uuid,
    assignment_id         uuid,
    assignment_version    text,
    instance_incarnation  uuid,
    provision_lease_token uuid,
    runtime_lease_token   uuid,
    expires_at            timestamp with time zone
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

ALTER FUNCTION "private"."complete_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.configure_assignment_vm_capacity (
  p_global_resource_limit         integer,
  p_max_concurrent_provisioning   integer,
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
    or p_max_lifetime_seconds is null
    or p_max_absolute_lifetime_seconds is null
    or p_capacity_wait_seconds is null
    or p_global_resource_limit not between 1 and 1000
    or p_max_concurrent_provisioning not between 1 and 20
    or p_max_concurrent_provisioning > p_global_resource_limit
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
      max_lifetime_seconds = p_max_lifetime_seconds,
      max_absolute_lifetime_seconds = p_max_absolute_lifetime_seconds,
      capacity_wait_seconds = p_capacity_wait_seconds,
      updated_at = clock_timestamp()
  where capacity.capacity_key;
end
$function$;

ALTER FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.fail_assignment_vm_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_instance_id           uuid,
  p_instance_incarnation  uuid,
  p_reason                text
)
  RETURNS TABLE (
    instance_id       uuid,
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text,
    instance_state    text,
    cleanup_state     text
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
  v_reason text;
begin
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

ALTER FUNCTION "private"."fail_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.heartbeat_assignment_vm_instance (
  p_instance_id          uuid,
  p_instance_incarnation uuid,
  p_runtime_lease_token  uuid,
  p_observed_state       private.assignment_vm_observed_state
)
  RETURNS TABLE (
    instance_id          uuid,
    instance_incarnation uuid,
    instance_state       text,
    observed_state       text,
    expires_at           timestamp with time zone,
    last_heartbeat_at    timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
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

ALTER FUNCTION "private"."heartbeat_assignment_vm_instance"(uuid, uuid, uuid, private.assignment_vm_observed_state) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.renew_assignment_vm_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_lease_seconds         integer DEFAULT 300
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_lease_expires_at timestamptz;
begin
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

ALTER FUNCTION "private"."renew_assignment_vm_provision"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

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

ALTER TABLE "private"."assignment_vm_instances"
  ADD CONSTRAINT "assignment_vm_instances_generation_fkey" FOREIGN KEY (generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_vm_instances"
  ADD CONSTRAINT "assignment_vm_instances_lifecycle_check"
    CHECK
    ((((state = 'provisioning'::private.assignment_vm_instance_state) AND (desired_state = 'running'::private.assignment_vm_desired_state) AND (observed_state =
    'provisioning'::private.assignment_vm_observed_state) AND (cleanup_state = 'not_needed'::private.assignment_vm_cleanup_state) AND (provider_instance_ref IS NULL) AND
    (ready_at IS NULL) AND (stopped_at IS NULL) AND (cleanup_confirmed_at IS NULL)) OR
    ((state = 'running'::private.assignment_vm_instance_state) AND (desired_state = 'running'::private.assignment_vm_desired_state) AND (observed_state =
    'running'::private.assignment_vm_observed_state) AND (cleanup_state = 'not_needed'::private.assignment_vm_cleanup_state) AND (provider_instance_ref IS
    NOT NULL) AND (ready_at IS
    NOT NULL) AND (stopped_at IS NULL) AND (cleanup_confirmed_at IS NULL)) OR
    ((state = 'stopping'::private.assignment_vm_instance_state) AND (desired_state = 'stop_requested'::private.assignment_vm_desired_state) AND (observed_state = ANY
    (ARRAY['stopping'::private.assignment_vm_observed_state, 'unknown'::private.assignment_vm_observed_state])) AND (cleanup_state = 'pending'::private.assignment_vm_cleanup_state)
    AND (cleanup_confirmed_at IS NULL)) OR
    ((state = 'unknown'::private.assignment_vm_instance_state) AND (desired_state = ANY (ARRAY['running'::private.assignment_vm_desired_state,
    'cleanup_requested'::private.assignment_vm_desired_state])) AND (observed_state = 'unknown'::private.assignment_vm_observed_state) AND
    (cleanup_state = ANY (ARRAY['not_needed'::private.assignment_vm_cleanup_state, 'pending'::private.assignment_vm_cleanup_state])) AND (cleanup_confirmed_at IS NULL)) OR
    ((state = 'cleanup_pending'::private.assignment_vm_instance_state) AND (desired_state = 'cleanup_requested'::private.assignment_vm_desired_state) AND (observed_state = ANY
    (ARRAY['unknown'::private.assignment_vm_observed_state, 'missing'::private.assignment_vm_observed_state, 'stopping'::private.assignment_vm_observed_state])) AND
    (cleanup_state = 'pending'::private.assignment_vm_cleanup_state) AND (cleanup_confirmed_at IS NULL)) OR
    ((state = 'stopped'::private.assignment_vm_instance_state) AND (desired_state = 'stopped'::private.assignment_vm_desired_state) AND (observed_state =
    'stopped'::private.assignment_vm_observed_state) AND (cleanup_state = 'confirmed'::private.assignment_vm_cleanup_state) AND (cleanup_confirmed_at IS
    NOT NULL) AND (stopped_at IS NOT NULL))));

ALTER TABLE "private"."assignment_vm_instances"
  ADD CONSTRAINT "assignment_vm_instances_operation_fkey" FOREIGN KEY (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind)
    REFERENCES private.assignment_generation_operations(operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_vm_instances"
  ADD CONSTRAINT "assignment_vm_instances_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

CREATE INDEX assignment_generations_pending_vm_profile_idx ON private.assignment_generations USING btree (profile_id, created_at DESC)
  WHERE ((backend = 'vm'::private.assignment_backend) AND (slot = 'pending'::private.assignment_generation_slot));

CREATE UNIQUE INDEX assignment_generations_pending_vm_profile_uidx ON private.assignment_generations USING btree (profile_id)
  WHERE ((backend = 'vm'::private.assignment_backend) AND (slot = 'pending'::private.assignment_generation_slot));

CREATE INDEX assignment_vm_instances_generation_idx ON private.assignment_vm_instances USING btree (generation_id, created_at DESC);

CREATE UNIQUE INDEX assignment_vm_instances_open_profile_uidx ON private.assignment_vm_instances USING btree (profile_id)
  WHERE
    (state = ANY (ARRAY['provisioning'::private.assignment_vm_instance_state, 'running'::private.assignment_vm_instance_state, 'stopping'::private.assignment_vm_instance_state,
    'unknown'::private.assignment_vm_instance_state, 'cleanup_pending'::private.assignment_vm_instance_state]));

CREATE UNIQUE INDEX assignment_vm_instances_provider_ref_uidx ON private.assignment_vm_instances USING btree (provider_instance_ref)
  WHERE (provider_instance_ref IS NOT NULL);

CREATE INDEX assignment_vm_instances_worker_state_idx ON private.assignment_vm_instances USING btree (worker_host_id, state, expires_at);

CREATE TRIGGER assignment_vm_instances_set_updated_at
  BEFORE UPDATE ON private.assignment_vm_instances
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE POLICY "assignment_vm_capacity_function_access" ON "private"."assignment_vm_capacity"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_vm_instances_function_access" ON "private"."assignment_vm_instances"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

COMMENT ON FUNCTION "private"."assignment_generation_vm_prerequisites_complete"(uuid) IS 'Check that a pending VM generation has committed artifact provenance and every verifier.';

COMMENT ON FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer) IS 'Atomically reserve VM capacity and one learner-scoped instance incarnation for a fenced VM operation.';

COMMENT ON FUNCTION "private"."complete_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) IS 'Commit VM readiness and promote its generation only after exact worker and prerequisite checks.';

COMMENT ON FUNCTION "private"."fail_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) IS 'Fence a failed VM provision and retain a cleanup-pending physical-resource reservation.';

COMMENT ON FUNCTION "private"."heartbeat_assignment_vm_instance"(uuid, uuid, uuid, private.assignment_vm_observed_state) IS 'Record a bounded VM observation using the worker host, process generation, and runtime lease.';

COMMENT ON FUNCTION "private"."renew_assignment_vm_provision"(uuid, uuid, integer) IS 'Renew an active VM provisioning lease without accepting a caller-supplied host identity.';

COMMENT ON TABLE "private"."assignment_vm_capacity" IS 'Operator-managed VM resource defaults and bounded provisioning capacity.';

COMMENT ON TABLE "private"."assignment_vm_instances" IS 'Private VM reservations with separate desired, observed, cleanup, and incarnation state.';

REVOKE ALL ON FUNCTION "private"."assignment_generation_vm_prerequisites_complete"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."complete_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."fail_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."fail_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."heartbeat_assignment_vm_instance"(uuid, uuid, uuid, private.assignment_vm_observed_state) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."heartbeat_assignment_vm_instance"(uuid, uuid, uuid, private.assignment_vm_observed_state) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."renew_assignment_vm_provision"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_assignment_vm_provision"(uuid, uuid, integer) TO "ainigma_vm_worker";

GRANT SELECT, UPDATE ON TABLE "private"."assignment_vm_capacity" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_vm_capacity" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_vm_instances" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_vm_instances" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_vm_cleanup_state" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_vm_desired_state" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_vm_instance_state" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_vm_observed_state" TO "postgres";
