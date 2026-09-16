SET local check_function_bodies = off;

DROP INDEX "private"."assignment_grading_events_award_uidx";

ALTER TABLE "private"."assignment_bookmarks"
  DROP CONSTRAINT "assignment_bookmarks_assignment_fkey";

ALTER TABLE "private"."assignment_bookmarks"
  DROP CONSTRAINT "assignment_bookmarks_pkey";

ALTER TABLE "private"."assignment_generations"
  DROP CONSTRAINT "assignment_generations_assignment_fkey";

ALTER TABLE "private"."assignment_grading_events"
  DROP CONSTRAINT "assignment_grading_events_assignment_fkey";

ALTER TABLE "private"."assignment_grading_events"
  DROP CONSTRAINT "assignment_grading_events_generation_fkey";

ALTER TABLE "private"."assignment_submissions"
  DROP CONSTRAINT "assignment_submissions_assignment_fkey";

ALTER TABLE "private"."assignment_submissions"
  DROP CONSTRAINT "assignment_submissions_generation_fkey";

ALTER TABLE "private"."assignment_subpart_progress"
  DROP CONSTRAINT "assignment_subpart_progress_assignment_fkey";

ALTER TABLE "private"."assignment_subpart_progress"
  DROP CONSTRAINT "assignment_subpart_progress_generation_fkey";

ALTER TABLE "private"."assignment_subpart_progress"
  DROP CONSTRAINT "assignment_subpart_progress_pkey";

ALTER TABLE "private"."assignments"
  DROP CONSTRAINT "assignments_generation_parent_unique";

CREATE OR REPLACE FUNCTION private.advance_offering_assignment_contracts()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  update private.assignments as assignment
  set course_definition_release_id = mapping.course_definition_release_id,
      assignment_version_id = mapping.assignment_version_id
  from private.course_release_assignments as mapping
  where assignment.course_id = new.id
    and mapping.course_definition_release_id = new.course_definition_release_id
    and mapping.assignment_definition_id = assignment.assignment_definition_id
    and mapping.assignment_key = assignment.assignment_key
    and (assignment.course_definition_release_id <> mapping.course_definition_release_id
      or assignment.assignment_version_id <> mapping.assignment_version_id);
  return new;
end
$function$;

ALTER FUNCTION "private"."advance_offering_assignment_contracts"() OWNER TO "ainigma_function_owner";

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

  if not exists (
    select 1
    from private.worker_assignment_support as support
    where support.worker_host_id = v_worker_host_id
      and support.assignment_backend = v_generation.backend
      and private.assignment_version_satisfies_range(
        v_assignment_version.assignment_version,
        support.assignment_version_range
      )
      and support.capabilities @> v_assignment_version.required_capabilities
      and support.labels @> v_assignment_version.required_labels
  ) then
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

CREATE OR REPLACE FUNCTION private.claim_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_process_generation   uuid,
  p_lease_seconds        integer DEFAULT 300
)
  RETURNS TABLE (
    control_operation_id    uuid,
    instance_id             uuid,
    generation_id           uuid,
    control_kind            text,
    instance_incarnation    uuid,
    provider_instance_ref   text,
    lease_token             uuid,
    lease_expires_at        timestamp with time zone,
    process_generation      uuid,
    successor_generation_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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

CREATE OR REPLACE FUNCTION private.complete_assignment_artifact_build (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_artifact_ref    text,
  p_artifact_digest text
)
  RETURNS TABLE (
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text,
    slot              text,
    artifact_digest   text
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
  v_artifact private.assignment_generation_artifacts%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_artifact_ref is null or p_artifact_digest is null
  then
    raise sqlstate 'PT400' using message = 'artifact_completion_request_required';
  end if;

  if p_artifact_ref <> btrim(p_artifact_ref)
    or char_length(p_artifact_ref) not between 1 and 2048
    or p_artifact_ref ~ '[[:cntrl:]]'
    or p_artifact_digest !~ '^[0-9a-f]{64}$'
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_provenance';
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

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.status = 'completed' then
    select artifact.*
    into v_artifact
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_operation.generation_id
      and artifact.profile_id = v_operation.profile_id
      and artifact.assignment_id = v_operation.assignment_id
      and artifact.course_id = v_operation.course_id;

    if not found
      or v_artifact.artifact_ref <> p_artifact_ref
      or v_artifact.artifact_digest <> p_artifact_digest
    then
      raise sqlstate 'PT409' using message = 'artifact_completion_conflict';
    end if;

    select generation.*
    into v_generation
    from private.assignment_generations as generation
    where generation.generation_id = v_operation.generation_id
      and generation.profile_id = v_operation.profile_id
      and generation.assignment_id = v_operation.assignment_id
      and generation.course_id = v_operation.course_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text,
           v_generation.slot::text,
           v_artifact.artifact_digest;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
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

  if not exists (
    select 1
    from private.assignment_versions as version
    join private.worker_assignment_support as support
      on support.worker_host_id = v_worker_host_id
     and support.assignment_backend = v_generation.backend
     and private.assignment_version_satisfies_range(
       version.assignment_version,
       support.assignment_version_range
     )
     and support.capabilities @> version.required_capabilities
     and support.labels @> version.required_labels
    where version.id = v_generation.assignment_version_id
      and version.assignment_definition_id = v_generation.assignment_definition_id
      and version.assignment_key = v_generation.assignment_key
  ) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;

  if exists (
    select 1
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_generation.generation_id
  ) then
    raise sqlstate 'PT409' using message = 'artifact_already_committed';
  end if;

  if exists (
    select 1
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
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
              and verifier.generation_id = v_generation.generation_id
              and verifier.profile_id = v_generation.profile_id
              and verifier.assignment_id = v_generation.assignment_id
              and verifier.course_id = v_generation.course_id
            )
          )
      )
  ) then
    raise sqlstate 'PT409' using message = 'assignment_verifiers_incomplete';
  end if;

  insert into private.assignment_generation_artifacts (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_id,
    operation_kind,
    artifact_ref,
    artifact_digest
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    v_operation.operation_id,
    v_operation.operation_kind,
    p_artifact_ref,
    p_artifact_digest
  )
  returning * into v_artifact;

  if v_generation.backend = 'artifact' then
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
  end if;

  update private.assignment_generation_operations as operation
  set status = 'completed',
      completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  if v_generation.backend = 'vm' then
    perform private.enqueue_assignment_operation(
      v_generation.generation_id,
      'provision_vm'
    );
  end if;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text,
         v_generation.slot::text,
         v_artifact.artifact_digest;
end
$function$;

CREATE OR REPLACE FUNCTION private.complete_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_lease_token          uuid,
  p_instance_id          uuid,
  p_instance_incarnation uuid
)
  RETURNS TABLE (
    control_operation_id    uuid,
    instance_id             uuid,
    generation_id           uuid,
    control_kind            text,
    control_status          text,
    instance_state          text,
    cleanup_state           text,
    successor_generation_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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

CREATE OR REPLACE FUNCTION private.fail_assignment_artifact_build (
  p_operation_id uuid,
  p_lease_token  uuid,
  p_reason       text
)
  RETURNS TABLE (
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text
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
  v_reason text;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null or p_reason is null then
    raise sqlstate 'PT400' using message = 'artifact_failure_request_required';
  end if;

  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_artifact_failure_reason';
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

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.status = 'failed' then
    select generation.*
    into v_generation
    from private.assignment_generations as generation
    where generation.generation_id = v_operation.generation_id
      and generation.profile_id = v_operation.profile_id
      and generation.assignment_id = v_operation.assignment_id
      and generation.course_id = v_operation.course_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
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

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text;
end
$function$;

CREATE OR REPLACE FUNCTION private.fail_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_lease_token          uuid,
  p_instance_id          uuid,
  p_instance_incarnation uuid,
  p_reason               text
)
  RETURNS TABLE (
    control_operation_id    uuid,
    instance_id             uuid,
    generation_id           uuid,
    control_kind            text,
    control_status          text,
    instance_state          text,
    cleanup_state           text,
    successor_generation_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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

CREATE OR REPLACE FUNCTION private.lock_assignment_execution (
  p_course_id      uuid,
  p_profile_id     uuid,
  p_require_active boolean DEFAULT true
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if p_course_id is null then
    return;
  end if;
  perform 1 from public.courses where id = p_course_id for update;
  if p_require_active and not exists (
    select 1 from public.course_memberships
    where course_id = p_course_id and profile_id = p_profile_id
      and role = 'learner' and status = 'active'
  ) then
    raise sqlstate 'PT403' using message = 'assignment_membership_inactive';
  end if;
end
$function$;

ALTER FUNCTION "private"."lock_assignment_execution"(uuid, uuid, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_course_offering_assignments (
  p_offering_key text,
  p_assignments  jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_course_definition_key text;
  v_release_id uuid;
  v_item jsonb;
  v_assignment_key private.assignment_key;
  v_group_key private.assignment_group_key;
  v_deadline timestamptz;
  v_group_id uuid;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing private.assignments%rowtype;
  v_inserted integer := 0;
begin
  if p_offering_key is null or p_assignments is null
    or pg_catalog.jsonb_typeof(p_assignments) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;

  select course.id,
         course.course_definition_key,
         course.course_definition_release_id
  into v_course_id,
       v_course_definition_key,
       v_release_id
  from public.courses as course
  where course.offering_key = p_offering_key
  for update;

  if v_course_id is null then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_assignments) as item(value)
  loop
    if v_item->>'assignment_key' is null or v_item->>'group_key' is null then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;

    v_assignment_key := (v_item->>'assignment_key')::private.assignment_key;
    v_group_key := (v_item->>'group_key')::private.assignment_group_key;
    v_deadline := case
      when v_item ? 'submission_deadline'
        and v_item->>'submission_deadline' is not null
      then (v_item->>'submission_deadline')::timestamptz
      else null
    end;

    select group_row.id
    into v_group_id
    from private.assignment_groups as group_row
    where group_row.course_id = v_course_id
      and group_row.group_key = v_group_key
    for update;

    if v_group_id is null then
      insert into private.assignment_groups (
        course_id,
        group_key,
        submission_deadline
      )
      values (v_course_id, v_group_key, v_deadline)
      returning id into v_group_id;
    elsif (
      select group_row.submission_deadline
      from private.assignment_groups as group_row
      where group_row.id = v_group_id
    ) is distinct from v_deadline then
      raise sqlstate 'PT409' using message = 'assignment_group_deadline_mismatch';
    end if;

    select release_assignment.assignment_definition_id,
           release_assignment.assignment_version_id
    into v_definition_id,
         v_version_id
    from private.course_release_assignments as release_assignment
    where release_assignment.course_definition_release_id = v_release_id
      and release_assignment.course_definition_key = v_course_definition_key
      and release_assignment.assignment_key = v_assignment_key;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'assignment_not_published_in_release';
    end if;

    insert into private.assignments (
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      assignment_group_id
    )
    values (
      v_course_id,
      v_course_definition_key,
      v_release_id,
      v_definition_id,
      v_version_id,
      v_assignment_key,
      v_group_id
    )
    on conflict (course_id, assignment_key) do nothing
    returning * into v_existing;

    if v_existing.id is null then
      select assignment.*
      into strict v_existing
      from private.assignments as assignment
      where assignment.course_id = v_course_id
        and assignment.assignment_key = v_assignment_key
      for update;

      if v_existing.assignment_definition_id <> v_definition_id
        or v_existing.assignment_group_id <> v_group_id
      then
        raise sqlstate 'PT409' using message = 'assignment_publication_conflict';
      end if;

      update private.assignments
      set course_definition_release_id = v_release_id,
          assignment_version_id = v_version_id
      where id = v_existing.id
        and (course_definition_release_id <> v_release_id
          or assignment_version_id <> v_version_id);
    else
      v_inserted := v_inserted + 1;
    end if;
  end loop;

  return v_inserted;
end
$function$;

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

    v_cleanup_required :=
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

      if v_instance.state = 'provisioning'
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
      if v_deadline is not null and v_deadline <= v_now then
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
            'assignment deadline closed'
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

CREATE OR REPLACE FUNCTION private.refresh_assignment_generation_locks()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  -- A points-only edit preserves completion. New unfinished required answer
  -- parts unlock generation, while bookmarks never impose a generation lock.
  update private.assignment_learner_states as state
  set generation_locked_at = case
    when exists (
      select 1 from private.assignment_version_subparts as subpart
      where subpart.assignment_version_id = new.assignment_version_id
        and subpart.is_required
        and subpart.subpart_type in ('learner_answer', 'shared_answer')
    ) and not exists (
      select 1 from private.assignment_version_subparts as subpart
      where subpart.assignment_version_id = new.assignment_version_id
        and subpart.is_required
        and subpart.subpart_type in ('learner_answer', 'shared_answer')
        and not exists (
          select 1 from private.assignment_subpart_progress as progress
          where progress.profile_id = state.profile_id
            and progress.assignment_id = state.assignment_id
            and progress.subpart_key = subpart.subpart_key
        )
    ) then coalesce(state.generation_locked_at, clock_timestamp())
    else null end
  where state.assignment_id = new.id;
  return new;
end
$function$;

ALTER FUNCTION "private"."refresh_assignment_generation_locks"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_generated_assignment_verifier (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_subpart_key     text,
  p_expected_answer text,
  p_pepper_key_id   uuid
)
  RETURNS uuid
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
  v_subpart private.assignment_version_subparts%rowtype;
  v_normalized_answer text;
  v_expected_digest bytea;
  v_existing private.assignment_verifiers%rowtype;
  v_verifier_id uuid;
  v_previous private.assignment_verifiers%rowtype;
  v_previous_digest bytea;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_subpart_key is null or p_expected_answer is null or p_pepper_key_id is null
  then
    raise sqlstate 'PT400' using message = 'generated_verifier_request_required';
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

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.status <> 'claimed'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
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
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  select subpart.*
  into v_subpart
  from private.assignment_version_subparts as subpart
  where subpart.assignment_version_id = v_generation.assignment_version_id
    and subpart.assignment_definition_id = v_generation.assignment_definition_id
    and subpart.assignment_key = v_generation.assignment_key
    and subpart.subpart_key = p_subpart_key
    and subpart.subpart_type in ('learner_answer', 'shared_answer')
    and subpart.verifier_kind = 'generated';

  if not found then
    raise sqlstate 'PT404' using message = 'generated_verifier_subpart_not_found';
  end if;

  if octet_length(p_expected_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_normalized_answer := private.normalize_assignment_answer(
    v_subpart.normalizer,
    p_expected_answer
  );

  if octet_length(v_normalized_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  if not exists (
    select 1
    from private.assignment_verifier_peppers as pepper
    where pepper.pepper_key_id = p_pepper_key_id
      and pepper.status = 'active'
      and pepper.algorithm = 'hmac-sha256-v1'
  ) then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  v_expected_digest := private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  );

  if v_expected_digest is null then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  if v_expected_digest <> private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  ) then
    raise sqlstate 'PT500' using message = 'verifier_self_test_failed';
  end if;

  -- The learner-assignment lock above serializes registration and promotion.
  -- Compare using each historical pepper so rotation cannot permit flag reuse.
  -- A missing historical key fails closed rather than silently skipping history.
  for v_previous in
    select verifier.*
    from private.assignment_verifiers as verifier
    where verifier.verifier_kind = 'generated'
      and verifier.profile_id = v_generation.profile_id
      and verifier.assignment_id = v_generation.assignment_id
      and verifier.subpart_key = v_subpart.subpart_key
      and verifier.generation_id <> v_generation.generation_id
  loop
    v_previous_digest := private.assignment_hmac_digest(
      v_previous.pepper_key_id, v_normalized_answer
    );
    if v_previous_digest is null then
      raise sqlstate 'PT409' using message = 'verifier_history_unavailable';
    end if;
    if v_previous_digest = v_previous.expected_digest then
      raise sqlstate 'PT409' using message = 'generated_answer_reused';
    end if;
  end loop;

  insert into private.assignment_verifiers (
    verifier_kind,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_id,
    subpart_key,
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    pepper_key_id,
    algorithm,
    expected_digest
  )
  values (
    'generated',
    v_subpart.assignment_version_id,
    v_subpart.assignment_definition_id,
    v_subpart.assignment_key,
    v_subpart.id,
    v_subpart.subpart_key,
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    p_pepper_key_id,
    'hmac-sha256-v1',
    v_expected_digest
  )
  on conflict (generation_id, subpart_id) where verifier_kind = 'generated'
  do nothing
  returning verifier_id into v_verifier_id;

  if v_verifier_id is null then
    select verifier.*
    into strict v_existing
    from private.assignment_verifiers as verifier
    where verifier.verifier_kind = 'generated'
      and verifier.generation_id = v_generation.generation_id
      and verifier.profile_id = v_generation.profile_id
      and verifier.assignment_id = v_generation.assignment_id
      and verifier.course_id = v_generation.course_id
      and verifier.subpart_id = v_subpart.id;

    if v_existing.pepper_key_id <> p_pepper_key_id
      or v_existing.algorithm <> 'hmac-sha256-v1'
      or v_existing.expected_digest <> v_expected_digest
    then
      raise sqlstate 'PT409' using message = 'generated_verifier_conflict';
    end if;

    v_verifier_id := v_existing.verifier_id;
  end if;

  return v_verifier_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.renew_assignment_artifact_build (
  p_operation_id  uuid,
  p_lease_token   uuid,
  p_lease_seconds integer DEFAULT 300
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
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_build_renewal';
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

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.status <> 'claimed'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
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
    and operation.lease_token = p_lease_token
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  return v_lease_expires_at;
end
$function$;

CREATE OR REPLACE FUNCTION private.renew_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_lease_token          uuid,
  p_lease_seconds        integer DEFAULT 300
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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

CREATE OR REPLACE FUNCTION private.revoke_assignment_execution()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.role = 'learner' and old.status = 'active'
    and (new.role <> 'learner' or new.status <> 'active')
  then
    perform private.lock_assignment_execution(new.course_id, new.profile_id, false);
    with cancelled as (
      update private.assignment_generations as generation
      set slot = null, status = 'cancelled', cancelled_at = clock_timestamp(),
          terminal_reason = 'assignment membership revoked'
      where generation.course_id = new.course_id
        and generation.profile_id = new.profile_id
        and generation.slot = 'pending'
      returning generation.generation_id
    )
    update private.assignment_generation_operations as operation
    set status = 'cancelled', cancelled_at = clock_timestamp(),
        terminal_reason = 'assignment membership revoked'
    where operation.generation_id in (select generation_id from cancelled)
      and operation.status in ('queued', 'claimed');

    update private.assignment_vm_instances as instance
    set state = 'cleanup_pending', desired_state = 'cleanup_requested',
        observed_state = 'unknown', cleanup_state = 'pending',
        failure_reason = 'assignment membership revoked'
    where instance.course_id = new.course_id and instance.profile_id = new.profile_id
      and instance.state in ('provisioning', 'running', 'unknown', 'stopping', 'cleanup_pending');
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."revoke_assignment_execution"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_assignment_release_publication()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform 1 from private.assignment_definitions
  where id = new.assignment_definition_id for update;
  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_release_publication"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_assignment_subpart_publication()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform 1 from private.assignment_definitions
  where id = new.assignment_definition_id for update;
  if exists (
    select 1 from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = new.assignment_version_id
      and subpart.subpart_key = new.subpart_key
  ) then
    return new; -- Registration retries still validate all metadata in the RPC.
  end if;
  if exists (
    select 1 from private.course_release_assignments
    where assignment_version_id = new.assignment_version_id
  ) then
    raise sqlstate 'PT409' using message = 'assignment_version_published';
  end if;
  if exists (
    select 1 from private.assignment_version_subparts as subpart
    where subpart.assignment_definition_id = new.assignment_definition_id
      and subpart.subpart_key = new.subpart_key
      and (subpart.subpart_type is distinct from new.subpart_type
        or subpart.normalizer is distinct from new.normalizer
        or subpart.verifier_kind is distinct from new.verifier_kind)
  ) then
    raise sqlstate 'PT409' using message = 'assignment_subpart_identity_conflict';
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_subpart_publication"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_progress (
  p_offering_key   text,
  p_assignment_key text
)
  RETURNS TABLE (
    assignment_key              text,
    assignment_version          text,
    subpart_key                 text,
    subpart_type                text,
    required                    boolean,
    available_points            integer,
    earned_points               integer,
    completed                   boolean,
    completion_source           text,
    bookmarked                  boolean,
    effective_deadline          timestamp with time zone,
    generation_locked           boolean,
    progress_status             text,
    required_subparts_completed integer,
    required_subparts_total     integer,
    earned_points_total         integer,
    available_points_total      integer,
    required_progress_percent   integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_id uuid;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_effective_deadline timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id,
         assignment.id,
         assignment.assignment_key,
         version.assignment_version
  into v_course_id,
       v_assignment_id,
       v_assignment_key,
       v_assignment_version
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.assignment_key = p_assignment_key
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  v_effective_deadline := private.effective_assignment_deadline(
    v_assignment_id,
    v_course_id,
    v_actor_profile_id
  );

  return query
  with subpart_rows as (
    select subpart.id as subpart_id,
           subpart.subpart_key,
           subpart.subpart_type,
           subpart.is_required,
           subpart.points::integer as available_points,
           case
             when subpart.subpart_type = 'bookmark' then coalesce(bookmark.completed, false)
             else progress.profile_id is not null
           end as completed,
           case
             when subpart.subpart_type = 'bookmark' and bookmark.completed then 'bookmark'
             when subpart.subpart_type <> 'bookmark' and progress.profile_id is not null then 'verification'
             else null
           end as completion_source,
           coalesce(bookmark.completed, false) as bookmarked,
           case when progress.profile_id is not null then subpart.points else 0 end::integer as earned_points
    from private.assignment_version_subparts as subpart
    left join private.assignment_subpart_progress as progress
      on progress.profile_id = v_actor_profile_id
     and progress.assignment_id = v_assignment_id
     and progress.subpart_key = subpart.subpart_key
     and progress.assignment_definition_id = subpart.assignment_definition_id
     and progress.assignment_key = subpart.assignment_key
    left join private.assignment_bookmarks as bookmark
      on bookmark.profile_id = v_actor_profile_id
     and bookmark.assignment_id = v_assignment_id
     and bookmark.subpart_key = subpart.subpart_key
     and bookmark.assignment_definition_id = subpart.assignment_definition_id
     and bookmark.assignment_key = subpart.assignment_key
    where subpart.assignment_version_id = (
      select assignment.assignment_version_id
      from private.assignments as assignment
      where assignment.id = v_assignment_id
        and assignment.course_id = v_course_id
    )
  ),
  activity as (
    select coalesce(state.started_at is not null, false)
      or exists (
        select 1
        from private.assignment_subpart_progress as progress
        where progress.profile_id = v_actor_profile_id
          and progress.assignment_id = v_assignment_id
      )
      or exists (
        select 1
        from private.assignment_bookmarks as bookmark
        where bookmark.profile_id = v_actor_profile_id
          and bookmark.assignment_id = v_assignment_id
      ) as has_activity
    from private.assignment_learner_states as state
    where state.profile_id = v_actor_profile_id
      and state.assignment_id = v_assignment_id
      and state.course_id = v_course_id
  ),
  summary as (
    select count(*) filter (where rows.is_required)::integer as required_total,
           count(*) filter (where rows.is_required and rows.completed)::integer as required_completed,
           coalesce(sum(rows.earned_points), 0)::integer as earned_total,
           coalesce(sum(rows.available_points), 0)::integer as available_total,
           coalesce((select activity.has_activity from activity), false) as has_activity
    from subpart_rows as rows
  )
  select v_assignment_key::text,
         v_assignment_version::text,
         rows.subpart_key::text,
         rows.subpart_type::text,
         rows.is_required,
         rows.available_points,
         rows.earned_points,
         rows.completed,
         rows.completion_source,
         rows.bookmarked,
         v_effective_deadline,
         coalesce(state.generation_locked_at is not null, false),
         case
           when summary.required_total = 0 and summary.has_activity then 'in_progress'
           when summary.required_total = 0 then 'not_started'
           when summary.required_completed = summary.required_total then 'completed'
           when summary.has_activity then 'in_progress'
           else 'not_started'
         end,
         summary.required_completed,
         summary.required_total,
         summary.earned_total,
         summary.available_total,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end
  from subpart_rows as rows
  cross join summary
  left join private.assignment_learner_states as state
    on state.profile_id = v_actor_profile_id
   and state.assignment_id = v_assignment_id
   and state.course_id = v_course_id;
end
$function$;

CREATE OR REPLACE FUNCTION public.get_my_course_progress (
  p_offering_key text
)
  RETURNS TABLE (
    offering_key                text,
    required_subparts_completed integer,
    required_subparts_total     integer,
    earned_points               integer,
    available_points            integer,
    progress_percent            integer,
    progress_status             text,
    locked_assignments          integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id
  into v_course_id
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  return query
  with subpart_rows as (
    select assignment.id as assignment_id,
           subpart.id as subpart_id,
           subpart.is_required,
           subpart.points::integer as available_points,
           case
             when subpart.subpart_type = 'bookmark' then coalesce(bookmark.completed, false)
             else progress.profile_id is not null
           end as completed,
           case when progress.profile_id is not null then subpart.points else 0 end::integer as earned_points,
           state.generation_locked_at is not null as generation_locked,
           state.started_at is not null
             or progress.profile_id is not null
             or bookmark.profile_id is not null as has_activity
    from private.assignments as assignment
    join public.courses as course
      on course.id = assignment.course_id
    join private.assignment_version_subparts as subpart
      on subpart.assignment_version_id = assignment.assignment_version_id
     and subpart.assignment_definition_id = assignment.assignment_definition_id
     and subpart.assignment_key = assignment.assignment_key
    left join private.assignment_subpart_progress as progress
      on progress.profile_id = v_actor_profile_id
     and progress.assignment_id = assignment.id
     and progress.subpart_key = subpart.subpart_key
     and progress.assignment_definition_id = subpart.assignment_definition_id
     and progress.assignment_key = subpart.assignment_key
    left join private.assignment_bookmarks as bookmark
      on bookmark.profile_id = v_actor_profile_id
     and bookmark.assignment_id = assignment.id
     and bookmark.subpart_key = subpart.subpart_key
     and bookmark.assignment_definition_id = subpart.assignment_definition_id
     and bookmark.assignment_key = subpart.assignment_key
    left join private.assignment_learner_states as state
      on state.profile_id = v_actor_profile_id
     and state.assignment_id = assignment.id
     and state.course_id = assignment.course_id
    where assignment.course_id = v_course_id
  ),
  summary as (
    select count(*) filter (where rows.is_required)::integer as required_total,
           count(*) filter (where rows.is_required and rows.completed)::integer as required_completed,
           coalesce(sum(rows.earned_points), 0)::integer as earned_total,
           coalesce(sum(rows.available_points), 0)::integer as available_total,
           coalesce(bool_or(rows.has_activity), false) as has_activity,
           count(distinct rows.assignment_id) filter (where rows.generation_locked)::integer as locked_count
    from subpart_rows as rows
  )
  select p_offering_key,
         summary.required_completed,
         summary.required_total,
         summary.earned_total,
         summary.available_total,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end,
         case
           when summary.required_total = 0 and summary.has_activity then 'in_progress'
           when summary.required_total = 0 then 'not_started'
           when summary.required_completed = summary.required_total then 'completed'
           when summary.has_activity then 'in_progress'
           else 'not_started'
         end,
         summary.locked_count
  from summary;
end
$function$;

CREATE OR REPLACE FUNCTION public.list_course_assignment_grades (
  p_offering_key    text,
  p_assignment_key  text    DEFAULT NULL::text,
  p_cursor_event_id bigint  DEFAULT NULL::bigint,
  p_limit           integer DEFAULT 50
)
  RETURNS TABLE (
    profile_id           uuid,
    learner_display_name text,
    assignment_id        uuid,
    assignment_key       text,
    assignment_version   text,
    subpart_key          text,
    required             boolean,
    available_points     integer,
    earned_points        integer,
    completion_source    text,
    generation_id        uuid,
    grading_event_id     bigint,
    attempt_number       integer,
    verified_at          timestamp with time zone,
    effective_deadline   timestamp with time zone,
    generation_locked    boolean
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_limit integer;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where course.offering_key = p_offering_key;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select progress.profile_id,
         profile.display_name,
         progress.assignment_id,
         progress.assignment_key::text,
         version.assignment_version::text,
         progress.subpart_key::text,
         subpart.is_required,
         subpart.points::integer,
         subpart.points::integer,
         progress.source::text,
         progress.source_generation_id,
         event_row.grading_event_id,
         event_row.attempt_number::integer,
         progress.verified_at,
         private.effective_assignment_deadline(
           progress.assignment_id,
           progress.course_id,
           progress.profile_id
         ),
         state.generation_locked_at is not null
  from private.assignment_subpart_progress as progress
  join public.profiles as profile
    on profile.id = progress.profile_id
  join private.assignments as assignment
    on assignment.id = progress.assignment_id
   and assignment.course_id = progress.course_id
   and assignment.assignment_key = progress.assignment_key
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = progress.assignment_definition_id
   and version.assignment_key = progress.assignment_key
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = assignment.assignment_version_id
   and subpart.assignment_definition_id = progress.assignment_definition_id
   and subpart.assignment_key = progress.assignment_key
   and subpart.subpart_key = progress.subpart_key
  join private.assignment_grading_events as event_row
    on event_row.grading_event_id = progress.source_grading_event_id
   and event_row.event_kind = 'award'
  left join private.assignment_learner_states as state
    on state.profile_id = progress.profile_id
   and state.assignment_id = progress.assignment_id
   and state.course_id = progress.course_id
  where progress.course_id = v_course_id
    and (
      p_assignment_key is null
      or assignment.assignment_key::text = p_assignment_key
    )
    and (
      p_cursor_event_id is null
      or event_row.grading_event_id < p_cursor_event_id
    )
  order by event_row.grading_event_id desc
  limit v_limit;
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
  v_required_subpart_count integer;
  v_completed_required_subpart_count integer;
  v_already_completed boolean := false;
  v_grading_event_id bigint;
  v_deadline timestamptz;
  v_retention_until timestamptz;
  v_submission private.assignment_submissions%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();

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

    select count(*)::integer
    into v_required_subpart_count
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_assignment.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.is_required
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    select count(*)::integer
    into v_completed_required_subpart_count
    from private.assignment_version_subparts as subpart
    join private.assignment_subpart_progress as progress
      on progress.profile_id = v_actor_profile_id
     and progress.assignment_id = v_assignment.id
     and progress.subpart_key = subpart.subpart_key
     and progress.assignment_definition_id = subpart.assignment_definition_id
     and progress.assignment_key = subpart.assignment_key
    where subpart.assignment_version_id = v_assignment.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.is_required
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    if v_required_subpart_count > 0
      and v_completed_required_subpart_count = v_required_subpart_count
    then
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

ALTER TABLE "private"."assignment_bookmarks"
  ADD CONSTRAINT "assignment_bookmarks_pkey" PRIMARY KEY (profile_id, assignment_id, subpart_key);

ALTER TABLE "private"."assignment_bookmarks"
  ADD CONSTRAINT "assignment_bookmarks_release_mapping_fkey"
    FOREIGN KEY (course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES private.course_release_assignments(course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD
    CONSTRAINT "assignment_generations_context_unique" UNIQUE
    (generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key);

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_generation_fkey"
    FOREIGN KEY
    (generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES
    private.assignment_generations(generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id,
    assignment_version_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_generation_fkey"
    FOREIGN KEY
    (generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES
    private.assignment_generations(generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id,
    assignment_version_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_generation_fkey"
    FOREIGN KEY
    (source_generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id,
    assignment_key)
    REFERENCES
    private.assignment_generations(generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id,
    assignment_version_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_pkey" PRIMARY KEY (profile_id, assignment_id, subpart_key);

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_generation_parent_unique" UNIQUE (id, course_id, course_definition_key, assignment_definition_id, assignment_key);

ALTER TABLE "private"."assignment_bookmarks"
  ADD CONSTRAINT "assignment_bookmarks_assignment_fkey" FOREIGN KEY (assignment_id, course_id, course_definition_key, assignment_definition_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_assignment_fkey" FOREIGN KEY (assignment_id, course_id, course_definition_key, assignment_definition_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_assignment_fkey" FOREIGN KEY (assignment_id, course_id, course_definition_key, assignment_definition_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_assignment_fkey" FOREIGN KEY (assignment_id, course_id, course_definition_key, assignment_definition_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_assignment_fkey" FOREIGN KEY (assignment_id, course_id, course_definition_key, assignment_definition_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

CREATE UNIQUE INDEX assignment_grading_events_award_uidx ON private.assignment_grading_events USING btree (profile_id, assignment_id, subpart_key)
  WHERE (event_kind = 'award'::private.assignment_grading_event_kind);

CREATE TRIGGER assignment_subparts_validate_publication
  BEFORE INSERT ON private.assignment_version_subparts
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_assignment_subpart_publication();

CREATE TRIGGER assignments_refresh_generation_locks
  AFTER UPDATE OF assignment_version_id ON private.assignments
  FOR EACH ROW
  WHEN ((old.assignment_version_id IS DISTINCT FROM new.assignment_version_id))
  EXECUTE FUNCTION private.refresh_assignment_generation_locks();

CREATE TRIGGER assignment_releases_validate_publication
  BEFORE INSERT ON private.course_release_assignments
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_assignment_release_publication();

CREATE TRIGGER course_memberships_revoke_assignment_execution
  AFTER UPDATE OF ROLE, status ON public.course_memberships
  FOR EACH ROW
  EXECUTE FUNCTION private.revoke_assignment_execution();

CREATE TRIGGER courses_advance_assignment_contracts
  AFTER UPDATE OF course_definition_release_id ON public.courses
  FOR EACH ROW
  EXECUTE FUNCTION private.advance_offering_assignment_contracts();

COMMENT ON FUNCTION "public"."get_my_course_progress"(text) IS 'Return current offering totals, repricing stable completed subparts using published points without rewriting award history.';

COMMENT ON TABLE "private"."assignments" IS 'Stable offering assignment identities with current release/version pointers; evidence is independently pinned.';

REVOKE ALL ON FUNCTION "private"."advance_offering_assignment_contracts"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."lock_assignment_execution"(uuid, uuid, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."refresh_assignment_generation_locks"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."revoke_assignment_execution"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_release_publication"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_subpart_publication"() FROM PUBLIC;
