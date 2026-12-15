SET local check_function_bodies = off;

ALTER TABLE "private"."range_manifests"
  DROP CONSTRAINT "range_manifests_contract_check";

DROP FUNCTION "private"."range_points"(uuid, uuid);

DROP FUNCTION "private"."range_valid_manifest"(jsonb, text);

DROP FUNCTION "private"."range_valid_http_task"(jsonb);

DROP FUNCTION "private"."range_http_task"(text, text, integer, integer);

DROP FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text);

CREATE OR REPLACE FUNCTION private.managed_task_flags (
  p_profile_id uuid,
  p_task_id    uuid
)
  RETURNS TABLE (
    stage_id  uuid,
    stage_key private.task_stage_key,
    flag      text
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT stage.id,
     stage.stage_key,
     (('flag{'::text || encode(extensions.hmac(
         CASE
             WHEN (count(*) OVER () = 1) THEN ((('managed-flag-v1:'::text || (managed_task_flags.p_profile_id)::text) || ':'::text) || (managed_task_flags.p_task_id)::text)
             ELSE
               ((((('managed-flag-v2:'::text || (managed_task_flags.p_profile_id)::text) || ':'::text) || (managed_task_flags.p_task_id)::text) || ':'::text) ||
               (stage.stage_key)::text)
         END, secret.decrypted_secret, 'sha256'::text), 'hex'::text)) || '}'::text)
    FROM ((((private.managed_participants participant
      JOIN private.task_flag_keys flag_key ON ((flag_key.vault_secret_id = participant.flag_key_id)))
      JOIN vault.decrypted_secrets secret ON ((secret.id = flag_key.vault_secret_id)))
      JOIN private.tasks task ON ((task.offering_id = participant.offering_id)))
      JOIN private.task_version_stages stage ON ((stage.task_version_id = task.task_version_id)))
   WHERE
     ((participant.profile_id = managed_task_flags.p_profile_id) AND (task.id = managed_task_flags.p_task_id) AND (extensions.digest(secret.decrypted_secret, 'sha256'::text) =
     (flag_key.key_commitment)::bytea));
END;

CREATE OR REPLACE FUNCTION private.managed_task_flag (
  p_profile_id uuid,
  p_task_id    uuid
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT min(flags.flag)
  AS min
    FROM private.managed_task_flags(managed_task_flag.p_profile_id, managed_task_flag.p_task_id) flags(stage_id, stage_key, flag)
  HAVING (count(*) = 1);
END;

ALTER FUNCTION "private"."managed_task_flags"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_awarded_points (
  p_profile_id uuid,
  p_task_id    uuid
)
  RETURNS numeric
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT trim_scale(((awards.points).numerator / (awards.points).denominator))
  AS trim_scale
    FROM ( SELECT private.rational_sum(e.points_awarded_numerator, e.points_awarded_denominator) AS points
            FROM private.task_score_events e
           WHERE ((e.profile_id = range_awarded_points.p_profile_id) AND (e.task_id = range_awarded_points.p_task_id) AND (e.event_kind = 'solve'::private.task_score_event_kind))) awards;
END;

ALTER FUNCTION "private"."range_awarded_points"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_http_stage (
  p_key    text,
  p_weight jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   jsonb_build_object('stage_key', p_key, 'weight', p_weight, 'stage_type', 'generated_answer', 'is_required', true, 'allow_generated_answer_reuse', true, 'normalizer', 'exact-v1',
   'verifier_kind', 'generated', 'max_answer_bytes', 128)
  AS jsonb_build_object;
END;

ALTER FUNCTION "private"."range_http_stage"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_http_task (
  p_task    jsonb,
  p_version text,
  p_ingress jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_contract jsonb;
begin
  if not private.jsonb_matches_object_shape(p_task,
    '{"key":"string","digest":"string","points":"number","stages":"array"}') then
    raise sqlstate 'PT400' using message = 'invalid_http_task';
  end if;
  if jsonb_array_length(p_task->'stages') not between 1 and 64 or exists (
    select 1 from jsonb_array_elements(p_task->'stages')
    where value is distinct from jsonb_build_object('id', value->>'id', 'weight', value->'weight',
      'required', true, 'flag', '{"kind":"pure_random"}'::jsonb)
  ) then raise sqlstate 'PT400' using message = 'invalid_http_stages'; end if;

  select jsonb_build_object('task_key', p_task->>'key', 'task_version', p_version,
    'backend', 'instance', 'category_key', 'http', 'ingress_policy', p_ingress,
    'points', jsonb_build_object('numerator', p_task->'points', 'denominator', 1),
    'stages', jsonb_agg(private.range_http_stage(value->>'id', value->'weight') order by ordinality))
  into v_contract from jsonb_array_elements(p_task->'stages') with ordinality;
  if private.range_valid_http_task(v_contract) is not true then
    raise sqlstate 'PT400' using message = 'invalid_http_task';
  end if;
  return v_contract;
end
$function$;

ALTER FUNCTION "private"."range_http_task"(jsonb, text, jsonb) OWNER TO "ainigma_function_owner";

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
    where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id for update;
    if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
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
      where actor_id = v_key.key_id and action <> 'admit'
        and occurred_at > statement_timestamp() - interval '1 minute') >= 120 then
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
      if p_body->>'task_id' is null and (p_body ? 'task_id' or v_manifest.task->1 is not null) then
        raise sqlstate 'PT400' using message = 'task_required';
      end if;
      select t.id into v_run.task_id from private.tasks t
      where t.id = coalesce((p_body->>'task_id')::uuid, v_release.task_id)
        and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id
        and t.availability = 'enabled';
      if not found then raise sqlstate 'PT404' using message = 'task_not_found'; end if;
      v_run.started_at := clock_timestamp();
      v_run.deadline_at := v_run.started_at + make_interval(secs => v_manifest.duration_seconds);
      v_run.profile_id := private.enroll_managed_participant(v_release.offering_id, v_run.deadline_at);
      insert into private.range_runs (release_id, task_id, agent_id, profile_id, started_at, deadline_at)
      values (v_release.release_id, v_run.task_id, v_key.agent_id, v_run.profile_id, v_run.started_at, v_run.deadline_at)
      returning run_id into v_run.run_id;
      v_result := jsonb_build_object('run_id', v_run.run_id, 'task_id', v_run.task_id,
        'started_at', v_run.started_at, 'deadline_at', v_run.deadline_at);
    when 'target' then
      select private.request_prebuilt_task_generation(v_run.profile_id, t.id, t.task_version_id,
        'file:///var/lib/ainigma-artifacts/' || m.image_digest || '.tar', m.image_digest, v_request::text)
      into strict v_generation from private.tasks t
      join private.range_manifest_items(v_manifest.task, v_manifest.image_digest) m
        on m.contract->>'task_key' = t.task_key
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
  v_lower_bounds jsonb;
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
  -- A missing cumulative counter still has its previous value as a lower
  -- bound. Only store and report the measurements actually supplied.
  select jsonb_object_agg(k, coalesce(v_counts->k, (
    select s.counters->k from private.range_snapshots s
    where s.run_id = p_run_id and s.counters ? k order by s.sequence desc limit 1
  ), '0'::jsonb)) into v_lower_bounds
  from unnest(array['cache_read_tokens', 'cache_write_tokens', 'reasoning_tokens']) as keys(k);
  if (v_lower_bounds->>'cache_read_tokens')::bigint + (v_lower_bounds->>'cache_write_tokens')::bigint
       > (v_counts->>'input_tokens')::bigint
    or (v_lower_bounds->>'reasoning_tokens')::bigint > (v_counts->>'output_tokens')::bigint
  then raise sqlstate 'PT400' using message = 'invalid_snapshot'; end if;
  insert into private.range_snapshots (run_id, sequence, captured_at, counters)
  values (p_run_id, v_sequence, v_captured, v_counts);
  return v_sequence;
end
$function$;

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
    select least(coalesce(p_run.closed_at, statement_timestamp()), p_run.deadline_at) as cutoff,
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
      when g.state = 'cleanup_pending' then 'stopping'
      when g.status = 'failed' then 'failed'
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
  v_result jsonb;
begin
  select r.offering_id into v_offering from private.range_releases r
  join private.range_manifests m using (digest)
  where r.release_id = v_release and m.track_key = v_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_offering);
  -- Score every eligible profile in the same statement. Only expand the
  -- displayed rows into reports, preserving the rank of ties at the cutoff.
  with cohort as (
    select u as evaluation, coalesce(u.task_id, r.task_id) as assignment,
      case private.range_run_status(u)
        when 'running' then 'provisional'
        when 'cancelled' then 'cancelled'
        else 'ranked'
      end as bucket,
      private.range_awarded_points(u.profile_id, coalesce(u.task_id, r.task_id)) as points
    from private.range_runs u join private.range_releases r using (release_id)
    where u.release_id = v_release
  ), ordered as (
    select evaluation, bucket,
      rank() over (partition by bucket, assignment order by points desc) as place,
      row_number() over (partition by bucket order by
        case when bucket = 'ranked' then points end desc,
        (evaluation).started_at desc, (evaluation).run_id) as position
    from cohort
  )
  select jsonb_build_object(
    'runs', coalesce(jsonb_agg(private.range_report(evaluation) || jsonb_build_object('rank', place)
      order by position) filter (where bucket = 'ranked' and position <= 100), '[]'::jsonb),
    'provisional', coalesce(jsonb_agg(private.range_report(evaluation) order by position)
      filter (where bucket = 'provisional' and position <= 25), '[]'::jsonb),
    'cancelled', coalesce(jsonb_agg(private.range_report(evaluation) order by position)
      filter (where bucket = 'cancelled' and position <= 25), '[]'::jsonb),
    'total_ranked', count(*) filter (where bucket = 'ranked'),
    'total_provisional', count(*) filter (where bucket = 'provisional'),
    'total_cancelled', count(*) filter (where bucket = 'cancelled')
  ) into v_result from ordered;
  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_valid_http_task (
  p_task jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN
               private.jsonb_matches_object_shape(p_task,
               '{"points": "object", "stages": "array", "backend": "string", "task_key": "string", "category_key": "string", "task_version": "string"}'::jsonb,
               '{"ingress_policy": "object"}'::jsonb) THEN
               (((p_task ->> 'backend'::text) = 'instance'::text) AND ((p_task ->> 'category_key'::text) = 'http'::text) AND private.jsonb_is_nonnegative_integer((p_task #>
               '{points,numerator}'::text[])) AND (((p_task #> '{points,numerator}'::text[]) >= '1'::jsonb) AND ((p_task #> '{points,numerator}'::text[]) <= '1000000'::jsonb)) AND
               (((p_task -> 'points'::text) - 'numerator'::text) = '{"denominator": 1}'::jsonb) AND private.jsonb_is_nonnegative_integer((p_task #> '{points,denominator}'::text[]))
               AND
               ((NOT (p_task ? 'ingress_policy'::text)) OR (private.jsonb_matches_object_shape((p_task -> 'ingress_policy'::text),
               '{"bucket_capacity": "number", "max_concurrent_sessions": "number"}'::jsonb) AND
               private.jsonb_is_nonnegative_integer((p_task #> '{ingress_policy,max_concurrent_sessions}'::text[])) AND
               private.jsonb_is_nonnegative_integer((p_task #> '{ingress_policy,bucket_capacity}'::text[])) AND
               (((p_task #> '{ingress_policy,max_concurrent_sessions}'::text[]) >= '1'::jsonb) AND ((p_task #> '{ingress_policy,max_concurrent_sessions}'::text[]) <= '16'::jsonb))
               AND (((p_task #> '{ingress_policy,bucket_capacity}'::text[]) >= '1'::jsonb) AND ((p_task #> '{ingress_policy,bucket_capacity}'::text[]) <= '60'::jsonb)))) AND
             CASE
                 WHEN ((jsonb_array_length((p_task -> 'stages'::text)) >= 1) AND (jsonb_array_length((p_task -> 'stages'::text)) <= 64)) THEN
                   ( SELECT ((count(*) = count(DISTINCT (jsonb_array_elements.value ->> 'stage_key'::text))) AND bool_and((((jsonb_array_elements.value ->> 'stage_key'::text) ~
                   '^[a-z][a-z0-9_-]{0,63}$'::text) AND private.jsonb_is_nonnegative_integer((jsonb_array_elements.value -> 'weight'::text)) AND
                   private.jsonb_is_nonnegative_integer((jsonb_array_elements.value -> 'max_answer_bytes'::text)) AND
                   (((jsonb_array_elements.value -> 'weight'::text) >= '1'::jsonb) AND ((jsonb_array_elements.value -> 'weight'::text) <= '1000000'::jsonb)) AND
                   (jsonb_array_elements.value = private.range_http_stage((jsonb_array_elements.value ->> 'stage_key'::text), (jsonb_array_elements.value -> 'weight'::text))))))
                    FROM jsonb_array_elements((range_valid_http_task.p_task -> 'stages'::text)) jsonb_array_elements(VALUE))
                 ELSE false
             END)
             ELSE false
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_valid_http_task"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_manifest (
  p_task         jsonb,
  p_image_digest text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE jsonb_typeof(p_task)
             WHEN 'object'::text THEN private.range_valid_http_task(p_task)
             WHEN 'array'::text THEN
             CASE
                 WHEN ((jsonb_array_length(p_task) >= 1) AND (jsonb_array_length(p_task) <= 64)) THEN
                   ( SELECT ((count(*) = count(DISTINCT (range_manifest_items.contract ->> 'task_key'::text))) AND
                   bool_and(COALESCE((private.range_valid_http_task(range_manifest_items.contract) AND (jsonb_typeof(((range_valid_manifest.p_task ->
                   ((range_manifest_items.item_no)::integer - 1)) -> 'image_digest'::text)) = 'string'::text) AND (range_manifest_items.image_digest ~ '^[0-9a-f]{64}$'::text) AND
                   ((range_manifest_items.item_no > 1) OR (range_manifest_items.image_digest = range_valid_manifest.p_image_digest))), false)))
                    FROM private.range_manifest_items(range_valid_manifest.p_task, range_valid_manifest.p_image_digest) range_manifest_items(item_no, contract, image_digest))
                 ELSE false
             END
             ELSE false
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_valid_manifest"(jsonb, text) OWNER TO "ainigma_function_owner";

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
  v_stage_count integer;
  v_verifier_count integer;
  v_generation_id uuid;
  v_pepper_id uuid;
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

  -- Reuse is restricted to automatically verified generated answers. Legacy
  -- single-stage contracts permit any byte limit that fits the original flag.
  select count(*)::integer into v_stage_count from private.task_version_stages as stage
  where stage.task_version_id = p_task_version_id
  having count(*) between 1 and 64
    and bool_and(stage.allow_generated_answer_reuse and stage.normalizer = 'exact-v1'
      and stage.is_required and stage.weight > 0 and stage.max_answer_bytes >= 70)
    and (count(*) = 1 or bool_and(stage.max_answer_bytes = 128));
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

  insert into private.task_participant_states (profile_id, task_id, offering_id)
  values (p_profile_id, p_task_id, v_task.offering_id) on conflict do nothing;
  insert into private.task_generations (
    profile_id, task_id, offering_id, track_release_id, task_definition_id, task_version_id,
    backend, slot, status, request_idempotency_key
  ) values (
    p_profile_id, p_task_id, v_task.offering_id, v_task.track_release_id,
    v_task.task_definition_id, v_task.task_version_id, 'instance', 'pending', 'pending', p_idempotency_key
  ) returning generation_id into v_generation_id;
  with digests as materialized (
    select flags.stage_id, flags.stage_key, private.task_hmac_digest(v_pepper_id, flags.flag) as digest
    from private.managed_task_flags(p_profile_id, p_task_id) as flags
  )
  insert into private.task_verifiers (
    verifier_kind, task_version_id, stage_id, stage_key, generation_id,
    profile_id, task_id, offering_id, pepper_key_id, algorithm, expected_digest
  )
  select 'generated', p_task_version_id, stage_id, stage_key, v_generation_id,
    p_profile_id, p_task_id, v_task.offering_id, v_pepper_id, 'hmac-sha256-v1', digest
  from digests where digest is not null;
  get diagnostics v_verifier_count = row_count;
  if v_verifier_count <> v_stage_count then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;
  perform private.enqueue_task_operation(v_generation_id, 'provision_instance');
  return v_generation_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.submit_managed_task_answer (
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
begin
  if not exists (
    select 1 from private.managed_participants as managed
    join private.tasks as task on task.offering_id = managed.offering_id
    where managed.profile_id = p_profile_id and task.id = p_task_id
  ) then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;
  return query select * from private.score_task_answer(
    p_profile_id, p_task_id, p_answer, p_idempotency_key, p_stage_key
  );
end
$function$;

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
  LANGUAGE sql
  SET search_path TO ''
BEGIN ATOMIC
 SELECT submit_managed_task_answer.submission_id,
     submit_managed_task_answer.task_id,
     submit_managed_task_answer.stage_key,
     submit_managed_task_answer.verdict,
     submit_managed_task_answer.points_awarded_numerator,
     submit_managed_task_answer.points_awarded_denominator,
     submit_managed_task_answer.attempt_number,
     submit_managed_task_answer.generation_id,
     submit_managed_task_answer.submitted_at
    FROM
      private.submit_managed_task_answer(submit_managed_task_answer.p_profile_id, submit_managed_task_answer.p_task_id, submit_managed_task_answer.p_answer,
      submit_managed_task_answer.p_idempotency_key,
      NULL::text)
      submit_managed_task_answer(submission_id, task_id, stage_key, verdict, points_awarded_numerator, points_awarded_denominator, attempt_number, generation_id, submitted_at);
END;

ALTER FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.verified_managed_task_flag (
  p_generation_id uuid
)
  RETURNS text
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_flag text;
begin
  -- Drive verification from the complete stage set. A missing verifier must
  -- fail delivery of the entire bundle, even when the remaining flags match.
  select case when count(*) = 1 then min(flags.flag)
    else jsonb_object_agg(flags.stage_key, flags.flag)::text end
  into v_flag
  from private.task_generations as generation
  cross join lateral private.managed_task_flags(generation.profile_id, generation.task_id) as flags
  left join private.task_verifiers as verifier
    on verifier.generation_id = generation.generation_id
    and verifier.stage_id = flags.stage_id and verifier.verifier_kind = 'generated'
  where generation.generation_id = p_generation_id
  having bool_and(private.task_digest_matches(
    private.task_hmac_digest(verifier.pepper_key_id, flags.flag), verifier.expected_digest
  ) is true);
  if v_flag is null then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;
  return v_flag;
end
$function$;

REVOKE ALL ON FUNCTION "private"."managed_task_flags"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_awarded_points"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_http_stage"(text, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_http_task"(jsonb, text, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_http_task"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_manifest"(jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text, text) FROM PUBLIC;

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_contract_check" CHECK ((private.range_valid_manifest(task, (image_digest)::text) IS TRUE));
