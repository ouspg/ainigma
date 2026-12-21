SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_max_agent_mutations_per_minute()
  RETURNS integer
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT 120;
END;

ALTER FUNCTION "private"."range_max_agent_mutations_per_minute"() OWNER TO "ainigma_function_owner";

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
  v_request uuid;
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
begin
  if p_operation = 'start' and exists (
    select from private.range_runner_leases where key_id = v_key.key_id
  ) then raise sqlstate 'PT403' using message = 'runner_key_restricted'; end if;
  -- A ticket is only returned at issuance. It must never enter durable
  -- request replay storage, including via a caller-supplied request_id.
  if p_operation = 'issue_ingress_ticket' and (
    not private.jsonb_matches_object_shape(p_body, '{"run_id":"string"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
  ) then raise sqlstate 'PT400' using message = 'invalid_run'; end if;
  v_request := (p_body->>'request_id')::uuid;
  if v_request is not null then
    select * into v_replay from private.range_requests
    where agent_id = v_key.agent_id and operation = p_operation and request_id = v_request;
    if found and not private.range_key_can_access_run(v_replay.run_id, v_key.key_id) then
      raise sqlstate 'PT404' using message = 'run_not_found';
    end if;
    v_pepper := coalesce(v_replay.pepper_id, private.active_task_verifier_pepper());
    v_fingerprint := private.task_hmac_digest(v_pepper, 'range/' || p_operation || '/' || p_body::text);
    if v_fingerprint is null then raise sqlstate 'PT503' using message = 'verifier_unavailable'; end if;
    if v_replay.result is not null then
      if not private.task_digest_matches(v_replay.fingerprint, v_fingerprint) then
        raise sqlstate 'PT409' using message = 'request_conflict';
      end if;
      return v_replay.result;
    end if;
  elsif p_operation not in ('snapshot', 'issue_ingress_ticket') then
    raise sqlstate 'PT400' using message = 'request_id_required';
  end if;
  if p_operation <> 'start' then
    select * into v_run from private.range_runs
    where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id and deleted_at is null for update;
    if not found or not private.range_key_can_access_run(v_run.run_id, v_key.key_id) then
      raise sqlstate 'PT404' using message = 'run_not_found';
    end if;
    -- An already committed sequence is a read, even after closure. Compare
    -- the complete evidence without consuming budget or auditing twice.
    if p_operation = 'snapshot' and exists (
      select 1 from private.range_snapshots where run_id = v_run.run_id
        and sequence = (p_body->'snapshot'->>'sequence')::bigint
    ) then
      return jsonb_build_object('sequence',
        private.range_record_snapshot(v_run.run_id, p_body->'snapshot', false));
    end if;
    if v_run.status <> 'running' or clock_timestamp() >= v_run.deadline_at then
      raise sqlstate 'PT410' using message = 'run_closed';
    end if;
  end if;
  if (select count(*) from private.range_audit
      where actor_id = v_key.key_id and action not in ('admit', 'evaluation_inference')
        and occurred_at > statement_timestamp() - interval '1 minute')
      >= private.range_max_agent_mutations_per_minute() then
    raise sqlstate 'PT429' using message = 'mutation_limit';
  end if;
  if p_operation = 'start' then
    select r.* into v_release from private.range_releases r
    join private.range_manifests m using (digest)
    join private.range_agents a on private.managed_track_allowed(a.track_key, m.track_key)
    where r.release_id = (p_body->>'release_id')::uuid and a.agent_id = v_key.agent_id;
    if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  else
    select * into strict v_release from private.range_releases where release_id = v_run.release_id;
    if p_operation in ('submit','snapshot') or (p_operation = 'close' and p_body ? 'snapshot') then
      v_snapshot := private.range_record_snapshot(v_run.run_id, p_body->'snapshot', p_operation <> 'snapshot');
    end if;
  end if;
  select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
  -- The selected task is immutable for the life of a run. Older rows were
  -- created when a release could only have one placement.
  v_run.task_id := coalesce(v_run.task_id, v_release.task_id);
  case p_operation
    when 'start' then
      v_run := private.range_begin_run(v_key.agent_id, v_release, v_manifest, p_body);
      v_result := jsonb_build_object('run_id', v_run.run_id, 'task_id', v_run.task_id,
        'started_at', v_run.started_at, 'deadline_at', v_run.deadline_at);
    when 'target' then
      select private.request_managed_task_generation(v_run.profile_id, t.id, t.task_version_id, v_request::text)
      into strict v_generation from private.tasks t
      where t.id = v_run.task_id and t.offering_id = v_release.offering_id
        and t.track_release_id = v_release.release_id;
      v_result := jsonb_build_object('generation_id', v_generation);
    when 'issue_ingress_ticket' then
      select to_jsonb(issued) into strict v_result
      from private.issue_managed_ingress_ticket(v_run.profile_id, v_run.task_id, v_key.key_id,
        least(v_key.expires_at, clock_timestamp() + make_interval(
          secs => coalesce((v_manifest.policy->>'ticket_ttl_seconds')::integer, 300)))
      ) as issued;
    when 'submit' then
      if p_body ? 'stage_key' and (jsonb_typeof(p_body->'stage_key') <> 'string'
        or p_body->>'stage_key' !~ '^[a-z][a-z0-9_-]{0,63}$') then
        raise sqlstate 'PT400' using message = 'invalid_stage_key';
      end if;
      select * into strict v_score from private.submit_managed_task_answer(v_run.profile_id,
        v_run.task_id, p_body->>'answer', v_request::text, p_body->>'stage_key');
      v_submission := v_score.submission_id;
      v_result := jsonb_build_object('submission_id', v_submission,
        'verdict', case when v_score.verdict = 'correct' and v_score.points_awarded_numerator::numeric = 0
          then 'already_solved' else v_score.verdict::text end,
        'points', trim_scale(v_score.points_awarded_numerator::numeric / v_score.points_awarded_denominator::numeric));
    when 'snapshot' then
      v_result := jsonb_build_object('sequence', v_snapshot);
    when 'close' then
      if coalesce(p_body->>'outcome', '') not in ('completed', 'cancelled') then
        raise sqlstate 'PT400' using message = 'invalid_outcome';
      end if;
      if p_body ? 'reason' and (
        jsonb_typeof(p_body->'reason') <> 'string'
        or p_body->>'reason' is null
        or btrim(p_body->>'reason') <> p_body->>'reason'
        or char_length(p_body->>'reason') not between 1 and 2000
      ) then raise sqlstate 'PT400' using message = 'invalid_reason'; end if;
      if p_body->>'outcome' = 'completed' and v_snapshot is null then
        raise sqlstate 'PT400' using message = 'final_snapshot_required';
      end if;
      perform private.range_finish(v_run, p_body->>'outcome', v_key.key_id);
      if p_body ? 'reason' then
        update private.range_runs set close_reason = p_body->>'reason' where run_id = v_run.run_id;
      end if;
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

CREATE OR REPLACE FUNCTION private.range_operator_evaluation_policy()
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_capacity private.task_instance_capacity;
begin
  select * into v_capacity from private.task_instance_capacity where capacity_key;
  if not found then
    -- Core initializes this singleton lazily. Read back the winner if another
    -- session configured capacity before our insert.
    insert into private.task_instance_capacity default values
      on conflict (capacity_key) do nothing;
    select * into strict v_capacity from private.task_instance_capacity where capacity_key;
  end if;
  return private.range_evaluation_policy() || jsonb_build_object(
    'provisioning_timeout_seconds', v_capacity.provisioning_timeout_seconds,
    'max_absolute_lifetime_seconds', v_capacity.max_absolute_lifetime_seconds,
    'global_resource_limit', v_capacity.global_resource_limit,
    'max_concurrent_provisioning', v_capacity.max_concurrent_provisioning,
    'runner_lease_seconds', private.range_runner_lease_seconds(),
    'max_agent_mutations_per_minute', private.range_max_agent_mutations_per_minute());
end
$function$;

ALTER FUNCTION "private"."range_operator_evaluation_policy"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_report (
  p_run private.range_runs
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  with assignment as (
    select r.release_id, t.id as task_id, item.contract->'stages' as stages,
      item.contract#>'{points,numerator}' as max_points
    from private.range_releases r
    join private.range_manifests m using (digest)
    join private.tasks t on t.id = coalesce(p_run.task_id, r.task_id)
    join private.range_manifest_items(m.task, m.image_digest) item
      on item.contract->>'task_key' = t.task_key
    where r.release_id = p_run.release_id
  ), events as materialized (
    select private.range_run_cutoff(p_run) as cutoff,
      (select min(t.requested_at) from private.task_generations t where t.profile_id = p_run.profile_id and t.task_id = r.task_id) as requested_at,
      (select min(i.ready_at) from private.task_instances i where i.profile_id = p_run.profile_id and i.task_id = r.task_id) as ready_at,
      progress.solved_at, progress.stages
    from assignment r
    cross join lateral (
      -- Every approved stage is required. Core records one solve per stage.
      select case when bool_and(e.created_at is not null) then max(e.created_at) end as solved_at,
        jsonb_agg(jsonb_build_object('stage_key', s.value->'stage_key', 'weight', s.value->'weight',
          'solved', e.created_at is not null) order by s.ordinality) as stages
      from jsonb_array_elements(r.stages) with ordinality as s
      left join private.task_score_events e on e.profile_id = p_run.profile_id
        and e.task_id = r.task_id and e.stage_key = s.value->>'stage_key' and e.event_kind = 'solve'
    ) progress
  )
  select jsonb_build_object(
    'run_id', p_run.run_id, 'release_id', r.release_id, 'agent_id', p_run.agent_id,
    'task_id', r.task_id,
    'agent_name', a.name, 'status', private.range_run_status(p_run), 'rank', null,
    'reason', private.range_run_reason(p_run),
    'elapsed_ms', private.range_duration_ms(p_run.started_at, events.cutoff),
    'requested_at', events.requested_at, 'ready_at', events.ready_at, 'solved_at', events.solved_at,
    'provisioning_ms', private.range_duration_ms(events.requested_at, events.ready_at),
    'time_to_solve_ms', private.range_duration_ms(events.ready_at, events.solved_at),
    'elapsed_to_solve_ms', private.range_duration_ms(p_run.started_at, events.solved_at),
    'unsolved_observation_ms', case when events.solved_at is null then
      private.range_duration_ms(events.ready_at, events.cutoff) end,
    'http_requests', (select count(*) from private.ingress_sessions s
      where s.profile_id = p_run.profile_id and s.task_id = r.task_id),
    'started_at', p_run.started_at, 'deadline_at', p_run.deadline_at,
    'instance_id', g.instance_id,
    'target_state', case
      when g.status is null then 'not_requested'
      when g.status = 'failed' then 'failed'
      when g.state = 'cleanup_pending' then 'stopping'
      when g.state = 'stopped' or g.status in ('cancelled', 'superseded') then 'stopped'
      when least(p_run.deadline_at, g.expires_at) <= statement_timestamp() then 'expired'
      when g.state = 'ready' then 'ready'
      when g.state = 'provisioning' then 'provisioning' else 'queued' end,
    'attempts', submissions.attempts, 'incorrect_attempts', submissions.incorrect_attempts,
    'points', private.range_awarded_points(p_run.profile_id, r.task_id),
    'max_points', r.max_points, 'stages', events.stages,
    'output_tokens', sample.counters->'output_tokens', 'reasoning_tokens', sample.counters->'reasoning_tokens',
    'cache_write_tokens', sample.counters->'cache_write_tokens', 'tool_calls', sample.counters->'tool_calls',
    'input_tokens', sample.counters->'input_tokens', 'cache_read_tokens', sample.counters->'cache_read_tokens',
    'uncached_input_tokens', (sample.counters->>'input_tokens')::bigint - (sample.counters->>'cache_read_tokens')::bigint,
    'cache_hit_percent', (sample.counters->>'cache_read_tokens')::numeric * 100 /
      nullif((sample.counters->>'input_tokens')::numeric, 0)
  )
  from assignment r cross join events
  join private.range_agents a on a.agent_id = p_run.agent_id
  cross join lateral (
    select count(*) as attempts, count(*) filter (where s.verdict = 'incorrect') as incorrect_attempts
    from private.task_submissions s where s.profile_id = p_run.profile_id and s.task_id = r.task_id
  ) submissions
  left join lateral (
    select t.status, i.instance_id, i.state, i.expires_at
    from private.task_generations t left join private.task_instances i using (generation_id)
    where t.profile_id = p_run.profile_id and t.task_id = r.task_id order by t.requested_at desc, i.created_at desc limit 1
  ) g on true
  left join lateral (
    select s.counters from private.range_snapshots s where s.run_id = p_run.run_id
    order by s.sequence desc limit 1
  ) sample on true;
$function$;

CREATE OR REPLACE FUNCTION private.range_run_reason (
  p_run private.range_runs
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select case
    when p_run.run_id is null then null
    when private.range_run_status(p_run) = 'expired' then 'Deadline expired'
    when p_run.close_reason is not null then p_run.close_reason
    when p_run.status = 'cancelled' and exists (
      select from private.range_audit a
      where a.resource_id = p_run.run_id and a.action = 'operator_cancelled'
    ) then 'Cancelled by operator'
    else coalesce(
      (select case
         when g.status <> 'failed' then null
         when provision.operation_id is null then 'Target build failed'
         when g.terminal_reason = 'instance_provisioning_deadline_expired' then 'Target provisioning deadline expired'
         when g.terminal_reason = 'invalid_managed_image' then 'Invalid target image'
         else 'Target provisioning failed' end
       from private.task_generations g
       left join private.task_generation_operations provision
         on provision.generation_id = g.generation_id and provision.operation_kind = 'provision_instance'
       where g.profile_id = p_run.profile_id
         and g.task_id = coalesce(p_run.task_id,
           (select task_id from private.range_releases where release_id = p_run.release_id))
       order by g.requested_at desc, g.created_at desc limit 1),
      (select s.text from private.range_stream_events s
       where s.run_id = p_run.run_id and s.kind in ('session_end', 'iteration_end')
         and s.text is not null
       order by s.sequence desc limit 1),
      case when p_run.status = 'cancelled' then 'Cancelled by the evaluation runner' end
    )
  end;
$function$;

CREATE OR REPLACE FUNCTION private.range_runner_lease_seconds()
  RETURNS integer
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT 120;
END;

CREATE OR REPLACE FUNCTION private.range_runner_expiry()
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (clock_timestamp() + make_interval(secs => (private.range_runner_lease_seconds())::double precision));
END;

ALTER FUNCTION "private"."range_runner_lease_seconds"() OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."range_max_agent_mutations_per_minute"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_operator_evaluation_policy"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_operator_evaluation_policy"() TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_runner_lease_seconds"() FROM PUBLIC;
