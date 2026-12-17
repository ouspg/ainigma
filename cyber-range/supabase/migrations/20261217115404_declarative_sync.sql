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
    where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id for update;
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
        and occurred_at > statement_timestamp() - interval '1 minute') >= 120 then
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
