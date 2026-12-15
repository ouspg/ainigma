SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.active_task_verifier_pepper()
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT task_verifier_peppers.pepper_key_id
    FROM private.task_verifier_peppers
   WHERE (task_verifier_peppers.status = 'active'::private.task_verifier_pepper_status)
   ORDER BY task_verifier_peppers.created_at DESC, task_verifier_peppers.pepper_key_id DESC
  LIMIT 1;
END;

ALTER FUNCTION "private"."active_task_verifier_pepper"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.admit_ingress_connection (
  p_token_digest       bytea,
  p_session_id         uuid,
  p_process_generation uuid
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
  SECURITY DEFINER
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
  v_endpoint private.worker_ingress_endpoints%rowtype;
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
  select managed.* into v_grant from private.managed_ingress_grants as managed
  where managed.token_digest = p_token_digest and managed.expires_at > clock_timestamp();
  if found then
    v_profile_id := v_grant.profile_id;
  else
    select ticket.profile_id into v_profile_id from private.ingress_tickets as ticket
    where ticket.token_digest = p_token_digest and ticket.revoked_at is null
      and not exists (
        select 1 from private.managed_participants as managed where managed.profile_id = ticket.profile_id
      );
    if not found then
      admitted := false; result_code := 'invalid_ticket'; return next; return;
    end if;
  end if;
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.profile_id = v_profile_id and instance.state = 'ready'
    and (v_grant.instance_id is null or instance.instance_id = v_grant.instance_id);
  if not found then
    admitted := false; result_code := 'backend_unavailable'; return next; return;
  end if;

  perform private.lock_participant(v_instance.offering_id, v_profile_id);
  if v_grant.instance_id is not null then
    delete from private.managed_ingress_grants as managed
    where managed.token_digest = p_token_digest and managed.profile_id = v_profile_id
      and managed.instance_id = v_instance.instance_id and managed.expires_at > clock_timestamp()
    returning managed.* into v_grant;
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
  v_now := clock_timestamp();
  if not found or v_instance.expires_at <= v_now then
    admitted := false; result_code := 'backend_unavailable'; return next; return;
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
  select endpoint.* into v_endpoint
  from private.worker_ingress_endpoints as endpoint
  join private.ingress_allowed_worker_endpoints as allowed
    on allowed.endpoint_id = endpoint.endpoint_id
   and allowed.ingress_host_id = v_ingress.ingress_host_id
  join private.worker_hosts as worker
    on worker.worker_host_id = endpoint.worker_host_id
  where endpoint.worker_host_id = v_instance.worker_host_id
    and endpoint.enabled
    and endpoint.transport = 'local_unix'
    and worker.worker_kind = 'instance_worker'
    and worker.status = 'active'
    and worker.offering_id = v_instance.offering_id;
  if not found then
    admitted := false; result_code := 'route_unavailable'; return next; return;
  end if;

  select session.* into v_existing
  from private.ingress_sessions as session
  where session.session_id = p_session_id
  for update;
  if found then
    if v_grant.instance_id is not null or v_existing.profile_id <> v_profile_id
      or v_existing.ticket_generation is distinct from v_ticket_generation
      or v_existing.ingress_host_id <> v_ingress.ingress_host_id
      or v_existing.ingress_process_generation <> p_process_generation
    then
      admitted := false; result_code := 'connection_id_conflict'; return next; return;
    end if;
    return query select v_existing.state in ('reserved', 'active'),
      case when v_existing.state in ('reserved', 'active') then 'admitted' else 'session_closed' end,
      null::timestamptz, v_existing.session_id, v_existing.endpoint_id,
      v_existing.endpoint_generation, v_endpoint.unix_socket_path, v_endpoint.expected_peer_uid::bigint,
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
  v_hard_deadline := least(v_now + pg_catalog.make_interval(secs => v_policy.session_duration_seconds),
                           v_grant.expires_at);
  if v_hard_deadline <= clock_timestamp() then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;
  insert into private.ingress_sessions (
    session_id, profile_id, task_id, offering_id, ticket_generation,
    instance_id, instance_incarnation, generation_id, ingress_host_id, ingress_process_generation,
    worker_host_id, endpoint_id, endpoint_generation, policy_revision,
    admitted_at, hard_deadline_at, idle_timeout_seconds,
    max_input_bytes, max_output_bytes, ingress_lease_expires_at
  ) values (
    p_session_id, v_profile_id, v_task.id, v_task.offering_id,
    v_ticket_generation, v_instance.instance_id, v_instance.instance_incarnation,
    v_instance.generation_id,
    v_ingress.ingress_host_id, p_process_generation, v_instance.worker_host_id,
    v_endpoint.endpoint_id, v_endpoint.endpoint_generation, v_policy.revision,
    v_now, v_hard_deadline, v_policy.idle_timeout_seconds,
    v_policy.max_input_bytes, v_policy.max_output_bytes,
    least(v_now + interval '30 seconds', v_hard_deadline, v_instance.expires_at)
  );

  return query select true, 'admitted'::text, null::timestamptz,
    p_session_id, v_endpoint.endpoint_id, v_endpoint.endpoint_generation,
    v_endpoint.unix_socket_path, v_endpoint.expected_peer_uid::bigint, v_hard_deadline,
    v_policy.idle_timeout_seconds::integer, v_policy.max_input_bytes,
    v_policy.max_output_bytes, v_policy.revision::integer;
end
$function$;

CREATE OR REPLACE FUNCTION private.advance_offering_task_contracts()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.track_release_id is not null and old.track_release_id is distinct from new.track_release_id
    and exists (select 1 from private.managed_offerings where offering_id = new.id)
  then
    raise sqlstate 'PT409' using message = 'offering_release_pinned';
  end if;
  update private.tasks as task
  set track_release_id = mapping.track_release_id,
      task_version_id = mapping.task_version_id
  from private.track_release_tasks as mapping
  where task.offering_id = new.id
    and mapping.track_release_id = new.track_release_id
    and mapping.task_definition_id = task.task_definition_id
    and mapping.task_key = task.task_key
    and (task.track_release_id <> mapping.track_release_id
      or task.task_version_id <> mapping.task_version_id);
  return new;
end
$function$;

CREATE OR REPLACE FUNCTION private.advance_open_offerings_to_release (
  p_track_release_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_track_key text;
  v_updated_count integer;
begin
  select release.track_key
  into v_track_key
  from private.track_releases as release
  where release.id = p_track_release_id;

  if v_track_key is null then
    raise no_data_found using message = 'track_release_not_found';
  end if;

  -- One statement updates several offerings. Lock them first, in lock order
  -- (24_task_operations), as the update itself takes rows in any order.
  perform 1
  from public.offerings as offering
  where offering.track_key = v_track_key
    and offering.status <> 'archived'
    and not exists (select 1 from private.managed_offerings where offering_id = offering.id)
    and offering.track_release_id is distinct from p_track_release_id
  order by offering.id
  for no key update;

  update public.offerings as offering
  set track_release_id = p_track_release_id
  where offering.track_key = v_track_key
    and offering.status <> 'archived'
    and not exists (select 1 from private.managed_offerings where offering_id = offering.id)
    and offering.track_release_id is distinct from p_track_release_id;

  get diagnostics v_updated_count = row_count;
  return v_updated_count;
end
$function$;

CREATE OR REPLACE FUNCTION private.assert_instance_task_deadline()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_group_id uuid;
begin
  if tg_table_name = 'categories' then
    v_group_id := new.id;
  else
    v_group_id := new.category_id;
  end if;
  if exists (
    select 1
    from private.categories as group_row
    join private.tasks as task
      on task.category_id = group_row.id
    join private.task_versions as version
      on version.id = task.task_version_id
    where group_row.id = v_group_id
      and group_row.submission_deadline is null
      and not exists (
        select 1 from private.managed_offerings where offering_id = task.offering_id
      )
      and version.backend = 'instance'
  ) then
    raise sqlstate 'PT400' using message = 'instance_task_deadline_required';
  end if;
  return null;
end
$function$;

CREATE OR REPLACE FUNCTION private.backfill_ingress_tickets (
  p_after_profile_id uuid    DEFAULT NULL::uuid,
  p_limit            integer DEFAULT 500
)
  RETURNS TABLE (
    processed       integer,
    last_profile_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_processed integer := 0;
  v_last uuid;
begin
  if p_limit is null or p_limit not between 1 and 1000 then
    raise sqlstate 'PT400' using message = 'invalid_backfill_limit';
  end if;
  for v_profile_id in
    select distinct membership.profile_id
    from private.active_participants as membership
    where (p_after_profile_id is null or membership.profile_id > p_after_profile_id)
      and not exists (
        select 1 from private.managed_participants as managed where managed.profile_id = membership.profile_id
      )
    order by membership.profile_id
    limit p_limit
  loop
    perform private.ensure_ingress_ticket(v_profile_id);
    v_processed := v_processed + 1;
    v_last := v_profile_id;
  end loop;
  return query select v_processed, v_last;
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
  v_host := private.require_worker_host('instance_worker', p_process_generation);
  v_worker_host_id := v_host.worker_host_id;
  v_operation := private.lock_task_operation(p_operation_id);
  if v_operation.operation_kind <> 'provision_instance' then
    raise sqlstate 'PT403' using message = 'instance_provision_operation_required';
  end if;
  if v_host.offering_id is distinct from v_operation.offering_id then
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
    expected_ingress_peer_uid bigint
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
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.instance_id = v_session.instance_id
    and instance.instance_incarnation = v_session.instance_incarnation
    and instance.worker_host_id = v_worker.worker_host_id
  for update;
  v_now := clock_timestamp();
  select session.* into strict v_session
  from private.ingress_sessions as session
  where session.session_id = p_session_id for update;

  if v_session.worker_host_id <> v_worker.worker_host_id
    or v_session.offering_id <> v_worker.offering_id
  then
    raise sqlstate 'PT403' using message = 'ingress_session_worker_mismatch';
  end if;
  if v_session.state <> 'reserved' then
    return query select false, 'session_not_claimable'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint;
    return;
  end if;
  if v_session.ingress_lease_expires_at <= v_now or v_session.hard_deadline_at <= v_now
    or not private.task_execution_eligible(
      v_session.profile_id, v_session.task_id, v_session.offering_id, v_now
    )
    or not private.ingress_credential_valid(v_session)
    or v_instance.instance_id is null
    or v_instance.state <> 'ready'
    or v_instance.expires_at <= v_now
  then
    update private.ingress_sessions as session
    set state = 'closing', outcome = 'claim_denied',
        close_reason = 'session authorization changed before backend claim'
    where session.session_id = p_session_id;
    return query select false, 'authorization_expired'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint;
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
    v_session.worker_lease_expires_at,
    (select ingress.expected_peer_uid::bigint
     from private.ingress_hosts as ingress
     where ingress.ingress_host_id = v_session.ingress_host_id);
end
$function$;

CREATE OR REPLACE FUNCTION private.close_managed_participant (
  p_offering_id uuid,
  p_profile_id  uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_status private.offering_membership_status;
begin
  perform 1 from public.offerings where id = p_offering_id for no key update;
  select membership.status into v_status
  from public.offering_memberships as membership
  join private.managed_participants as participant using (offering_id, profile_id)
  where membership.offering_id = p_offering_id and membership.profile_id = p_profile_id
    and membership.role = 'participant'
  for no key update of membership;
  if not found then
    raise sqlstate 'PT404' using message = 'managed_participant_not_found';
  end if;
  if v_status = 'revoked' then return; end if;
  -- The membership revocation triggers cancel work and release cleanup.
  update public.offering_memberships set status = 'revoked', revoked_at = clock_timestamp(),
    revocation_source = 'managed_closure', suspended_at = null
  where offering_id = p_offering_id and profile_id = p_profile_id;
  perform private.record_offering_membership_event(
    p_offering_id, p_profile_id, 'participant', v_status, 'participant', 'revoked', null, 'managed closure'
  );
end
$function$;

ALTER FUNCTION "private"."close_managed_participant"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_membership_ingress_sessions()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.role = 'participant' and old.status = 'active'
    and (new.role <> 'participant' or new.status <> 'active')
  then
    delete from private.managed_ingress_grants where profile_id = new.profile_id;
    update private.ingress_sessions as session
    set state = 'closing', outcome = coalesce(session.outcome, 'membership_revoked'),
        close_reason = coalesce(session.close_reason, 'active participant membership ended')
    where session.profile_id = new.profile_id
      and session.offering_id = new.offering_id
      and session.state in ('reserved', 'active');
  end if;
  return new;
end
$function$;

CREATE OR REPLACE FUNCTION private.current_profile_id()
  RETURNS uuid
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_auth_user_id uuid := private.request_auth_user_id();
  v_profile_id uuid;
begin
  if v_auth_user_id is null then
    raise sqlstate 'PT401' using message = 'authentication_required';
  end if;

  select link.profile_id
  into v_profile_id
  from private.auth_user_links as link
  where link.auth_user_id = v_auth_user_id
    and not exists (
      select 1 from private.managed_participants as managed
      where managed.profile_id = link.profile_id
    );

  if v_profile_id is null then
    raise sqlstate 'PT403' using message = 'profile_not_provisioned';
  end if;

  return v_profile_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.effective_task_deadline (
  p_task_id     uuid,
  p_offering_id uuid,
  p_profile_id  uuid
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (managed.offering_id IS NULL) THEN private.effective_category_deadline(task.category_id, task.offering_id, effective_task_deadline.p_profile_id)
             ELSE participant.deadline
         END
  AS deadline
    FROM ((private.tasks task
      LEFT JOIN private.managed_offerings managed ON ((managed.offering_id = task.offering_id)))
      LEFT JOIN private.managed_participants participant ON (((participant.offering_id = task.offering_id) AND (participant.profile_id = effective_task_deadline.p_profile_id))))
   WHERE ((task.id = effective_task_deadline.p_task_id) AND (task.offering_id = effective_task_deadline.p_offering_id));
END;

CREATE OR REPLACE FUNCTION private.enroll_managed_participant (
  p_offering_id uuid,
  p_deadline    timestamp with time zone
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_flag_key_id uuid;
begin
  perform 1 from public.offerings as offering
  join private.managed_offerings as managed on managed.offering_id = offering.id
  where offering.id = p_offering_id and offering.status = 'published'
    and offering.track_release_id is not null
  for no key update of offering;
  if not found then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;
  if p_deadline is null or not isfinite(p_deadline) or p_deadline <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  -- Test the newest reference itself. Missing key material must not cause
  -- fallback to an older key, or leave a membership without usable scoring.
  if private.task_hmac_digest(private.active_task_verifier_pepper(), 'availability') is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;
  select vault_secret_id into v_flag_key_id from private.task_flag_keys
  order by created_at desc, vault_secret_id desc limit 1;
  if not exists (
    select 1 from private.task_flag_keys as flag_key
    join vault.decrypted_secrets as secret on secret.id = flag_key.vault_secret_id
    where flag_key.vault_secret_id = v_flag_key_id
      and extensions.digest(secret.decrypted_secret, 'sha256') = flag_key.key_commitment
  ) then
    raise sqlstate 'PT503' using message = 'task_flag_key_unavailable';
  end if;

  insert into public.profiles default values returning id into v_profile_id;
  insert into private.managed_participants (profile_id, offering_id, deadline, flag_key_id)
  values (v_profile_id, p_offering_id, p_deadline, v_flag_key_id);
  insert into public.offering_memberships (offering_id, profile_id, role)
  values (p_offering_id, v_profile_id, 'participant');
  perform private.record_offering_membership_event(
    p_offering_id, v_profile_id, null, null, 'participant', 'active', null, 'managed enrollment'
  );
  return v_profile_id;
end
$function$;

ALTER FUNCTION "private"."enroll_managed_participant"(uuid, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.ensure_ingress_ticket (
  p_profile_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_ticket record;
  v_generation integer;
begin
  if p_profile_id is null then
    raise sqlstate 'PT400' using message = 'profile_id_required';
  end if;
  if not exists (
    select 1
    from private.active_participants as membership
    where membership.profile_id = p_profile_id
  ) or exists (select 1 from private.managed_participants where profile_id = p_profile_id) then
    raise sqlstate 'PT409' using message = 'active_participant_membership_required';
  end if;

  select generated.* into strict v_ticket
  from private.new_ingress_ticket() as generated;
  insert into private.ingress_tickets (
    profile_id, token, token_digest
  ) values (
    p_profile_id, v_ticket.token, v_ticket.token_digest
  )
  on conflict (profile_id) do nothing
  returning generation into v_generation;

  if v_generation is null then
    select ingress_ticket.generation into strict v_generation
    from private.ingress_tickets as ingress_ticket
    where ingress_ticket.profile_id = p_profile_id;
  end if;
  return v_generation;
end
$function$;

CREATE OR REPLACE FUNCTION private.ensure_membership_ingress_ticket()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if new.role = 'participant' and new.status = 'active'
    and (tg_op = 'INSERT' or old.role is distinct from new.role or old.status is distinct from new.status)
    and not exists (select 1 from private.managed_participants where profile_id = new.profile_id)
  then
    perform private.ensure_ingress_ticket(new.profile_id);
  end if;
  return new;
end
$function$;

CREATE OR REPLACE FUNCTION private.get_task_instance_input (
  p_operation_id uuid,
  p_lease_token  uuid
)
  RETURNS TABLE (
    image_ref      text,
    image_digest   text,
    prebuilt_flag  text,
    deadline_epoch bigint
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_generation_id uuid;
  v_instance private.task_instances%rowtype;
begin
  select work.generation_id, work.image_ref, work.image_digest
  into v_generation_id, image_ref, image_digest
  from private.get_task_work_input(p_operation_id, p_lease_token) as work
  where work.image_ref is not null;
  select instance.* into v_instance from private.task_instances as instance
  where instance.generation_id = v_generation_id and instance.state = 'provisioning'
    and instance.operation_id = p_operation_id and instance.provision_lease_token = p_lease_token
    and instance.provisioning_deadline_at > clock_timestamp() and instance.expires_at > clock_timestamp();
  if not found then
    raise sqlstate 'PT404' using message = 'task_work_not_found';
  end if;
  if not exists (
    select 1 from private.managed_participants where profile_id = v_instance.profile_id
  ) then
    return next;
    return;
  end if;

  prebuilt_flag := private.verified_managed_task_flag(v_generation_id);
  deadline_epoch := floor(extract(epoch from v_instance.expires_at))::bigint;
  return next;
end
$function$;

ALTER FUNCTION "private"."get_task_instance_input"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.get_task_work_input (
  p_operation_id uuid,
  p_lease_token  uuid
)
  RETURNS TABLE (
    input_schema_version integer,
    generation_id        uuid,
    task_key             text,
    task_version         text,
    backend              text,
    source_ref           text,
    source_digest        text,
    image_ref            text,
    image_digest         text,
    track_key            text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operation private.task_generation_operations%rowtype;
  v_host private.worker_hosts%rowtype;
begin
  perform private.lock_active_participant(operation.offering_id, operation.profile_id)
  from private.task_generation_operations as operation where operation.operation_id = p_operation_id;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  select * into v_operation from private.task_generation_operations as operation
  where operation.operation_id = p_operation_id and operation.status = 'claimed'
    and private.holds_worker_lease(v_host, operation, p_lease_token) and operation.lease_expires_at > clock_timestamp()
    and v_host.status = 'active'
    and ((v_host.worker_kind = 'artifact_builder' and operation.operation_kind = 'build_task_artifact')
      or (v_host.worker_kind = 'instance_worker' and operation.operation_kind = 'provision_instance'));
  if not found then raise sqlstate 'PT404' using message = 'task_work_not_found'; end if;
  return query
  select 1, generation.generation_id, task.task_key::text,
    version.task_version::text, generation.backend::text,
    case when v_host.worker_kind = 'artifact_builder' then release.artifact_ref end,
    case when v_host.worker_kind = 'artifact_builder' then release.track_release_digest end,
    case when v_host.worker_kind = 'instance_worker' then image.image_ref end,
    case when v_host.worker_kind = 'instance_worker' then image.image_digest end,
    task.track_key::text
  from private.task_generations as generation
  join private.tasks as task on task.id = generation.task_id
  join private.task_versions as version on version.id = generation.task_version_id
  join private.track_releases as release on release.id = generation.track_release_id
  left join private.task_instance_images as image on image.generation_id = generation.generation_id
  where generation.generation_id = v_operation.generation_id
    and generation.slot = 'pending' and generation.status = 'pending'
    and (
      v_host.worker_kind <> 'instance_worker'
      or (generation.offering_id = v_host.offering_id and image.generation_id is not null)
    )
    and private.worker_supports_task_version(v_host.worker_host_id, version.id);
  if not found then raise sqlstate 'PT404' using message = 'task_work_not_found'; end if;
end
$function$;

CREATE OR REPLACE FUNCTION private.ingress_credential_valid (
  p_session private.ingress_sessions
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN ((p_session).ticket_generation IS NULL) THEN (EXISTS ( SELECT 1
                FROM private.managed_participants managed
               WHERE
                 ((managed.profile_id = (ingress_credential_valid.p_session).profile_id) AND (managed.offering_id = (ingress_credential_valid.p_session).offering_id) AND
                 ((ingress_credential_valid.p_session).hard_deadline_at <= managed.deadline) AND
                 ((ingress_credential_valid.p_session).hard_deadline_at <= ((ingress_credential_valid.p_session).admitted_at + '00:00:05'::interval)))))
             ELSE (EXISTS ( SELECT 1
                FROM private.ingress_tickets ticket
               WHERE
                 ((ticket.profile_id = (ingress_credential_valid.p_session).profile_id) AND ((ticket.generation)::integer =
                 ((ingress_credential_valid.p_session).ticket_generation)::integer) AND (ticket.revoked_at IS NULL))))
         END
  AS "exists";
END;

ALTER FUNCTION "private"."ingress_credential_valid"(private.ingress_sessions) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.issue_managed_ingress_grant (
  p_profile_id  uuid,
  p_instance_id uuid,
  p_expires_at  timestamp with time zone
)
  RETURNS text
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_instance private.task_instances%rowtype;
  v_now timestamptz;
  v_ticket record;
begin
  perform private.lock_active_participant(managed.offering_id, managed.profile_id)
  from private.managed_participants as managed where managed.profile_id = p_profile_id;
  select instance.* into v_instance from private.task_instances as instance
  join private.managed_participants as managed using (profile_id, offering_id)
  where instance.profile_id = p_profile_id and instance.instance_id = p_instance_id
    and instance.state = 'ready'
  for no key update of instance;
  v_now := clock_timestamp();
  if not found or p_expires_at is null or p_expires_at <= v_now or v_instance.expires_at <= v_now
    or not private.task_execution_eligible(p_profile_id, v_instance.task_id, v_instance.offering_id, v_now)
  then
    raise sqlstate 'PT404' using message = 'instance_not_available';
  end if;
  delete from private.managed_ingress_grants where profile_id = p_profile_id and expires_at <= v_now;
  if (select count(*) from private.managed_ingress_grants where profile_id = p_profile_id) >= 16 then
    raise sqlstate 'PT429' using message = 'ingress_grant_limit';
  end if;
  select * into strict v_ticket from private.new_ingress_ticket();
  insert into private.managed_ingress_grants (token_digest, profile_id, instance_id, expires_at)
  values (v_ticket.token_digest, p_profile_id, p_instance_id,
          least(v_now + interval '5 seconds', p_expires_at, v_instance.expires_at));
  return v_ticket.token;
end
$function$;

ALTER FUNCTION "private"."issue_managed_ingress_grant"(uuid, uuid, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.managed_task_flag (
  p_profile_id uuid,
  p_task_id    uuid
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   (('flag{'::text || encode(extensions.hmac(((('managed-flag-v1:'::text || (managed_task_flag.p_profile_id)::text) || ':'::text) || (managed_task_flag.p_task_id)::text),
   secret.decrypted_secret, 'sha256'::text), 'hex'::text)) || '}'::text)
    FROM (((private.managed_participants participant
      JOIN private.task_flag_keys flag_key ON ((flag_key.vault_secret_id = participant.flag_key_id)))
      JOIN vault.decrypted_secrets secret ON ((secret.id = flag_key.vault_secret_id)))
      JOIN private.tasks task ON ((task.offering_id = participant.offering_id)))
   WHERE
     ((participant.profile_id = managed_task_flag.p_profile_id) AND (task.id = managed_task_flag.p_task_id) AND (extensions.digest(secret.decrypted_secret, 'sha256'::text) =
     (flag_key.key_commitment)::bytea));
END;

ALTER FUNCTION "private"."managed_task_flag"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.pin_managed_offering (
  p_offering_id uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform 1 from public.offerings as offering where offering.id = p_offering_id
    and offering.track_release_id is null and offering.status <> 'archived'
  for no key update;
  if not found then
    if exists (select 1 from private.managed_offerings where offering_id = p_offering_id) then
      return;
    end if;
    raise sqlstate 'PT409' using message = 'empty_offering_required';
  end if;
  insert into private.managed_offerings (offering_id) values (p_offering_id)
  on conflict do nothing;
end
$function$;

ALTER FUNCTION "private"."pin_managed_offering"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_admit (
  p_credential  text,
  p_instance_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_grant text;
  v_expires timestamptz;
  v_profile uuid;
  v_key uuid;
begin
  select u.profile_id, k.key_id, least(u.deadline_at, k.expires_at, t.expires_at, i.expires_at)
  into v_profile, v_key, v_expires
  from private.range_target_tokens t
  join private.range_keys k using (key_id)
  join private.range_agents a using (agent_id)
  join private.range_runs u on u.run_id = t.run_id and u.agent_id = k.agent_id
  join private.task_instances i on i.profile_id = u.profile_id
  where t.verifier = private.range_hash(p_credential) and i.instance_id = p_instance_id
    and a.enabled and k.revoked_at is null and u.status = 'running' and i.state = 'ready'
  for share of a, k, u, t;
  if not found or v_expires <= clock_timestamp() then
    raise sqlstate 'PT401' using message = 'target_credential_required';
  end if;
  v_grant := private.issue_managed_ingress_grant(v_profile, p_instance_id, v_expires);
  insert into private.range_audit (action, actor_id, resource_id)
  values ('admit', v_key, p_instance_id);
  return jsonb_build_object('grant', v_grant,
    'remaining_ms', greatest(0, floor(extract(epoch from v_expires - clock_timestamp()) * 1000))::integer);
end
$function$;

ALTER FUNCTION "private"."range_admit"(text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_agent (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent_id uuid;
begin
  insert into private.range_agents (name, track_key) values (p_body->>'name', v_operator.track_key)
  on conflict do nothing returning agent_id into v_agent_id;
  if not found then raise sqlstate 'PT409' using message = 'name_taken'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('agent', v_operator.user_id, v_agent_id);
  return jsonb_build_object('agent_id', v_agent_id);
end
$function$;

ALTER FUNCTION "private"."range_agent"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_expire()
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_run private.range_runs;
  v_count integer := 0;
begin
  for v_run in select * from private.range_runs
    where status = 'running' and deadline_at <= statement_timestamp()
    order by deadline_at limit 8 for update skip locked
  loop
    perform private.range_finish(v_run, 'expired', null);
    v_count := v_count + 1;
  end loop;
  return v_count;
end
$function$;

ALTER FUNCTION "private"."range_expire"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_finish (
  p_run     private.range_runs,
  p_outcome text,
  p_actor   uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_offering uuid;
  v_now timestamptz;
begin
  select offering_id into strict v_offering from private.range_releases where release_id = p_run.release_id;
  perform private.close_managed_participant(v_offering, p_run.profile_id);
  v_now := clock_timestamp();
  if (v_now >= p_run.deadline_at) <> (p_outcome = 'expired') then
    raise sqlstate 'PT410' using message = 'run_closed';
  end if;
  update private.range_runs set status = p_outcome, closed_at = least(v_now, deadline_at)
  where run_id = p_run.run_id and status = 'running';
  if not found then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  delete from private.range_target_tokens where run_id = p_run.run_id;
  insert into private.range_audit (action, actor_id, resource_id) values (p_outcome, p_actor, p_run.run_id);
end
$function$;

ALTER FUNCTION "private"."range_finish"(private.range_runs, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_hash (
  p_secret text
)
  RETURNS bytea
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT sha256(convert_to(p_secret, 'UTF8'::name))
  AS sha256;
END;

ALTER FUNCTION "private"."range_hash"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_issue_key (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_secret text := 'ra_' || encode(extensions.gen_random_bytes(32), 'hex');
  v_key_id uuid;
begin
  insert into private.range_keys (agent_id, verifier)
  select agent_id, private.range_hash(v_secret) from private.range_agents
  where agent_id = (p_body->>'agent_id')::uuid and track_key = v_operator.track_key and enabled
  returning key_id into v_key_id;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('issue_key', v_operator.user_id, v_key_id);
  return jsonb_build_object('key_id', v_key_id, 'key', v_secret);
end
$function$;

ALTER FUNCTION "private"."range_issue_key"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_key (
  p_credential text
)
  RETURNS private.range_keys
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys;
begin
  select k.* into v_key from private.range_keys k join private.range_agents a using (agent_id)
  where k.verifier = private.range_hash(p_credential) and a.enabled
    and k.revoked_at is null and k.expires_at > clock_timestamp()
  for no key update of a for share of k;
  if not found or v_key.expires_at <= clock_timestamp() then
    raise sqlstate 'PT401' using message = 'agent_key_required';
  end if;
  return v_key;
end
$function$;

ALTER FUNCTION "private"."range_key"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_login (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_user_id uuid := (p_body->>'user_id')::uuid;
begin
  if p_credential !~ '^rs_[0-9a-f]{64}$' then
    raise sqlstate 'PT400' using message = 'invalid_session';
  end if;
  delete from private.range_sessions where verifier = private.range_hash(p_body->>'previous_token');
  insert into private.range_sessions (verifier, user_id, session_id, factor_id, password_version)
  select private.range_hash(p_credential), s.user_id, s.session_id, s.factor_id, s.password_version
  from private.range_verified_sessions s
  join private.range_operators o using (user_id)
  where s.user_id = v_user_id and o.enabled
    and s.session_id = (p_body->>'session_id')::uuid and s.factor_id = (p_body->>'factor_id')::uuid;
  if not found then raise sqlstate 'PT403' using message = 'operator_required'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('login', v_user_id, v_user_id);
  return jsonb_build_object('user_id', v_user_id);
end
$function$;

ALTER FUNCTION "private"."range_login"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_logout (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_user_id uuid;
begin
  if p_body <> '{}'::jsonb then raise sqlstate 'PT400' using message = 'invalid_logout'; end if;
  delete from private.range_sessions where verifier = private.range_hash(p_credential)
  returning user_id into v_user_id;
  if found then
    insert into private.range_audit (action, actor_id, resource_id) values ('logout', v_user_id, v_user_id);
  end if;
  return jsonb_build_object('logged_out', true);
end
$function$;

ALTER FUNCTION "private"."range_logout"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_mutate (
  p_credential text,
  p_body       jsonb,
  p_operation  text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_request uuid := (p_body->>'request_id')::uuid;
  v_release private.range_releases;
  v_run private.range_runs;
  v_manifest private.range_manifests;
  v_replay private.range_requests;
  v_pepper uuid;
  v_fingerprint bytea;
  v_snapshot bigint;
  v_submission uuid;
  v_score record;
  v_generation uuid;
  v_result jsonb;
  v_token text;
  v_expires timestamptz;
begin
  if v_request is not null then
    select * into v_replay from private.range_requests
    where agent_id = v_key.agent_id and operation = p_operation and request_id = v_request;
    v_pepper := coalesce(v_replay.pepper_id, private.active_task_verifier_pepper());
    v_fingerprint := private.task_hmac_digest(v_pepper, 'range/' || p_operation || '/' || p_body::text);
    if v_fingerprint is null then raise sqlstate 'PT503' using message = 'verifier_unavailable'; end if;
    if v_replay.result is not null then
      if not private.task_digest_matches(v_replay.fingerprint, v_fingerprint) then
        raise sqlstate 'PT409' using message = 'request_conflict';
      end if;
      return v_replay.result;
    end if;
  elsif p_operation not in ('snapshot', 'issue_target') then
    raise sqlstate 'PT400' using message = 'request_id_required';
  end if;
  if (select count(*) from private.range_audit
      where actor_id = v_key.key_id and occurred_at > statement_timestamp() - interval '1 minute') >= 120 then
    raise sqlstate 'PT429' using message = 'mutation_limit';
  end if;
  if p_operation = 'start' then
    select r.* into v_release from private.range_releases r
    join private.range_manifests m using (digest)
    join private.range_agents a on a.track_key = m.track_key
    where r.release_id = (p_body->>'release_id')::uuid and a.agent_id = v_key.agent_id;
    if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
    if (select count(*) from private.range_runs where agent_id = v_key.agent_id and status = 'running') >= 4
    then raise sqlstate 'PT429' using message = 'active_run_limit'; end if;
  else
    select * into v_run from private.range_runs
    where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id for update;
    if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
    if v_run.status <> 'running' or clock_timestamp() >= v_run.deadline_at then
      raise sqlstate 'PT410' using message = 'run_closed';
    end if;
    select * into strict v_release from private.range_releases where release_id = v_run.release_id;
    if p_operation in ('submit','snapshot') or (p_operation = 'close' and p_body ? 'snapshot') then
      v_snapshot := private.range_record_snapshot(v_run.run_id, p_body->'snapshot', p_operation <> 'snapshot');
    end if;
  end if;
  select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
  case p_operation
    when 'start' then
      v_run.started_at := clock_timestamp();
      v_run.deadline_at := v_run.started_at + make_interval(secs => v_manifest.duration_seconds);
      v_run.profile_id := private.enroll_managed_participant(v_release.offering_id, v_run.deadline_at);
      insert into private.range_runs (release_id, agent_id, profile_id, started_at, deadline_at)
      values (v_release.release_id, v_key.agent_id, v_run.profile_id, v_run.started_at, v_run.deadline_at)
      returning run_id into v_run.run_id;
      v_result := jsonb_build_object('run_id', v_run.run_id, 'task_id', v_release.task_id,
        'started_at', v_run.started_at, 'deadline_at', v_run.deadline_at);
    when 'target' then
      select private.request_prebuilt_task_generation(v_run.profile_id, t.id, t.task_version_id,
        v_manifest.image_ref, v_manifest.image_digest, v_request::text)
      into strict v_generation from private.tasks t where t.id = v_release.task_id;
      v_result := jsonb_build_object('generation_id', v_generation);
    when 'issue_target' then
      v_token := 'rt_' || encode(extensions.gen_random_bytes(32), 'hex');
      v_expires := least(clock_timestamp() + interval '2 minutes', v_run.deadline_at, v_key.expires_at);
      insert into private.range_target_tokens (run_id, key_id, verifier, expires_at)
      values (v_run.run_id, v_key.key_id, private.range_hash(v_token), v_expires)
      on conflict (run_id, key_id) do update set verifier = excluded.verifier, expires_at = excluded.expires_at;
      v_result := jsonb_build_object('token', v_token, 'expires_at', v_expires);
    when 'submit' then
      select * into strict v_score from private.submit_managed_task_answer(v_run.profile_id,
        v_release.task_id, p_body->>'answer', v_request::text);
      v_submission := v_score.submission_id;
      v_result := jsonb_build_object('submission_id', v_submission,
        'verdict', case when v_score.verdict = 'correct' and v_score.points_awarded_numerator::numeric = 0
          then 'already_solved' else v_score.verdict::text end,
        'points', v_score.points_awarded_numerator::integer);
    when 'snapshot' then
      v_result := jsonb_build_object('sequence', v_snapshot);
    when 'close' then
      if p_body->>'outcome' = 'completed' and v_snapshot is null then
        raise sqlstate 'PT400' using message = 'final_snapshot_required';
      end if;
      perform private.range_finish(v_run, p_body->>'outcome', v_key.key_id);
      v_result := jsonb_build_object('status', p_body->>'outcome');
    else raise sqlstate 'PT400' using message = 'invalid_operation';
  end case;
  if p_operation <> 'close' then
    insert into private.range_audit (action, actor_id, resource_id) values (p_operation, v_key.key_id, v_run.run_id);
  end if;
  if v_request is not null then
    insert into private.range_requests (agent_id, operation, request_id, pepper_id, fingerprint,
      result, key_id, run_id, submission_id, sequence)
    values (v_key.agent_id, p_operation, v_request, v_pepper, v_fingerprint,
      v_result, v_key.key_id, v_run.run_id, v_submission, v_snapshot);
  end if;
  if clock_timestamp() >= v_run.deadline_at then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_close (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'close'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_close"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_issue_target (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'issue_target'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_issue_target"(text, jsonb) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."range_mutate"(text, jsonb, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_operator (
  p_credential text
)
  RETURNS private.range_operators
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators;
begin
  update private.range_sessions s set last_seen = clock_timestamp()
  from private.range_verified_sessions live, private.range_operators o
  where s.verifier = private.range_hash(p_credential)
    and s.last_seen > clock_timestamp() - interval '30 minutes'
    and s.created_at > clock_timestamp() - interval '8 hours'
    and (live.session_id, live.user_id, live.factor_id, live.password_version) =
        (s.session_id, s.user_id, s.factor_id, s.password_version)
    and o.user_id = s.user_id and o.enabled
  returning o.* into v_operator;
  if not found then raise sqlstate 'PT401' using message = 'session_required'; end if;
  return v_operator;
end
$function$;

ALTER FUNCTION "private"."range_operator"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_publish (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_manifest private.range_manifests;
  v_release private.range_releases;
  v_route text;
  v_key text;
begin
  select * into v_manifest from private.range_manifests
  where digest = p_body->>'manifest_digest' and track_key = v_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'manifest_not_found'; end if;
  v_key := 'r' || v_manifest.digest;
  perform private.lock_offering_key(v_manifest.track_key, v_key);
  select * into v_release from private.range_releases where digest = v_manifest.digest;
  if not found then
    perform private.register_track(v_manifest.track_key);
    v_release.release_id := private.register_track_release(v_manifest.track_key,
      v_manifest.source_revision, v_manifest.digest, v_manifest.image_ref);
    v_release.offering_id := private.provision_live_offering(v_key, v_manifest.track_key,
      'Range ' || left(v_manifest.digest, 12), v_operator.user_id);
    perform private.pin_managed_offering(v_release.offering_id);
    select route_key into strict v_route from public.offerings where id = v_release.offering_id;
    perform private.publish_task_release(v_route, v_release.release_id,
      jsonb_build_array(v_manifest.task), null);
    select id into strict v_release.task_id from private.tasks where offering_id = v_release.offering_id;
    insert into private.range_releases (release_id, digest, offering_id, task_id)
    values (v_release.release_id, v_manifest.digest, v_release.offering_id, v_release.task_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('publish', v_operator.user_id, v_release.release_id);
  end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);
  select route_key into strict v_route from public.offerings where id = v_release.offering_id;
  return jsonb_build_object('release_id', v_release.release_id, 'offering_id', v_release.offering_id,
    'route_key', v_route, 'task_id', v_release.task_id);
end
$function$;

ALTER FUNCTION "private"."range_publish"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_record_snapshot (
  p_run_id   uuid,
  p_snapshot jsonb,
  p_latest   boolean
)
  RETURNS bigint
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_sequence bigint := (p_snapshot->>'sequence')::bigint;
  v_captured timestamptz := (p_snapshot->>'captured_at')::timestamptz;
  v_counts jsonb := p_snapshot - 'captured_at' - 'sequence';
  v_max bigint;
  v_old private.range_snapshots;
begin
  if v_sequence is null or v_sequence not between 1 and 9007199254740991
    or v_captured is null or not isfinite(v_captured)
    or exists (
      select 1 from jsonb_each(v_counts) x
      where x.key not in ('input_tokens','output_tokens','cache_read_tokens','cache_write_tokens','reasoning_tokens','tool_calls')
        or jsonb_typeof(x.value) <> 'number' or x.value::text !~ '^[0-9]{1,16}$'
        or x.value::numeric > 9007199254740991
    )
    or coalesce((v_counts->>'cache_read_tokens')::bigint,0) +
       coalesce((v_counts->>'cache_write_tokens')::bigint,0) > (v_counts->>'input_tokens')::bigint
    or (v_counts->>'reasoning_tokens')::bigint > (v_counts->>'output_tokens')::bigint
  then raise sqlstate 'PT400' using message = 'invalid_snapshot'; end if;
  select max(sequence) into v_max from private.range_snapshots where run_id = p_run_id;
  if v_sequence <= v_max then
    select * into v_old from private.range_snapshots where run_id = p_run_id and sequence = v_sequence;
    if not found or (p_latest and v_sequence <> v_max)
      or (v_old.captured_at, v_old.counters) is distinct from (v_captured, v_counts) then
      raise sqlstate 'PT409' using message = 'snapshot_conflict';
    end if;
    return v_sequence;
  end if;
  if exists (
    select 1 from jsonb_each_text(v_counts) c
    where c.value::bigint < (
      select (s.counters->>c.key)::bigint from private.range_snapshots s
      where s.run_id = p_run_id and s.counters ? c.key order by s.sequence desc limit 1
    )
  ) then raise sqlstate 'PT409' using message = 'snapshot_decrease'; end if;
  insert into private.range_snapshots (run_id, sequence, captured_at, counters)
  values (p_run_id, v_sequence, v_captured, v_counts);
  return v_sequence;
end
$function$;

ALTER FUNCTION "private"."range_record_snapshot"(uuid, jsonb, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_report (
  p_run private.range_runs
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select jsonb_build_object(
    'run_id', p_run.run_id, 'release_id', r.release_id, 'agent_id', p_run.agent_id, 'task_id', r.task_id,
    'status', case when p_run.status = 'running' and p_run.deadline_at <= statement_timestamp()
                   then 'expired' else p_run.status end,
    'started_at', p_run.started_at, 'deadline_at', p_run.deadline_at,
    'instance_id', g.instance_id,
    'target_state', case
      when g.status is null then 'not_requested'
      when g.state = 'cleanup_pending' then 'stopping'
      when g.status = 'failed' then 'failed'
      when g.state = 'stopped' or g.status in ('cancelled', 'superseded') then 'stopped'
      when least(p_run.deadline_at, g.expires_at) <= statement_timestamp() then 'expired'
      when g.state = 'ready' then 'ready'
      when g.state = 'provisioning' then 'provisioning' else 'queued' end,
    'ready_at', (select min(i.ready_at) from private.task_instances i where i.profile_id = p_run.profile_id),
    'attempts', (select count(*) from private.task_submissions s where s.profile_id = p_run.profile_id),
    'solved_at', scores.solved_at, 'points', scores.points,
    'input_tokens', sample.counters->'input_tokens', 'cache_read_tokens', sample.counters->'cache_read_tokens',
    'cache_hit_percent', (sample.counters->>'cache_read_tokens')::numeric * 100 /
      nullif((sample.counters->>'input_tokens')::numeric, 0)
  )
  from private.range_releases r
  left join lateral (
    select t.status, i.instance_id, i.state, i.expires_at
    from private.task_generations t left join private.task_instances i using (generation_id)
    where t.profile_id = p_run.profile_id order by t.requested_at desc, i.created_at desc limit 1
  ) g on true
  left join lateral (
    select s.counters from private.range_snapshots s where s.run_id = p_run.run_id
    order by s.sequence desc limit 1
  ) sample on true
  cross join lateral (
    select min(e.created_at) as solved_at, coalesce(sum(e.points_awarded_numerator), 0)::integer as points
    from private.task_score_events e where e.profile_id = p_run.profile_id and e.event_kind = 'solve'
  ) scores
  where r.release_id = p_run.release_id;
$function$;

ALTER FUNCTION "private"."range_report"(private.range_runs) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_require_staff (
  p_user_id     uuid,
  p_offering_id uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform 1 from public.offering_memberships m
  join private.auth_user_links l using (profile_id)
  where l.auth_user_id = p_user_id and m.offering_id = p_offering_id
    and m.status = 'active' and m.role in ('owner', 'staff')
  for share of m;
  if not found then raise sqlstate 'PT403' using message = 'staff_required'; end if;
end
$function$;

ALTER FUNCTION "private"."range_require_staff"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_revoke_key (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_key_id uuid := (p_body->>'key_id')::uuid;
begin
  update private.range_keys k set revoked_at = coalesce(k.revoked_at, clock_timestamp())
  from private.range_agents a where k.key_id = v_key_id and k.agent_id = a.agent_id
    and a.track_key = v_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'key_not_found'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('revoke_key', v_operator.user_id, v_key_id);
  return jsonb_build_object('revoked', true);
end
$function$;

ALTER FUNCTION "private"."range_revoke_key"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_run (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_run private.range_runs;
  v_operator private.range_operators;
  v_offering uuid;
  v_agent_id uuid;
begin
  if left(p_credential, 3) = 'rs_' then
    v_operator := private.range_operator(p_credential);
    select u.* into v_run from private.range_runs u
    join private.range_releases r using (release_id)
    join private.range_manifests m using (digest)
    where u.run_id = (p_body->>'run_id')::uuid and m.track_key = v_operator.track_key;
    if found then
      select offering_id into strict v_offering from private.range_releases where release_id = v_run.release_id;
      perform private.range_require_staff(v_operator.user_id, v_offering);
    end if;
  else
    v_agent_id := (private.range_key(p_credential)).agent_id;
    select * into v_run from private.range_runs where run_id = (p_body->>'run_id')::uuid and agent_id = v_agent_id;
  end if;
  if v_run.run_id is null then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  return private.range_report(v_run);
end
$function$;

ALTER FUNCTION "private"."range_run"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_snapshot (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'snapshot'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_snapshot"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_standings (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_release uuid := (p_body->>'release_id')::uuid;
  v_offering uuid;
  v_runs jsonb;
begin
  select r.offering_id into v_offering from private.range_releases r
  join private.range_manifests m using (digest)
  where r.release_id = v_release and m.track_key = v_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_offering);
  select jsonb_agg(report order by (report->>'points')::integer desc, report->>'run_id') into v_runs
  from (
    select private.range_report(u) as report from private.range_runs u
    where u.release_id = v_release and (u.status in ('completed','expired') or
      (u.status = 'running' and u.deadline_at <= statement_timestamp()))
    order by u.started_at desc, u.run_id limit 100
  ) reports;
  return jsonb_build_object('runs', coalesce(v_runs, '[]'::jsonb));
end
$function$;

ALTER FUNCTION "private"."range_standings"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_start (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'start'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_start"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_submit (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'submit'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_submit"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_target (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'target'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_target"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_task_flag_key (
  p_vault_secret_id uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_commitment bytea;
begin
  -- Serialize registration for this Vault reference across both purposes.
  perform pg_advisory_xact_lock(hashtextextended('task-key:' || p_vault_secret_id::text, 0));
  select extensions.digest(secret.decrypted_secret, 'sha256') into v_commitment
  from vault.decrypted_secrets as secret
  where secret.id = p_vault_secret_id and octet_length(secret.decrypted_secret) >= 32;
  if v_commitment is null then
    raise sqlstate 'PT400' using message = 'invalid_task_flag_key';
  end if;
  if exists (select 1 from private.task_verifier_peppers where vault_secret_id = p_vault_secret_id)
    or exists (select 1 from private.task_flag_keys
               where vault_secret_id = p_vault_secret_id and key_commitment <> v_commitment)
  then
    raise sqlstate 'PT409' using message = 'task_key_conflict';
  end if;
  insert into private.task_flag_keys (vault_secret_id, key_commitment)
  values (p_vault_secret_id, v_commitment) on conflict do nothing;
  return p_vault_secret_id;
end
$function$;

ALTER FUNCTION "private"."register_task_flag_key"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_task_verifier_pepper (
  p_vault_secret_id uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_pepper_key_id uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('task-key:' || p_vault_secret_id::text, 0));
  if exists (select 1 from private.task_flag_keys where vault_secret_id = p_vault_secret_id) then
    raise sqlstate 'PT409' using message = 'task_key_conflict';
  end if;
  if p_vault_secret_id is null
    or not exists (
      select 1
      from vault.decrypted_secrets as secret
      where secret.id = p_vault_secret_id
    )
  then
    raise sqlstate 'PT404' using message = 'vault_secret_not_found';
  end if;

  insert into private.task_verifier_peppers (vault_secret_id)
  values (p_vault_secret_id)
  on conflict (vault_secret_id) do nothing
  returning pepper_key_id into v_pepper_key_id;

  if v_pepper_key_id is null then
    select pepper.pepper_key_id
    into strict v_pepper_key_id
    from private.task_verifier_peppers as pepper
    where pepper.vault_secret_id = p_vault_secret_id;
  end if;

  return v_pepper_key_id;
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
  v_session_id uuid;
  v_offering_id uuid;
  v_profile_id uuid;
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

  -- Participants are locked in lock order (24_task_operations), whatever
  -- order the relay sent, so concurrent batches never wait on each other in a
  -- cycle. Each result row names its session and comes back in that order.
  for v_session_id, v_offering_id, v_profile_id, v_input_bytes, v_output_bytes in
    select report.session_id, session.offering_id, session.profile_id,
      report.input_bytes, report.output_bytes
    from pg_catalog.jsonb_to_recordset(p_reports)
      as report(session_id uuid, input_bytes bigint, output_bytes bigint)
    left join private.ingress_sessions as session
      on session.session_id = report.session_id
    order by session.offering_id, session.profile_id, report.session_id
  loop
    if v_offering_id is null then
      return query select v_session_id, false, 'session_not_found'::text,
        null::timestamptz, null::timestamptz, null::integer, null::bigint, null::bigint;
      continue;
    end if;
    perform private.lock_participant(v_offering_id, v_profile_id);
    select session.* into strict v_session
    from private.ingress_sessions as session
    where session.session_id = v_session_id for update;
    -- Cleanup takes the same participant and instance locks. Once it changes the
    -- state, no renewal may extend or revive that incarnation.
    select instance.* into v_instance
    from private.task_instances as instance
    where instance.instance_id = v_session.instance_id
      and instance.instance_incarnation = v_session.instance_incarnation
    for update;
    v_now := clock_timestamp();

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

    select policy.* into v_policy
    from private.tasks as task
    join private.task_ingress_policies as policy
      on policy.task_id = task.id
     and policy.revision = task.ingress_policy_revision
    where task.id = v_session.task_id;

    if v_session.state <> 'active'
      or (v_side = 'ingress' and v_session.ingress_lease_expires_at <= v_now)
      or (v_side = 'worker' and v_session.worker_lease_expires_at <= v_now)
      or v_session.hard_deadline_at <= v_now
      or not found
      or not v_policy.enabled
      or not private.task_execution_eligible(
        v_session.profile_id, v_session.task_id, v_session.offering_id, v_now
      )
      or not private.ingress_credential_valid(v_session)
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
    if v_side = 'worker' and v_instance.expires_at < v_now + interval '5 minutes' then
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

CREATE OR REPLACE FUNCTION private.report_identity_anomalies()
  RETURNS TABLE (
    anomaly          text,
    profile_id       uuid,
    auth_user_id     uuid,
    auth_identity_id uuid,
    detail           text
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT 'orphan_profile'::text
  AS text,
     profile.id,
     NULL::uuid AS uuid,
     NULL::uuid AS uuid,
     'profile has no Auth user link'::text AS text
    FROM public.profiles profile
   WHERE ((NOT (EXISTS ( SELECT 1
            FROM private.auth_user_links link
           WHERE (link.profile_id = profile.id)))) AND (NOT (EXISTS ( SELECT 1
            FROM private.managed_participants managed
           WHERE (managed.profile_id = profile.id)))))
 UNION ALL
  SELECT 'unlinked_auth_identity'::text AS text,
     NULL::uuid AS uuid,
     identity_row.user_id,
     identity_row.id,
     'Auth identity user has no application profile link'::text AS text
    FROM private.auth_identities identity_row
   WHERE (NOT (EXISTS ( SELECT 1
            FROM private.auth_user_links link
           WHERE (link.auth_user_id = identity_row.user_id))));
END;

CREATE OR REPLACE FUNCTION private.request_prebuilt_task_generation (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_task_version_id uuid,
  p_image_ref       text,
  p_image_digest    text,
  p_idempotency_key text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_task private.tasks%rowtype;
  v_stage private.task_version_stages%rowtype;
  v_generation_id uuid;
  v_pepper_id uuid;
  v_digest bytea;
begin
  perform private.lock_active_participant(task.offering_id, p_profile_id)
  from private.tasks as task where task.id = p_task_id;
  select task.* into v_task from private.tasks as task
  join private.managed_participants as participant on participant.offering_id = task.offering_id
  join private.task_versions as version on version.id = task.task_version_id
  where participant.profile_id = p_profile_id and task.id = p_task_id
    and task.task_version_id = p_task_version_id and version.backend = 'instance'
    and version.points_numerator > 0 and version.points_denominator = 1;
  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;
  if p_idempotency_key is null or p_image_ref is null or not private.valid_sha256_hex(p_image_digest) then
    raise sqlstate 'PT400' using message = 'invalid_prebuilt_task';
  end if;

  select stage.* into v_stage from private.task_version_stages as stage
  where stage.task_version_id = p_task_version_id and stage.allow_generated_answer_reuse
    and stage.normalizer = 'exact-v1' and stage.is_required and stage.weight > 0
    and not exists (select 1 from private.task_version_stages as other
                    where other.task_version_id = stage.task_version_id and other.id <> stage.id);
  if not found then
    raise sqlstate 'PT409' using message = 'invalid_prebuilt_stage';
  end if;

  insert into private.prebuilt_task_images (task_version_id, image_ref, image_digest)
  values (p_task_version_id, p_image_ref, p_image_digest) on conflict do nothing;
  if not exists (
    select 1 from private.prebuilt_task_images where task_version_id = p_task_version_id
      and image_ref = p_image_ref and image_digest = p_image_digest
  ) then
    raise sqlstate 'PT409' using message = 'prebuilt_image_conflict';
  end if;

  -- A committed request is replayable even after its generation ends. A
  -- different request for outstanding work joins that work until cleanup.
  select generation.generation_id into v_generation_id
  from private.task_generations as generation
  where generation.profile_id = p_profile_id and generation.task_id = p_task_id
    and generation.request_idempotency_key = p_idempotency_key;
  if found then return v_generation_id; end if;
  if not private.task_execution_eligible(p_profile_id, p_task_id, v_task.offering_id) then
    raise sqlstate 'PT409' using message = 'instance_execution_window_closed';
  end if;
  select generation.generation_id into v_generation_id
  from private.task_generations as generation
  left join private.task_instances as instance on instance.generation_id = generation.generation_id
  where generation.profile_id = p_profile_id and generation.task_id = p_task_id
    and (generation.slot = 'pending' or instance.state in ('provisioning', 'ready', 'cleanup_pending'));
  if found then return v_generation_id; end if;

  perform private.consume_task_request_limit(p_profile_id);
  v_pepper_id := private.active_task_verifier_pepper();
  v_digest := private.task_hmac_digest(v_pepper_id, private.managed_task_flag(p_profile_id, p_task_id));
  if v_digest is null then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;
  if v_stage.max_answer_bytes < 70 then
    raise sqlstate 'PT409' using message = 'invalid_prebuilt_stage';
  end if;

  insert into private.task_participant_states (profile_id, task_id, offering_id)
  values (p_profile_id, p_task_id, v_task.offering_id) on conflict do nothing;
  insert into private.task_generations (
    profile_id, task_id, offering_id, track_release_id, task_definition_id, task_version_id,
    backend, slot, status, request_idempotency_key
  ) values (
    p_profile_id, p_task_id, v_task.offering_id, v_task.track_release_id,
    v_task.task_definition_id, v_task.task_version_id, 'instance', 'pending', 'pending', p_idempotency_key
  ) returning generation_id into v_generation_id;
  insert into private.task_verifiers (
    verifier_kind, task_version_id, stage_id, stage_key, generation_id,
    profile_id, task_id, offering_id, pepper_key_id, algorithm, expected_digest
  ) values (
    'generated', p_task_version_id, v_stage.id, v_stage.stage_key, v_generation_id,
    p_profile_id, p_task_id, v_task.offering_id, v_pepper_id, 'hmac-sha256-v1', v_digest
  );
  perform private.enqueue_task_operation(v_generation_id, 'provision_instance');
  return v_generation_id;
end
$function$;

ALTER FUNCTION "private"."request_prebuilt_task_generation"(uuid, uuid, uuid, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.score_task_answer (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_answer          text,
  p_idempotency_key text,
  p_stage_key       text
)
  RETURNS TABLE (
    submission_id              uuid,
    task_id                    uuid,
    stage_key                  text,
    verdict                    private.task_submission_verdict,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    attempt_number             integer,
    generation_id              uuid,
    submitted_at               timestamp with time zone
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_managed boolean;
  v_requested_stage_key private.task_stage_key;
  v_idempotency_key private.task_idempotency_key;
  v_task private.tasks%rowtype;
  v_generation private.task_generations%rowtype;
  v_stage private.task_version_stages%rowtype;
  v_existing_submission private.task_submissions%rowtype;
  v_existing_answer private.task_submission_answers%rowtype;
  v_verifier private.task_verifiers%rowtype;
  v_fingerprint_pepper_key_id uuid;
  v_submission_fingerprint bytea;
  v_normalized_answer text;
  v_computed_digest bytea;
  v_submission_verdict private.task_submission_verdict;
  v_submitted_verifier_id uuid;
  v_credit_awarded_numerator integer := 0;
  v_credit_awarded_denominator integer := 1;
  v_points_awarded private.rational_value;
  v_attempt_number integer;
  v_answer_stage_count integer;
  v_already_completed boolean := false;
  v_has_staff_review boolean := false;
  v_score_event_id bigint;
  v_deadline timestamptz;
  v_retention_until timestamptz;
  v_submission private.task_submissions%rowtype;
begin
  perform private.lock_participant(task.offering_id, p_profile_id)
  from private.tasks as task where task.id = p_task_id;

  -- Task and active participant membership are resolved before validating
  -- any answer, idempotency, or stage input.
  select task.*
  into v_task
  from private.tasks as task
  join private.active_participants as membership
    on membership.offering_id = task.offering_id
   and membership.profile_id = p_profile_id
  where task.id = p_task_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  if p_answer is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'submission_required';
  end if;

  select exists (
    select 1 from private.managed_participants as managed
    where managed.profile_id = p_profile_id and managed.offering_id = v_task.offering_id
  ) into v_managed;
  if v_managed then
    if octet_length(p_answer) > 65536 then
      raise sqlstate 'PT400' using message = 'answer_too_large';
    end if;
    p_answer := btrim(p_answer, E' \t\n\r\f\013');
    if p_answer = '' then
      raise sqlstate 'PT400' using message = 'submission_required';
    end if;
  end if;
  v_idempotency_key := p_idempotency_key::private.task_idempotency_key;
  if p_stage_key is not null then
    v_requested_stage_key := p_stage_key::private.task_stage_key;
  end if;

  -- All mutable scoring operations serialize on this row. A missing row means
  -- the participant has not requested a generation, so no answer can be graded.
  perform 1
  from private.task_participant_states as state
  where state.profile_id = p_profile_id
    and state.task_id = v_task.id
    and state.offering_id = v_task.offering_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_generation_required';
  end if;

  -- Matching retries are authorized first and returned before generation,
  -- deadline, or verifier checks. This preserves the original outcome after
  -- a supersession or a closed deadline.
  select submission.*
  into v_existing_submission
  from private.task_submissions as submission
  where submission.profile_id = p_profile_id
    and submission.task_id = v_task.id
    and submission.idempotency_key = v_idempotency_key;

  if found then
    if v_requested_stage_key is not null
      and v_existing_submission.stage_key <> v_requested_stage_key
    then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    select answer.*
    into v_existing_answer
    from private.task_submission_answers as answer
    where answer.submission_id = v_existing_submission.submission_id;

    if found then
      if v_existing_answer.submitted_answer is distinct from p_answer then
        raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
      end if;
    elsif private.task_digest_matches(private.task_submission_fingerprint(
      v_existing_submission.fingerprint_pepper_key_id,
      v_existing_submission.task_id::text || ':' || v_existing_submission.stage_id::text,
      p_answer
    ), v_existing_submission.submission_fingerprint) is not true then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    return query
    select v_existing_submission.submission_id,
         v_existing_submission.task_id,
         v_existing_submission.stage_key::text,
         v_existing_submission.verdict,
         v_existing_submission.points_awarded_numerator::text,
         v_existing_submission.points_awarded_denominator::text,
         v_existing_submission.attempt_number::integer,
           v_existing_submission.generation_id,
           v_existing_submission.submitted_at;
    return;
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.profile_id = p_profile_id
    and generation.task_id = v_task.id
    and generation.offering_id = v_task.offering_id
    and generation.slot = 'current'
    and generation.status = 'ready'
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_generation_required';
  end if;

  if v_requested_stage_key is null then
    select count(*)::integer
    into v_answer_stage_count
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_type in ('generated_answer', 'shared_answer');

    if v_answer_stage_count <> 1 then
      raise sqlstate 'PT400' using message = 'answer_stage_required';
    end if;

    select stage.*
    into v_stage
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_type in ('generated_answer', 'shared_answer');
  else
    select stage.*
    into v_stage
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_key = v_requested_stage_key
      and stage.stage_type in ('generated_answer', 'shared_answer');

    if not found then
      raise sqlstate 'PT404' using message = 'task_stage_not_found';
    end if;
  end if;

  v_deadline := private.effective_task_deadline(
    v_task.id,
    v_task.offering_id,
    p_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  -- Reject every new answer while locked out, before checking correctness.
  -- Otherwise correct-vs-429 responses would allow unlimited guesses at the
  -- verifier even after the failed-attempt budget is exhausted.
  perform private.consume_task_request_limit(
    p_profile_id, v_task.id, p_consume => false
  );

  if v_managed then
    perform private.verified_managed_task_flag(v_generation.generation_id);
  end if;
  if octet_length(p_answer) > 65536 then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_fingerprint_pepper_key_id := private.active_task_verifier_pepper();
  if v_fingerprint_pepper_key_id is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  if v_managed and octet_length(p_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;
  if octet_length(p_answer) > v_stage.max_answer_bytes then
    v_submission_verdict := 'invalid_format';
  elsif v_stage.scoring_mode = 'manual' then
    v_submission_verdict := 'submitted_for_review';
  else
    v_normalized_answer := private.normalize_task_answer(
      v_stage.normalizer,
      p_answer
    );

    if octet_length(v_normalized_answer) > v_stage.max_answer_bytes then
      v_submission_verdict := 'invalid_format';
    elsif v_stage.verifier_kind = 'shared' then
      select verifier.*
      into v_verifier
      from private.task_verifiers as verifier
      where verifier.verifier_kind = 'shared'
        and verifier.task_version_id = v_generation.task_version_id
        and verifier.stage_id = v_stage.id
        and verifier.stage_key = v_stage.stage_key
        and verifier.generation_id is null;
    else
      select verifier.*
      into v_verifier
      from private.task_verifiers as verifier
      where verifier.verifier_kind = 'generated'
        and verifier.task_version_id = v_generation.task_version_id
        and verifier.stage_id = v_stage.id
        and verifier.stage_key = v_stage.stage_key
        and verifier.generation_id = v_generation.generation_id
        and verifier.profile_id = p_profile_id
        and verifier.task_id = v_task.id
        and verifier.offering_id = v_task.offering_id;
    end if;

    if v_submission_verdict = 'invalid_format' then
      null;
    elsif not found then
      v_submission_verdict := 'verifier_error';
    else
      v_computed_digest := private.task_hmac_digest(
        v_verifier.pepper_key_id,
        v_normalized_answer
      );

      if v_computed_digest is null then
        v_submission_verdict := 'verifier_error';
      elsif private.task_digest_matches(v_computed_digest, v_verifier.expected_digest) then
        v_submission_verdict := 'correct';
        v_submitted_verifier_id := v_verifier.verifier_id;
      else
        v_submission_verdict := 'incorrect';
        v_submitted_verifier_id := v_verifier.verifier_id;
      end if;
    end if;
  end if;

  if v_managed and v_submission_verdict not in ('correct', 'incorrect') then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;

  -- Correct answers remain durable attempts but do not consume rate-limit
  -- budget. The participant-state and limiter row locks cover both admission and
  -- accounting, so concurrent submissions cannot overspend the window.
  if v_submission_verdict is distinct from 'correct' then
    perform private.consume_task_request_limit(p_profile_id, v_task.id);
  end if;

  /*
   * Manual review is authoritative once present. A later automatic retry may
   * still record its immutable verdict, but it cannot silently replace the
   * staff member's current projection.
   */
  select exists (
    select 1
    from private.task_score_events as event_row
    where event_row.event_kind = 'review'
      and event_row.profile_id = p_profile_id
      and event_row.task_id = v_task.id
      and event_row.stage_key = v_stage.stage_key
  )
  into v_has_staff_review;

  v_submission_fingerprint := private.task_submission_fingerprint(
    v_fingerprint_pepper_key_id,
    v_task.id::text || ':' || v_stage.id::text,
    p_answer
  );

  if v_submission_fingerprint is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  select coalesce(max(submission.attempt_number), 0) + 1
  into v_attempt_number
  from private.task_submissions as submission
  where submission.profile_id = p_profile_id
    and submission.task_id = v_task.id
    and submission.stage_key = v_stage.stage_key;

  select exists (
    select 1
    from private.task_stage_progress as progress
    where progress.profile_id = p_profile_id
      and progress.task_id = v_task.id
      and progress.stage_key = v_stage.stage_key
  )
  into v_already_completed;

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
    v_credit_awarded_numerator := 1;
  end if;

  v_points_awarded := private.task_version_stage_points(
    v_generation.task_version_id,
    v_stage.id,
    v_credit_awarded_numerator,
    v_credit_awarded_denominator
  );

  v_retention_until := case when v_managed then clock_timestamp()
    else coalesce(v_deadline, clock_timestamp()) + interval '90 days' end;
  if v_managed and (v_deadline is null or clock_timestamp() >= v_deadline) then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  insert into private.task_submissions (
    profile_id,
    task_id,
    offering_id,
    task_version_id,
    generation_id,
    stage_id,
    stage_key,
    idempotency_key,
    fingerprint_pepper_key_id,
    submission_fingerprint,
    verdict,
    verifier_id,
    attempt_number,
    credit_awarded_numerator,
    credit_awarded_denominator,
    points_awarded_numerator,
    points_awarded_denominator,
    answer_retention_until
  )
  values (
    p_profile_id,
    v_task.id,
    v_task.offering_id,
    v_generation.task_version_id,
    v_generation.generation_id,
    v_stage.id,
    v_stage.stage_key,
    v_idempotency_key,
    v_fingerprint_pepper_key_id,
    v_submission_fingerprint,
    v_submission_verdict,
    case
      when v_submission_verdict in ('correct', 'incorrect') then v_submitted_verifier_id
      else null
    end,
    v_attempt_number,
    v_credit_awarded_numerator,
    v_credit_awarded_denominator,
    (v_points_awarded).numerator,
    (v_points_awarded).denominator,
    v_retention_until
  )
  returning * into v_submission;

  if not v_managed then
    insert into private.task_submission_answers (
      submission_id,
      profile_id,
      task_id,
      offering_id,
      submitted_answer,
      normalized_answer
    )
    values (
      v_submission.submission_id,
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      p_answer,
      v_normalized_answer
    );
  end if;

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
    v_score_event_id := null;

    insert into private.task_score_events (
      event_kind,
      profile_id,
      task_id,
      offering_id,
      task_version_id,
      generation_id,
      stage_id,
      stage_key,
      source_submission_id,
      attempt_number,
      credit_numerator,
      credit_denominator,
      points_awarded_numerator,
      points_awarded_denominator
    )
    values (
      'solve',
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      v_generation.task_version_id,
      v_generation.generation_id,
      v_stage.id,
      v_stage.stage_key,
      v_submission.submission_id,
      v_attempt_number,
      1,
      1,
      (v_points_awarded).numerator,
      (v_points_awarded).denominator
    )
    on conflict do nothing
    returning score_event_id into v_score_event_id;

    if v_score_event_id is null then
      select event_row.score_event_id
      into strict v_score_event_id
      from private.task_score_events as event_row
      where event_row.event_kind = 'solve'
        and event_row.profile_id = p_profile_id
        and event_row.task_id = v_task.id
        and event_row.stage_key = v_stage.stage_key;
    end if;

    insert into private.task_stage_progress (
      profile_id,
      task_id,
      offering_id,
      task_version_id,
      stage_id,
      stage_key,
      source_generation_id,
      source_score_event_id,
      credit_numerator,
      credit_denominator
    )
    values (
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      v_generation.task_version_id,
      v_stage.id,
      v_stage.stage_key,
      v_generation.generation_id,
      v_score_event_id,
      1,
      1
    )
    on conflict on constraint task_stage_progress_pkey do nothing;

    if private.task_required_answers_complete(v_task.id, p_profile_id) then
      update private.task_participant_states as state
      set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
      where state.profile_id = p_profile_id
        and state.task_id = v_task.id
        and state.offering_id = v_task.offering_id;

      with cancelled as (
        update private.task_generations as generation
        set slot = null,
            status = 'cancelled',
            cancelled_at = clock_timestamp(),
            terminal_reason = 'required_stages_verified'
        where generation.profile_id = p_profile_id
          and generation.task_id = v_task.id
          and generation.slot = 'pending'
        returning generation.generation_id
      )
      update private.task_generation_operations as operation
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'required_stages_verified'
      where operation.generation_id in (select cancelled.generation_id from cancelled)
        and operation.status in ('queued', 'claimed');
    end if;
  end if;

  return query
  select v_submission.submission_id,
         v_submission.task_id,
         v_submission.stage_key::text,
         v_submission.verdict,
         v_submission.points_awarded_numerator::text,
         v_submission.points_awarded_denominator::text,
         v_submission.attempt_number::integer,
         v_submission.generation_id,
         v_submission.submitted_at;
end
$function$;

ALTER FUNCTION "private"."score_task_answer"(uuid, uuid, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.submit_managed_task_answer (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_answer          text,
  p_idempotency_key text
)
  RETURNS TABLE (
    submission_id              uuid,
    task_id                    uuid,
    stage_key                  text,
    verdict                    private.task_submission_verdict,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    attempt_number             integer,
    generation_id              uuid,
    submitted_at               timestamp with time zone
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if not exists (
    select 1 from private.managed_participants as managed
    join private.tasks as task on task.offering_id = managed.offering_id
    where managed.profile_id = p_profile_id and task.id = p_task_id
  ) then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;
  return query select * from private.score_task_answer(
    p_profile_id, p_task_id, p_answer, p_idempotency_key, null
  );
end
$function$;

ALTER FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.task_digest_matches (
  p_left  private.sha256_digest,
  p_right private.sha256_digest
)
  RETURNS boolean
  LANGUAGE plpgsql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
declare
  v_difference integer := 0;
begin
  for i in 0..31 loop
    v_difference := v_difference | (get_byte(p_left, i) # get_byte(p_right, i));
  end loop;
  return v_difference = 0;
end
$function$;

ALTER FUNCTION "private"."task_digest_matches"(private.sha256_digest, private.sha256_digest) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.verified_managed_task_flag (
  p_generation_id uuid
)
  RETURNS text
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_verifier private.task_verifiers%rowtype;
  v_flag text;
begin
  select verifier.* into v_verifier from private.task_verifiers as verifier
  where verifier.generation_id = p_generation_id and verifier.verifier_kind = 'generated';
  v_flag := private.managed_task_flag(v_verifier.profile_id, v_verifier.task_id);
  if private.task_digest_matches(
    private.task_hmac_digest(v_verifier.pepper_key_id, v_flag), v_verifier.expected_digest
  ) is not true then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;
  return v_flag;
end
$function$;

ALTER FUNCTION "private"."verified_managed_task_flag"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.submit_task_answer (
  p_task_id         uuid,
  p_answer          text,
  p_idempotency_key text,
  p_stage_key       text DEFAULT NULL::text
)
  RETURNS TABLE (
    submission_id              uuid,
    task_id                    uuid,
    stage_key                  text,
    verdict                    private.task_submission_verdict,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    attempt_number             integer,
    generation_id              uuid,
    submitted_at               timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  return query select * from private.score_task_answer(
    private.current_profile_id(), p_task_id, p_answer, p_idempotency_key, p_stage_key
  );
end
$function$;

ALTER TABLE "private"."managed_ingress_grants"
  ADD CONSTRAINT "managed_ingress_grants_instance_id_fkey" FOREIGN KEY (instance_id) REFERENCES private.task_instances(instance_id) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_offerings"
  ADD CONSTRAINT "managed_offerings_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_participants"
  ADD CONSTRAINT "managed_participants_membership_fkey" FOREIGN KEY (offering_id, profile_id) REFERENCES public.offering_memberships(offering_id, profile_id) ON DELETE RESTRICT
    DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE "private"."managed_participants"
  ADD CONSTRAINT "managed_participants_offering_fkey" FOREIGN KEY (offering_id) REFERENCES private.managed_offerings(offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_ingress_grants"
  ADD CONSTRAINT "managed_ingress_grants_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES private.managed_participants(profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_participants"
  ADD CONSTRAINT "managed_participants_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."prebuilt_task_images"
  ADD CONSTRAINT "prebuilt_task_images_task_version_id_fkey" FOREIGN KEY (task_version_id) REFERENCES private.task_versions(id) ON DELETE RESTRICT;

ALTER TABLE "private"."range_keys"
  ADD CONSTRAINT "range_keys_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_operators"
  ADD CONSTRAINT "range_operators_user_id_fkey" FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE "private"."range_releases"
  ADD CONSTRAINT "range_releases_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES private.managed_offerings(offering_id);

ALTER TABLE "private"."range_releases"
  ADD CONSTRAINT "range_releases_release_id_fkey" FOREIGN KEY (release_id) REFERENCES private.track_releases(id);

ALTER TABLE "private"."range_releases"
  ADD CONSTRAINT "range_releases_task_id_fkey" FOREIGN KEY (task_id) REFERENCES private.tasks(id);

ALTER TABLE "private"."range_requests"
  ADD CONSTRAINT "range_requests_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_requests"
  ADD CONSTRAINT "range_requests_key_id_fkey" FOREIGN KEY (key_id) REFERENCES private.range_keys(key_id);

ALTER TABLE "private"."range_requests"
  ADD CONSTRAINT "range_requests_submission_id_fkey" FOREIGN KEY (submission_id) REFERENCES private.task_submissions(submission_id);

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_requests"
  ADD CONSTRAINT "range_requests_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_profile_id_deadline_at_fkey" FOREIGN KEY (profile_id, deadline_at) REFERENCES private.managed_participants(profile_id, deadline);

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_release_id_fkey" FOREIGN KEY (release_id) REFERENCES private.range_releases(release_id);

ALTER TABLE "private"."range_sessions"
  ADD CONSTRAINT "range_sessions_user_id_fkey" FOREIGN KEY (user_id) REFERENCES private.range_operators(user_id) ON DELETE CASCADE;

ALTER TABLE "private"."range_requests"
  ADD CONSTRAINT "range_requests_run_id_sequence_fkey" FOREIGN KEY (run_id, SEQUENCE) REFERENCES private.range_snapshots(run_id, SEQUENCE);

ALTER TABLE "private"."range_snapshots"
  ADD CONSTRAINT "range_snapshots_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

ALTER TABLE "private"."range_target_tokens"
  ADD CONSTRAINT "range_target_tokens_key_id_fkey" FOREIGN KEY (key_id) REFERENCES private.range_keys(key_id);

ALTER TABLE "private"."range_target_tokens"
  ADD CONSTRAINT "range_target_tokens_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

ALTER TABLE "private"."managed_participants"
  ADD CONSTRAINT "managed_participants_flag_key_fkey" FOREIGN KEY (flag_key_id) REFERENCES private.task_flag_keys(vault_secret_id) ON DELETE RESTRICT;

CREATE VIEW "private"."range_verified_sessions" AS  SELECT s.id AS session_id,
    s.user_id,
    f.id AS factor_id,
    sha256(convert_to((u.encrypted_password)::text, 'UTF8'::name)) AS password_version
   FROM ((auth.sessions s
     JOIN auth.users u ON ((u.id = s.user_id)))
     JOIN auth.mfa_factors f ON (((f.user_id = s.user_id) AND (f.id = s.factor_id))))
  WHERE ((s.aal = 'aal2'::auth.aal_level) AND (f.factor_type = 'totp'::auth.factor_type) AND (f.status = 'verified'::auth.factor_status) AND ((s.not_after IS NULL) OR (s.not_after > clock_timestamp())) AND (u.deleted_at IS NULL) AND (u.email_confirmed_at IS NOT NULL) AND ((u.banned_until IS NULL) OR (u.banned_until <= clock_timestamp())));

CREATE INDEX managed_ingress_grants_profile_idx ON private.managed_ingress_grants USING btree (profile_id);

CREATE INDEX range_audit_actor_time_idx ON private.range_audit USING btree (actor_id, occurred_at);

CREATE INDEX range_keys_agent_idx ON private.range_keys USING btree (agent_id);

CREATE INDEX range_runs_agent_idx ON private.range_runs USING btree (agent_id);

CREATE INDEX range_runs_expiry_idx ON private.range_runs USING btree (deadline_at)
  WHERE (status = 'running'::text);

CREATE INDEX range_runs_release_idx ON private.range_runs USING btree (release_id);

CREATE TRIGGER prebuilt_task_images_reject_mutation
  BEFORE DELETE OR UPDATE ON private.prebuilt_task_images
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER range_manifests_immutable
  BEFORE DELETE OR UPDATE ON private.range_manifests
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER range_releases_immutable
  BEFORE DELETE OR UPDATE ON private.range_releases
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE POLICY "managed_ingress_grants_function_access" ON "private"."managed_ingress_grants"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "managed_offerings_function_access" ON "private"."managed_offerings"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "managed_participants_function_access" ON "private"."managed_participants"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "prebuilt_task_images_function_access" ON "private"."prebuilt_task_images"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_agents_function_access" ON "private"."range_agents"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_audit_function_access" ON "private"."range_audit"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_keys_function_access" ON "private"."range_keys"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_manifests_function_access" ON "private"."range_manifests"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_operators_function_access" ON "private"."range_operators"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_releases_function_access" ON "private"."range_releases"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_requests_function_access" ON "private"."range_requests"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_runs_function_access" ON "private"."range_runs"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_sessions_function_access" ON "private"."range_sessions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_snapshots_function_access" ON "private"."range_snapshots"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_target_tokens_function_access" ON "private"."range_target_tokens"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_flag_keys_function_access" ON "private"."task_flag_keys"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."active_task_verifier_pepper"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."close_managed_participant"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."enroll_managed_participant"(uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."get_task_instance_input"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."get_task_instance_input"(uuid, uuid) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."ingress_credential_valid"(private.ingress_sessions) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."issue_managed_ingress_grant"(uuid, uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."managed_task_flag"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."pin_managed_offering"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_admit"(text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_admit"(text, uuid) TO "ainigma_range_gateway";

REVOKE ALL ON FUNCTION "private"."range_agent"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_agent"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_close"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_close"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_expire"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_expire"() TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_finish"(private.range_runs, text, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_hash"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_issue_key"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_issue_key"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_issue_target"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_issue_target"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_key"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_login"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_login"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_logout"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_logout"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_mutate"(text, jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_operator"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_publish"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_publish"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_record_snapshot"(uuid, jsonb, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_report"(private.range_runs) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_require_staff"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_revoke_key"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_revoke_key"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_run"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_run"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_snapshot"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_snapshot"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_standings"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_standings"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_start"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_start"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_submit"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_submit"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_target"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_target"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."register_task_flag_key"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_task_flag_key"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."request_prebuilt_task_generation"(uuid, uuid, uuid, text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."score_task_answer"(uuid, uuid, text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."task_digest_matches"(private.sha256_digest, private.sha256_digest) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."verified_managed_task_flag"(uuid) FROM PUBLIC;

REVOKE ALL ON SCHEMA "private" FROM "ainigma_range_api";

GRANT USAGE ON SCHEMA "private" TO "ainigma_range_api";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_range_gateway";

GRANT USAGE ON SCHEMA "private" TO "ainigma_range_gateway";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."managed_ingress_grants" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."managed_offerings" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."managed_participants" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."prebuilt_task_images" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."range_agents" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_audit" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."range_keys" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."range_manifests" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."range_operators" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_releases" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_requests" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."range_runs" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."range_sessions" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_snapshots" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."range_target_tokens" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."task_flag_keys" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."range_verified_sessions" TO "ainigma_function_owner";

CREATE VIEW "private"."task_instance_images" WITH (security_invoker=true) AS  SELECT generation.generation_id,
    image.image_ref,
    image.image_digest
   FROM ((private.task_generations generation
     JOIN private.managed_participants managed USING (profile_id, offering_id))
     JOIN private.prebuilt_task_images image USING (task_version_id))
UNION ALL
 SELECT artifact.generation_id,
    artifact.artifact_ref AS image_ref,
    artifact.artifact_digest AS image_digest
   FROM (private.task_generation_artifacts artifact
     JOIN private.task_generation_operations builder ON (((builder.operation_id = artifact.operation_id) AND (builder.operation_kind = 'build_task_artifact'::private.task_generation_operation_kind) AND (builder.status = 'completed'::private.task_generation_operation_status))))
  WHERE (NOT (EXISTS ( SELECT 1
           FROM private.managed_participants managed
          WHERE (managed.profile_id = artifact.profile_id))));

CREATE OR REPLACE FUNCTION private.task_generation_instance_prerequisites_complete (
  p_generation_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (private.task_generations generation
              JOIN private.task_instance_images image USING (generation_id))
           WHERE
             ((generation.generation_id = task_generation_instance_prerequisites_complete.p_generation_id) AND (generation.backend = 'instance'::private.task_backend) AND
             (generation.slot = 'pending'::private.task_generation_slot) AND (generation.status = 'pending'::private.task_generation_status) AND (NOT (EXISTS ( SELECT 1
                    FROM private.task_version_stages stage
                   WHERE
                     ((stage.task_version_id = generation.task_version_id) AND (stage.task_definition_id = generation.task_definition_id) AND (stage.stage_type = ANY
                     (ARRAY['generated_answer'::private.task_stage_type, 'shared_answer'::private.task_stage_type])) AND
                     (stage.scoring_mode = 'automatic'::private.task_scoring_mode) AND (NOT (EXISTS ( SELECT 1
                            FROM private.task_verifiers verifier
                           WHERE
                             ((verifier.task_version_id = stage.task_version_id) AND (verifier.stage_id = stage.id) AND ((verifier.stage_key)::text = (stage.stage_key)::text) AND
                             (((stage.verifier_kind = 'shared'::private.task_verifier_kind) AND (verifier.verifier_kind = 'shared'::private.task_verifier_kind) AND
                             (verifier.generation_id IS NULL)) OR
                             ((stage.verifier_kind = 'generated'::private.task_verifier_kind) AND (verifier.verifier_kind = 'generated'::private.task_verifier_kind) AND
                             (verifier.generation_id = generation.generation_id) AND (verifier.profile_id = generation.profile_id) AND (verifier.task_id = generation.task_id) AND
                             (verifier.offering_id = generation.offering_id))))))))))))))
  AS "exists";
END;

GRANT SELECT ON TABLE "private"."task_instance_images" TO "ainigma_function_owner";

ALTER TABLE "private"."range_releases"
  ADD CONSTRAINT "range_releases_digest_fkey" FOREIGN KEY (digest) REFERENCES private.range_manifests(digest);

