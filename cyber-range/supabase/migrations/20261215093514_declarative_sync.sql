SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_activity (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_events jsonb;
begin
  perform private.range_run_release(private.range_operator(p_credential), p_body);
  select jsonb_agg(jsonb_build_object(
    'occurred_at', occurred_at,
    'action', case action when 'operator_cancelled' then 'cancelled' else action end,
    'actor', case action when 'operator_cancelled' then 'operator' when 'expired' then 'system' else 'agent' end
  ) order by occurred_at desc, event_id desc) into v_events
  from (
    select occurred_at, event_id, action from private.range_audit
    where resource_id = (p_body->>'run_id')::uuid
      and action in ('start', 'target', 'issue_target', 'submit', 'snapshot',
                     'completed', 'cancelled', 'operator_cancelled', 'expired')
    order by occurred_at desc, event_id desc limit 50
  ) recent;
  return jsonb_build_object('events', coalesce(v_events, '[]'::jsonb));
end
$function$;

ALTER FUNCTION "private"."range_activity"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_cancel (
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
  v_release uuid := private.range_run_release(v_operator, p_body);
  v_run private.range_runs;
begin
  select * into strict v_run from private.range_runs
  where run_id = (p_body->>'run_id')::uuid and release_id = v_release for update;
  if v_run.status = 'running' and clock_timestamp() < v_run.deadline_at then
    perform private.range_finish(v_run, 'operator_cancelled', v_operator.user_id);
  elsif v_run.status <> 'cancelled' then
    raise sqlstate 'PT409' using message = 'run_closed';
  end if;
  return jsonb_build_object('run_id', v_run.run_id, 'status', 'cancelled');
end
$function$;

ALTER FUNCTION "private"."range_cancel"(text, jsonb) OWNER TO "ainigma_function_owner";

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
  -- Keep the audit action distinct even if a key and a user share a UUID.
  v_status text := case p_outcome when 'operator_cancelled' then 'cancelled' else p_outcome end;
begin
  select offering_id into strict v_offering from private.range_releases where release_id = p_run.release_id;
  perform private.close_managed_participant(v_offering, p_run.profile_id);
  v_now := clock_timestamp();
  if (v_now >= p_run.deadline_at) <> (p_outcome = 'expired') then
    if p_outcome = 'operator_cancelled' then raise sqlstate 'PT409' using message = 'run_closed'; end if;
    raise sqlstate 'PT410' using message = 'run_closed';
  end if;
  update private.range_runs set status = v_status, closed_at = least(v_now, deadline_at)
  where run_id = p_run.run_id and status = 'running';
  if not found then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  delete from private.range_target_tokens where run_id = p_run.run_id;
  insert into private.range_audit (action, actor_id, resource_id) values (p_outcome, p_actor, p_run.run_id);
end
$function$;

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
  v_run_id uuid := (p_body->>'run_id')::uuid;
  v_release uuid;
  v_agent_id uuid;
  v_result jsonb;
begin
  if left(p_credential, 3) = 'rs_' then
    v_release := private.range_run_release(private.range_operator(p_credential), p_body);
  else
    v_agent_id := (private.range_key(p_credential)).agent_id;
  end if;
  -- Read status and metrics in the same snapshot, including during closure.
  select private.range_report(u) into v_result from private.range_runs u
  where u.run_id = v_run_id and (u.agent_id = v_agent_id or u.release_id = v_release);
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_run_release (
  p_operator private.range_operators,
  p_body     jsonb
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_release uuid;
  v_offering uuid;
begin
  if jsonb_typeof(p_body->'run_id') is distinct from 'string'
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
    or p_body <> jsonb_build_object('run_id', p_body->'run_id') then
    raise sqlstate 'PT400' using message = 'invalid_run';
  end if;
  select r.release_id, r.offering_id into v_release, v_offering from private.range_runs u
  join private.range_releases r using (release_id)
  join private.range_manifests m using (digest)
  where u.run_id = (p_body->>'run_id')::uuid and m.track_key = p_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  perform private.range_require_staff(p_operator.user_id, v_offering);
  return v_release;
end
$function$;

ALTER FUNCTION "private"."range_run_release"(private.range_operators, jsonb) OWNER TO "ainigma_function_owner";

CREATE INDEX range_audit_activity_idx ON private.range_audit USING btree (resource_id, occurred_at DESC, event_id DESC)
  WHERE (action <> 'admit'::text);

REVOKE ALL ON FUNCTION "private"."range_activity"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_activity"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_cancel"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_cancel"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_run_release"(private.range_operators, jsonb) FROM PUBLIC;
