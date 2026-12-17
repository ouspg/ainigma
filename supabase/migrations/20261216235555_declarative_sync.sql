SET local check_function_bodies = off;

DROP FUNCTION "public"."get_my_ingress_connection_status"();

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "rate_limit_enabled" boolean NOT NULL DEFAULT true;

CREATE OR REPLACE FUNCTION private.publish_task_ingress_policy (
  p_task_id  uuid,
  p_override jsonb DEFAULT '{}'::jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_override jsonb := coalesce(p_override, '{}'::jsonb);
  v_revision integer;
  v_enabled boolean := true;
  v_rate_limit_enabled boolean := true;
  v_max_concurrent integer := 8;
  v_refill_tokens integer := 60;
  v_refill_period integer := 60;
  v_bucket_capacity integer := 60;
  v_hour_limit integer := 1000;
  v_duration integer := 300;
  v_idle integer := 120;
  v_input bigint := 1048576;
  v_output bigint := 8388608;
  v_cooldown_initial integer := 5;
  v_cooldown_second integer := 15;
  v_cooldown_max integer := 60;
  v_strike_decay integer := 300;
begin
  if p_task_id is null
    or not private.jsonb_matches_object_shape(
      v_override,
      '{}'::jsonb,
      '{"enabled":"boolean","rate_limit_enabled":"boolean","max_concurrent_sessions":"number","refill_tokens":"number","refill_period_seconds":"number","bucket_capacity":"number","rolling_hour_limit":"number","session_duration_seconds":"number","idle_timeout_seconds":"number","max_input_bytes":"number","max_output_bytes":"number","cooldown_initial_seconds":"number","cooldown_second_seconds":"number","cooldown_max_seconds":"number","strike_decay_seconds":"number"}'::jsonb
    )
    or exists (
      select 1
      from pg_catalog.jsonb_each(v_override) as field(key, value)
      where pg_catalog.jsonb_typeof(field.value) = 'number'
        and not private.jsonb_is_nonnegative_integer(field.value)
    )
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_policy';
  end if;

  begin
    v_enabled := coalesce((v_override->>'enabled')::boolean, v_enabled);
    v_rate_limit_enabled := coalesce((v_override->>'rate_limit_enabled')::boolean, v_rate_limit_enabled);
    v_max_concurrent := coalesce((v_override->>'max_concurrent_sessions')::integer, v_max_concurrent);
    v_refill_tokens := coalesce((v_override->>'refill_tokens')::integer, v_refill_tokens);
    v_refill_period := coalesce((v_override->>'refill_period_seconds')::integer, v_refill_period);
    v_bucket_capacity := coalesce((v_override->>'bucket_capacity')::integer, v_bucket_capacity);
    v_hour_limit := coalesce((v_override->>'rolling_hour_limit')::integer, v_hour_limit);
    v_duration := coalesce((v_override->>'session_duration_seconds')::integer, v_duration);
    v_idle := coalesce((v_override->>'idle_timeout_seconds')::integer, v_idle);
    v_input := coalesce((v_override->>'max_input_bytes')::bigint, v_input);
    v_output := coalesce((v_override->>'max_output_bytes')::bigint, v_output);
    v_cooldown_initial := coalesce((v_override->>'cooldown_initial_seconds')::integer, v_cooldown_initial);
    v_cooldown_second := coalesce((v_override->>'cooldown_second_seconds')::integer, v_cooldown_second);
    v_cooldown_max := coalesce((v_override->>'cooldown_max_seconds')::integer, v_cooldown_max);
    v_strike_decay := coalesce((v_override->>'strike_decay_seconds')::integer, v_strike_decay);
  exception when invalid_text_representation or numeric_value_out_of_range then
    raise sqlstate 'PT400' using message = 'invalid_ingress_policy';
  end;

  if v_max_concurrent not between 1 and 16
    or v_refill_tokens not between 1 and 60
    or v_refill_period not between 1 and 3600
    or v_bucket_capacity not between 1 and 60
    or v_hour_limit not between 1 and 1000
    or v_duration not between 30 and 7200
    or v_idle not between 10 and least(1800, v_duration)
    or v_input not between 1024 and 67108864
    or v_output not between 1024 and 268435456
    or v_cooldown_initial not between 1 and 3600
    or v_cooldown_second not between v_cooldown_initial and 7200
    or v_cooldown_max not between v_cooldown_second and 86400
    or v_strike_decay not between 60 and 86400
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_policy';
  end if;

  -- A policy is offering configuration: publishing it waits for, and then
  -- excludes, the offering's admissions and renewals.
  perform 1
  from public.offerings as offering
  join private.tasks as task on task.offering_id = offering.id
  where task.id = p_task_id
  for no key update of offering;
  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  select policy.revision::integer into v_revision
  from private.task_ingress_policies as policy
  where policy.task_id = p_task_id
    and policy.enabled = v_enabled
    and policy.rate_limit_enabled = v_rate_limit_enabled
    and policy.max_concurrent_sessions = v_max_concurrent
    and policy.refill_tokens = v_refill_tokens
    and policy.refill_period_seconds = v_refill_period
    and policy.bucket_capacity = v_bucket_capacity
    and policy.rolling_hour_limit = v_hour_limit
    and policy.session_duration_seconds = v_duration
    and policy.idle_timeout_seconds = v_idle
    and policy.max_input_bytes = v_input
    and policy.max_output_bytes = v_output
    and policy.cooldown_initial_seconds = v_cooldown_initial
    and policy.cooldown_second_seconds = v_cooldown_second
    and policy.cooldown_max_seconds = v_cooldown_max
    and policy.strike_decay_seconds = v_strike_decay
  order by policy.revision desc
  limit 1;

  if v_revision is null then
    select coalesce(max(policy.revision::integer), 0) + 1 into v_revision
    from private.task_ingress_policies as policy
    where policy.task_id = p_task_id;
    insert into private.task_ingress_policies (
      task_id, revision, enabled, rate_limit_enabled, max_concurrent_sessions,
      refill_tokens, refill_period_seconds, bucket_capacity, rolling_hour_limit,
      session_duration_seconds, idle_timeout_seconds, max_input_bytes, max_output_bytes,
      cooldown_initial_seconds, cooldown_second_seconds, cooldown_max_seconds,
      strike_decay_seconds
    ) values (
      p_task_id, v_revision, v_enabled, v_rate_limit_enabled, v_max_concurrent,
      v_refill_tokens, v_refill_period, v_bucket_capacity, v_hour_limit,
      v_duration, v_idle, v_input, v_output,
      v_cooldown_initial, v_cooldown_second, v_cooldown_max, v_strike_decay
    );
  end if;

  update private.tasks as task
  set ingress_policy_revision = v_revision
  where task.id = p_task_id
    and task.ingress_policy_revision is distinct from v_revision;
  return v_revision;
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

    if (v_policy.rate_limit_enabled and v_rank > v_policy.max_concurrent_sessions)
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
            case when v_policy.rate_limit_enabled and v_rank > v_policy.max_concurrent_sessions then 'concurrency_tightened' else 'limit_reached' end),
          close_reason = coalesce(session.close_reason,
            case when v_policy.rate_limit_enabled and v_rank > v_policy.max_concurrent_sessions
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
  if v_policy.rate_limit_enabled then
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
  end if;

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

CREATE OR REPLACE FUNCTION public.get_my_ingress_connection_status()
  RETURNS TABLE (
    task_id                  uuid,
    task_key                 text,
    instance_state           private.task_instance_state,
    connection_host          text,
    connection_port          integer,
    ingress_enabled          boolean,
    rate_limit_enabled       boolean,
    max_concurrent_sessions  integer,
    remaining_admissions     integer,
    retry_at                 timestamp with time zone,
    session_duration_seconds integer,
    idle_timeout_seconds     integer,
    max_input_bytes          bigint,
    max_output_bytes         bigint,
    last_outcome             text,
    last_outcome_at          timestamp with time zone,
    bucket_capacity          integer,
    refill_tokens            integer,
    refill_period_seconds    integer,
    rolling_hour_limit       integer
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select
    task.id,
    task.task_key::text,
    instance.state,
    instance.connection_host,
    instance.connection_port,
    policy.enabled,
    policy.rate_limit_enabled,
    policy.max_concurrent_sessions::integer,
    greatest(0, least(
      policy.rolling_hour_limit::integer - coalesce(recent.admissions, 0)::integer,
      floor(least(
        policy.bucket_capacity::numeric,
        coalesce(accounting.bucket_tokens, policy.bucket_capacity::numeric)
          + greatest(0::numeric, extract(epoch from clock_timestamp() - coalesce(
              accounting.bucket_updated_at, clock_timestamp()
            )))
            * policy.refill_tokens::numeric / policy.refill_period_seconds::numeric
      ))::integer
    )),
    case
      when accounting.restriction_until > clock_timestamp() then accounting.restriction_until
      when coalesce(recent.admissions, 0) >= policy.rolling_hour_limit then recent.retry_at
      else null
    end,
    policy.session_duration_seconds::integer,
    policy.idle_timeout_seconds::integer,
    policy.max_input_bytes,
    policy.max_output_bytes,
    latest.outcome,
    latest.updated_at,
    policy.bucket_capacity::integer,
    policy.refill_tokens::integer,
    policy.refill_period_seconds::integer,
    policy.rolling_hour_limit::integer
  from private.task_instances as instance
  join private.tasks as task
    on task.id = instance.task_id
   and task.offering_id = instance.offering_id
  join private.task_ingress_policies as policy
    on policy.task_id = task.id
   and policy.revision = task.ingress_policy_revision
  join private.active_participants as membership
    on membership.offering_id = instance.offering_id
   and membership.profile_id = instance.profile_id
  left join private.task_ingress_accounting as accounting
    on accounting.profile_id = instance.profile_id
   and accounting.task_id = instance.task_id
  left join lateral (
    select count(*) as admissions, min(session.admitted_at) + interval '1 hour' as retry_at
    from private.ingress_sessions as session
    where session.profile_id = instance.profile_id
      and session.task_id = instance.task_id
      and session.admitted_at > clock_timestamp() - interval '1 hour'
  ) as recent on true
  left join lateral (
    select session.outcome, session.updated_at
    from private.ingress_sessions as session
    where session.profile_id = instance.profile_id
      and session.task_id = instance.task_id
      and session.outcome is not null
    order by session.admitted_at desc, session.session_id
    limit 1
  ) as latest on true
  where instance.profile_id = private.current_profile_id()
    and instance.state in ('provisioning', 'ready', 'cleanup_pending')
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_ingress_connection_status"() FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_ingress_connection_status"() OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "public"."get_my_ingress_connection_status"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_ingress_connection_status"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_ingress_connection_status"() TO "authenticated";
