SET local check_function_bodies = off;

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

CREATE OR REPLACE FUNCTION private.range_workflow_task (
  p_key     text,
  p_version text
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (private.range_fixture_task(p_key, p_version) || '{"ingress_policy": {"bucket_capacity": 12, "max_concurrent_sessions": 4}}'::jsonb);
END;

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
                   ((range_manifest_items.contract = private.range_fixture_task((range_manifest_items.contract ->> 'task_key'::text), (range_manifest_items.contract ->>
                   'task_version'::text))) OR
                   (range_manifest_items.contract = private.range_workflow_task((range_manifest_items.contract ->> 'task_key'::text), (range_manifest_items.contract ->>
                   'task_version'::text)))) AND
                   (jsonb_typeof(((range_valid_manifest.p_task -> ((range_manifest_items.item_no)::integer - 1)) -> 'image_digest'::text)) = 'string'::text) AND
                   (range_manifest_items.image_digest ~ '^[0-9a-f]{64}$'::text) AND
                   ((range_manifest_items.item_no > 1) OR (range_manifest_items.image_digest = range_valid_manifest.p_image_digest))), false)))
                    FROM private.range_manifest_items(range_valid_manifest.p_task, range_valid_manifest.p_image_digest) range_manifest_items(item_no, contract, image_digest))
                 ELSE false
             END
             ELSE false
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_workflow_task"(text, text) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."range_workflow_task"(text, text) FROM PUBLIC;
