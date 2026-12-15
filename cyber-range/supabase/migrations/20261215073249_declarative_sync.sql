SET local check_function_bodies = off;

ALTER TABLE "private"."range_manifests"
  DROP CONSTRAINT "range_manifests_task_check";

ALTER TABLE "private"."range_runs"
  ADD COLUMN "task_id" uuid;

CREATE OR REPLACE FUNCTION private.range_manifest_items (
  p_task         jsonb,
  p_image_digest text
)
  RETURNS TABLE (
    item_no      bigint,
    contract     jsonb,
    image_digest text
  )
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT item.ordinality,
     (item.value - 'image_digest'::text),
     (item.value ->> 'image_digest'::text)
    FROM jsonb_array_elements(
         CASE
             WHEN (jsonb_typeof(range_manifest_items.p_task) = 'array'::text) THEN range_manifest_items.p_task
             ELSE jsonb_build_array((range_manifest_items.p_task || jsonb_build_object('image_digest', range_manifest_items.p_image_digest)))
         END) WITH ORDINALITY item(VALUE, ordinality);
END;

ALTER FUNCTION "private"."range_manifest_items"(jsonb, text) OWNER TO "ainigma_function_owner";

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
      if p_body->>'task_id' is null
        and v_manifest.task->1 is not null then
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
    when 'issue_target' then
      v_token := 'rt_' || encode(extensions.gen_random_bytes(32), 'hex');
      v_expires := least(clock_timestamp() + interval '2 minutes', v_run.deadline_at, v_key.expires_at);
      insert into private.range_target_tokens (run_id, key_id, verifier, expires_at)
      values (v_run.run_id, v_key.key_id, private.range_hash(v_token), v_expires)
      on conflict (run_id, key_id) do update set verifier = excluded.verifier, expires_at = excluded.expires_at;
      v_result := jsonb_build_object('token', v_token, 'expires_at', v_expires);
    when 'submit' then
      select * into strict v_score from private.submit_managed_task_answer(v_run.profile_id,
        v_run.task_id, p_body->>'answer', v_request::text);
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
  v_tasks jsonb;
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
    -- Bind immutable runtime inputs when core registers the version, before
    -- any participant can race to be the first to provision an image.
    select jsonb_agg(contract || jsonb_build_object('content_digest',
      encode(private.range_hash(jsonb_build_array(contract, image_digest, v_manifest.policy)::text), 'hex'))
      order by item_no)
    into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest);
    perform private.publish_task_release(v_route, v_release.release_id, v_tasks, null);
    select id into strict v_release.task_id from private.tasks
    where offering_id = v_release.offering_id and task_key = v_tasks->0->>'task_key';
    insert into private.range_releases (release_id, digest, offering_id, task_id)
    values (v_release.release_id, v_manifest.digest, v_release.offering_id, v_release.task_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('publish', v_operator.user_id, v_release.release_id);
  end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);
  select route_key into strict v_route from public.offerings where id = v_release.offering_id;
  select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key) order by item_no)
  into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest) m
  join private.tasks t on t.task_key = m.contract->>'task_key'
    and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id;
  return jsonb_build_object('release_id', v_release.release_id, 'offering_id', v_release.offering_id,
    'route_key', v_route, 'task_id', v_release.task_id, 'tasks', v_tasks);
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
  with events as materialized (
    select least(coalesce(p_run.closed_at, statement_timestamp()), p_run.deadline_at) as cutoff,
      (select min(t.requested_at) from private.task_generations t where t.profile_id = p_run.profile_id) as requested_at,
      (select min(i.ready_at) from private.task_instances i where i.profile_id = p_run.profile_id) as ready_at,
      (select min(e.created_at) from private.task_score_events e
        where e.profile_id = p_run.profile_id and e.event_kind = 'solve') as solved_at
  )
  select jsonb_build_object(
    'run_id', p_run.run_id, 'release_id', r.release_id, 'agent_id', p_run.agent_id,
    'task_id', coalesce(p_run.task_id, r.task_id),
    'agent_name', a.name, 'status', private.range_run_status(p_run), 'rank', null,
    'elapsed_ms', greatest(0, private.range_duration_ms(p_run.started_at, events.cutoff)),
    'requested_at', events.requested_at, 'ready_at', events.ready_at, 'solved_at', events.solved_at,
    'provisioning_ms', private.range_duration_ms(events.requested_at, events.ready_at),
    'time_to_solve_ms', private.range_duration_ms(events.ready_at, events.solved_at),
    'elapsed_to_solve_ms', private.range_duration_ms(p_run.started_at, events.solved_at),
    'unsolved_observation_ms', case when events.solved_at is null then
      private.range_duration_ms(events.ready_at, events.cutoff) end,
    'http_requests', (select count(*) from private.task_instances i
      join private.range_audit audit on audit.action = 'admit' and audit.resource_id = i.instance_id
      where i.profile_id = p_run.profile_id),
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
    'attempts', (select count(*) from private.task_submissions s where s.profile_id = p_run.profile_id),
    'points', private.range_points(p_run.profile_id), 'output_tokens', sample.counters->'output_tokens',
    'input_tokens', sample.counters->'input_tokens', 'cache_read_tokens', sample.counters->'cache_read_tokens',
    'uncached_input_tokens', (sample.counters->>'input_tokens')::bigint - (sample.counters->>'cache_read_tokens')::bigint,
    'cache_hit_percent', (sample.counters->>'cache_read_tokens')::numeric * 100 /
      nullif((sample.counters->>'input_tokens')::numeric, 0)
  )
  from private.range_releases r
  cross join events
  join private.range_agents a on a.agent_id = p_run.agent_id
  left join lateral (
    select t.status, i.instance_id, i.state, i.expires_at
    from private.task_generations t left join private.task_instances i using (generation_id)
    where t.profile_id = p_run.profile_id order by t.requested_at desc, i.created_at desc limit 1
  ) g on true
  left join lateral (
    select s.counters from private.range_snapshots s where s.run_id = p_run.run_id
    order by s.sequence desc limit 1
  ) sample on true
  where r.release_id = p_run.release_id;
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
      private.range_points(u.profile_id) as points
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
             WHEN 'object'::text THEN
               ((p_task = private.range_fixture_task((p_task ->> 'task_key'::text), (p_task ->> 'task_version'::text))) AND (jsonb_typeof((p_task -> 'task_key'::text)) =
               'string'::text) AND (jsonb_typeof((p_task -> 'task_version'::text)) = 'string'::text))
             WHEN 'array'::text THEN
             CASE
                 WHEN ((jsonb_array_length(p_task) >= 1) AND (jsonb_array_length(p_task) <= 13)) THEN
                   ( SELECT ((count(*) = count(DISTINCT (range_manifest_items.contract ->> 'task_key'::text))) AND bool_and(COALESCE(((jsonb_typeof((range_manifest_items.contract
                   -> 'task_key'::text)) = 'string'::text) AND (jsonb_typeof((range_manifest_items.contract -> 'task_version'::text)) = 'string'::text) AND
                   (range_manifest_items.contract = private.range_fixture_task((range_manifest_items.contract ->> 'task_key'::text), (range_manifest_items.contract ->>
                   'task_version'::text))) AND (range_manifest_items.image_digest ~ '^[0-9a-f]{64}$'::text) AND
                   ((range_manifest_items.item_no > 1) OR (range_manifest_items.image_digest = range_valid_manifest.p_image_digest))), false)))
                    FROM private.range_manifest_items(range_valid_manifest.p_task, range_valid_manifest.p_image_digest) range_manifest_items(item_no, contract, image_digest))
                 ELSE false
             END
             ELSE false
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_valid_manifest"(jsonb, text) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_task_id_fkey" FOREIGN KEY (task_id) REFERENCES private.tasks(id);

CREATE INDEX range_runs_task_idx ON private.range_runs USING btree (task_id);

REVOKE ALL ON FUNCTION "private"."range_manifest_items"(jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_manifest"(jsonb, text) FROM PUBLIC;

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_contract_check" CHECK ((private.range_valid_manifest(task, (image_digest)::text) IS TRUE));
