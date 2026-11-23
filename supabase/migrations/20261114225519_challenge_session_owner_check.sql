SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.close_challenge_sessions (
  p_process_generation uuid,
  p_reports            jsonb
)
  RETURNS TABLE (
    session_id uuid,
    state      private.challenge_ingress_session_state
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
  v_report jsonb;
  v_session_id uuid;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_outcome text;
  v_reason text;
  v_session private.challenge_ingress_sessions%rowtype;
  v_now timestamptz;
begin
  if p_process_generation is null or p_reports is null
    or pg_catalog.jsonb_typeof(p_reports) <> 'array'
    or pg_catalog.jsonb_array_length(p_reports) not between 1 and 100
    or (select count(*) <> count(distinct value->>'session_id')
        from pg_catalog.jsonb_array_elements(p_reports))
  then
    raise sqlstate 'PT400' using message = 'invalid_challenge_closure_batch';
  end if;
  v_side := private.current_challenge_relay_side();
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

  for v_report in
    select value from pg_catalog.jsonb_array_elements(p_reports) as report(value)
  loop
    if not private.jsonb_matches_object_shape(
      v_report,
      '{"session_id":"string","input_bytes":"number","output_bytes":"number","outcome":"string","reason":"string"}'::jsonb
    ) or not private.jsonb_is_nonnegative_integer(v_report->'input_bytes')
      or not private.jsonb_is_nonnegative_integer(v_report->'output_bytes')
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_closure_report';
    end if;
    begin
      v_session_id := (v_report->>'session_id')::uuid;
      v_input_bytes := (v_report->>'input_bytes')::bigint;
      v_output_bytes := (v_report->>'output_bytes')::bigint;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise sqlstate 'PT400' using message = 'invalid_challenge_closure_report';
    end;
    v_outcome := v_report->>'outcome';
    v_reason := v_report->>'reason';
    if v_outcome <> btrim(v_outcome) or char_length(v_outcome) not between 1 and 64
      or v_reason <> btrim(v_reason) or char_length(v_reason) not between 1 and 255
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_closure_report';
    end if;

    select session.* into v_session
    from private.challenge_ingress_sessions as session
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
      raise sqlstate 'PT403' using message = 'challenge_session_owner_mismatch';
    end if;
    if v_input_bytes > v_session.max_input_bytes or v_output_bytes > v_session.max_output_bytes
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_cumulative_counters';
    end if;
    v_now := clock_timestamp();
    if v_side = 'ingress' then
      update private.challenge_ingress_sessions as session
      set ingress_input_bytes = v_input_bytes,
          ingress_output_bytes = v_output_bytes,
          ingress_closed_at = coalesce(session.ingress_closed_at, v_now),
          worker_closed_at = case
            when session.state = 'reserved' then coalesce(session.worker_closed_at, v_now)
            else session.worker_closed_at end,
          state = case
            when session.state = 'reserved'
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then 'closed'::private.challenge_ingress_session_state
            else 'closing'::private.challenge_ingress_session_state end,
          outcome = coalesce(session.outcome, v_outcome),
          close_reason = coalesce(session.close_reason, v_reason),
          closed_at = case
            when session.state = 'reserved'
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then coalesce(session.closed_at, v_now)
            else session.closed_at end
      where session.session_id = v_session_id
      returning session.* into v_session;
    else
      update private.challenge_ingress_sessions as session
      set worker_input_bytes = v_input_bytes,
          worker_output_bytes = v_output_bytes,
          worker_closed_at = coalesce(session.worker_closed_at, v_now),
          state = case
            when session.ingress_closed_at is not null
              or session.ingress_lease_expires_at <= v_now
            then 'closed'::private.challenge_ingress_session_state
            else 'closing'::private.challenge_ingress_session_state end,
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

CREATE OR REPLACE FUNCTION private.renew_challenge_sessions (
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
  v_report jsonb;
  v_session_id uuid;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_session private.challenge_ingress_sessions%rowtype;
  v_instance private.assignment_instances%rowtype;
  v_policy private.assignment_ingress_policies%rowtype;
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
    raise sqlstate 'PT400' using message = 'invalid_challenge_renewal_batch';
  end if;
  v_side := private.current_challenge_relay_side();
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

  for v_report in
    select value from pg_catalog.jsonb_array_elements(p_reports) as report(value)
  loop
    if not private.jsonb_matches_object_shape(
      v_report,
      '{"session_id":"string","input_bytes":"number","output_bytes":"number"}'::jsonb
    ) or not private.jsonb_is_nonnegative_integer(v_report->'input_bytes')
      or not private.jsonb_is_nonnegative_integer(v_report->'output_bytes')
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_renewal_report';
    end if;
    begin
      v_session_id := (v_report->>'session_id')::uuid;
      v_input_bytes := (v_report->>'input_bytes')::bigint;
      v_output_bytes := (v_report->>'output_bytes')::bigint;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise sqlstate 'PT400' using message = 'invalid_challenge_renewal_report';
    end;

    select session.* into v_session
    from private.challenge_ingress_sessions as session
    where session.session_id = v_session_id;
    if not found then
      return query select v_session_id, false, 'session_not_found'::text,
        null::timestamptz, null::timestamptz, null::integer, null::bigint, null::bigint;
      continue;
    end if;
    perform 1 from public.courses as course where course.id = v_session.course_id for update;
    -- Cleanup takes the same course/instance locks. Once it changes the state,
    -- no renewal may extend or revive that incarnation.
    select instance.* into v_instance
    from private.assignment_instances as instance
    where instance.instance_id = v_session.instance_id
      and instance.instance_incarnation = v_session.instance_incarnation
    for update;
    v_now := clock_timestamp();
    select session.* into strict v_session
    from private.challenge_ingress_sessions as session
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

    select policy.* into v_policy
    from private.assignments as assignment
    join private.assignment_ingress_policies as policy
      on policy.assignment_id = assignment.id
     and policy.revision = assignment.ingress_policy_revision
    where assignment.id = v_session.assignment_id;

    if v_session.state <> 'active'
      or (v_side = 'ingress' and v_session.ingress_lease_expires_at <= v_now)
      or (v_side = 'worker' and v_session.worker_lease_expires_at <= v_now)
      or v_session.hard_deadline_at <= v_now
      or not found
      or not v_policy.enabled
      or not private.challenge_execution_eligible(
        v_session.profile_id, v_session.assignment_id, v_session.course_id, v_now
      )
      or not exists (
        select 1 from private.learner_challenge_credentials as credential
        where credential.profile_id = v_session.profile_id
          and credential.generation = v_session.credential_generation
          and credential.revoked_at is null
      )
      or v_instance.instance_id is null
      or v_instance.state <> 'ready'
      or v_instance.expires_at <= v_now
    then
      update private.challenge_ingress_sessions as session
      set state = case when session.state = 'closed' then session.state else 'closing' end,
          outcome = coalesce(session.outcome, 'authorization_expired'),
          close_reason = coalesce(session.close_reason, 'session authorization no longer valid')
      where session.session_id = v_session_id;
      return query select v_session_id, false, 'authorization_expired'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    -- Tightening is monotonic for a live session. Relaxed limits never enlarge it.
    v_session.hard_deadline_at := least(
      v_session.hard_deadline_at,
      v_session.admitted_at + pg_catalog.make_interval(secs => v_policy.session_duration_seconds),
      private.effective_assignment_deadline(
        v_session.assignment_id, v_session.course_id, v_session.profile_id
      )
    );
    v_session.idle_timeout_seconds := least(
      v_session.idle_timeout_seconds::integer, v_policy.idle_timeout_seconds::integer
    );
    v_session.max_input_bytes := least(v_session.max_input_bytes, v_policy.max_input_bytes);
    v_session.max_output_bytes := least(v_session.max_output_bytes, v_policy.max_output_bytes);

    select count(*) into v_rank
    from private.challenge_ingress_sessions as older
    where older.profile_id = v_session.profile_id
      and older.assignment_id = v_session.assignment_id
      and older.state in ('reserved', 'active', 'closing')
      and (older.admitted_at, older.session_id) <= (v_session.admitted_at, v_session.session_id);

    if v_rank > v_policy.max_concurrent_sessions
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
      or v_input_bytes > v_session.max_input_bytes
      or v_output_bytes > v_session.max_output_bytes
      or v_session.hard_deadline_at <= v_now
    then
      update private.challenge_ingress_sessions as session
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
        private.effective_assignment_deadline(
          v_instance.assignment_id, v_instance.course_id, v_instance.profile_id
        )
      ) into v_extended_expiry
      from private.assignment_instance_capacity as capacity
      where capacity.capacity_key;
      if v_extended_expiry > v_instance.expires_at then
        update private.assignment_instances as instance
        set expires_at = v_extended_expiry
        where instance.instance_id = v_instance.instance_id
        returning instance.* into v_instance;
      end if;
    end if;

    if v_side = 'ingress' then
      update private.challenge_ingress_sessions as session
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
      update private.challenge_ingress_sessions as session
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
