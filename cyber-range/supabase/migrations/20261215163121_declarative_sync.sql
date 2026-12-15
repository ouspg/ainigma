SET local check_function_bodies = off;

ALTER TABLE "private"."range_evaluation_trials"
  DROP CONSTRAINT "range_evaluation_trials_check1";

ALTER TABLE "private"."range_evaluation_trials"
  ADD COLUMN "claim_key_id" uuid;

CREATE OR REPLACE FUNCTION private.range_evaluation_claim (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  -- The same agent lock covers key rotation, concurrent claims and ordinary starts.
  v_key private.range_keys := private.range_key(p_credential);
  v_request uuid;
  v_trial private.range_evaluation_trials;
  v_candidate record;
  v_release private.range_releases;
  v_manifest private.range_manifests;
  v_run private.range_runs;
  v_skip_releases uuid[] := '{}';
  v_skip_tasks uuid[] := '{}';
  v_code text;
  v_error text;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"request_id":"string"}')
    or not pg_input_is_valid(p_body->>'request_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_claim'; end if;
  v_request := (p_body->>'request_id')::uuid;
  select * into v_trial from private.range_evaluation_trials
  where agent_id = v_key.agent_id and claim_id = v_request;
  if found then
    -- A late retry cannot consume a second trial or restart a closed one.
    if not private.range_key_can_access_run(v_trial.run_id, v_key.key_id) then
      return '{"trial":null}'::jsonb;
    end if;
    return jsonb_build_object('trial', private.range_live_trial(v_key.agent_id, v_trial.run_id));
  end if;
  if exists (
    select from private.range_runs r join private.range_evaluation_trials t using (run_id)
    where r.agent_id = v_key.agent_id and r.status = 'running' and r.deadline_at > clock_timestamp()
  ) then return '{"trial":null}'::jsonb; end if;

  -- Recheck the delegation at execution time. Look past one full 100-trial
  -- plan, making at most eight distinct admission attempts. Leave unavailable
  -- work queued and preserve the original error when nothing can start.
  for v_candidate in
    select t as trial, r.release_id,
      (e.configurations->t.configuration_index->>'timeout_seconds')::integer as timeout_seconds
    from private.range_evaluation_trials t
    join private.range_evaluations e using (evaluation_id, agent_id)
    join private.range_agents a using (agent_id)
    join private.range_operators o using (user_id, entitlement_version, track_key)
    join private.range_releases r using (release_id)
    join private.range_manifests m using (digest, track_key)
    join public.offering_memberships s using (offering_id)
    join private.auth_user_links l using (profile_id)
    where t.agent_id = v_key.agent_id and t.run_id is null and e.cancelled_at is null
      and o.enabled and l.auth_user_id = e.user_id and s.status = 'active' and s.role in ('owner', 'staff')
    order by t.trial_id limit 101 for no key update of e for share of s
  loop
    v_trial := v_candidate.trial;
    continue when v_candidate.release_id = any(v_skip_releases) or v_trial.task_id = any(v_skip_tasks);
    select * into strict v_release from private.range_releases where release_id = v_candidate.release_id;
    select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
    begin
      v_run := private.range_begin_run(v_key.agent_id, v_release, v_manifest,
        jsonb_build_object('task_id', v_trial.task_id), v_candidate.timeout_seconds);
    exception when sqlstate 'PT404' or sqlstate 'PT409' or sqlstate 'PT503' then
      if (sqlstate, sqlerrm) in (('PT409','builder_registration_required'), ('PT404','offering_not_found')) then
        v_skip_releases := array_append(v_skip_releases, v_release.release_id);
      elsif (sqlstate, sqlerrm) in (('PT404','task_not_found'), ('PT503','range_workers_unavailable')) then
        v_skip_tasks := array_append(v_skip_tasks, v_trial.task_id);
      else
        raise;
      end if;
      v_code := coalesce(v_code, sqlstate);
      v_error := coalesce(v_error, sqlerrm);
      exit when cardinality(v_skip_releases) + cardinality(v_skip_tasks) >= 8;
      continue;
    end;
    update private.range_evaluation_trials
      set run_id = v_run.run_id, claim_id = v_request, claim_key_id = v_key.key_id
    where trial_id = v_trial.trial_id;
    insert into private.range_audit (action, actor_id, resource_id)
    values ('start', v_key.key_id, v_run.run_id);
    return jsonb_build_object('trial', private.range_live_trial(v_key.agent_id, v_run.run_id));
  end loop;
  if v_code is not null then raise exception using errcode = v_code, message = v_error; end if;
  return '{"trial":null}'::jsonb;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_evaluation_create (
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
  v_agent uuid;
  v_id uuid := private.range_find_evaluation(v_operator, p_body);
  v_release private.range_releases;
  v_duration integer;
  v_configs jsonb := p_body->'configurations';
  v_tasks uuid[];
begin
  if v_id is not null then return jsonb_build_object('evaluation_id', v_id); end if;
  if not private.jsonb_matches_object_shape(p_body,
      '{"request_id":"string","agent_id":"string","release_id":"string","task_ids":"array","configurations":"array"}')
    or not pg_input_is_valid(p_body->>'agent_id', 'uuid')
    or not pg_input_is_valid(p_body->>'release_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_evaluation'; end if;
  if jsonb_array_length(p_body->'task_ids') not between 1 and 64
    or jsonb_array_length(v_configs) not between 1 and 8
    or exists (select from jsonb_array_elements(p_body->'task_ids')
      where jsonb_typeof(value) <> 'string' or not pg_input_is_valid(value#>>'{}', 'uuid'))
  then raise sqlstate 'PT400' using message = 'invalid_evaluation'; end if;
  v_tasks := array(select value::uuid from jsonb_array_elements_text(p_body->'task_ids'));
  v_agent := (p_body->>'agent_id')::uuid;
  perform 1 from private.range_agents where agent_id = v_agent and enabled
    and track_key = v_operator.track_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  select r.* into v_release from private.range_releases r
  join private.range_manifests m using (digest)
  where r.release_id = (p_body->>'release_id')::uuid and m.track_key = v_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);

  select duration_seconds into strict v_duration from private.range_manifests where digest = v_release.digest;
  if (select count(distinct value) from jsonb_array_elements(v_configs)) <> jsonb_array_length(v_configs)
    or exists (
      select from jsonb_array_elements(v_configs)
      where not private.jsonb_matches_object_shape(value,
        '{"provider":"string","model":"string","harness":"string","repetitions":"number","timeout_seconds":"number"}',
        '{"effort":"string"}')
        or value->>'provider' !~ '^[a-z0-9][a-z0-9._-]{0,63}$'
        or value->>'harness' !~ '^[a-z0-9][a-z0-9._-]{0,63}$'
        or value->>'model' !~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$'
        or (value ? 'effort' and coalesce(value->>'effort', '') !~ '^[a-z0-9][a-z0-9_-]{0,31}$')
        or not private.jsonb_is_nonnegative_integer(value->'repetitions')
        or value->'repetitions' not between '1'::jsonb and '20'::jsonb
        or not private.jsonb_is_nonnegative_integer(value->'timeout_seconds')
        or value->'timeout_seconds' not between '1'::jsonb and to_jsonb(v_duration)
    ) then raise sqlstate 'PT400' using message = 'invalid_configuration'; end if;
  if (select sum((value->>'repetitions')::integer) from jsonb_array_elements(v_configs))
        * cardinality(v_tasks) > 100
    or (select count(distinct task_id) from unnest(v_tasks) t(task_id)) <> cardinality(v_tasks)
  then raise sqlstate 'PT400' using message = 'invalid_evaluation'; end if;
  if (select count(*) from private.tasks t where t.id = any(v_tasks) and t.availability = 'enabled'
    and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id) <> cardinality(v_tasks)
  then raise sqlstate 'PT404' using message = 'task_not_found'; end if;

  insert into private.range_evaluations (user_id, entitlement_version, request_id, fingerprint,
    agent_id, release_id, configurations)
  values (v_operator.user_id, v_operator.entitlement_version, (p_body->>'request_id')::uuid, private.range_hash(p_body::text),
    v_agent, v_release.release_id, v_configs)
  returning evaluation_id into v_id;
  insert into private.range_evaluation_trials (evaluation_id, agent_id, configuration_index, task_id, repetition)
  select v_id, v_agent, config.ordinality - 1, task.id, rep
  from jsonb_array_elements(v_configs) with ordinality as config
  cross join unnest(v_tasks) with ordinality as task(id, ordinal)
  cross join generate_series(1, (config.value->>'repetitions')::integer) rep
  order by config.ordinality, task.ordinal, rep;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('evaluation_create', v_operator.user_id, v_id);
  return jsonb_build_object('evaluation_id', v_id);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_evaluation_inference (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_run uuid;
  v_trial jsonb;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"run_id":"string","owner_id":"string"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
    or not pg_input_is_valid(p_body->>'owner_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_run'; end if;
  select r.run_id into v_run
  from private.range_evaluation_trials t join private.range_evaluations e using (evaluation_id, agent_id)
  join private.range_runs r using (run_id, agent_id, release_id, task_id)
  join private.range_operators o using (user_id, entitlement_version)
  join private.range_releases rel on rel.release_id = r.release_id
  join public.offering_memberships s on s.offering_id = rel.offering_id
  join private.auth_user_links l on l.profile_id = s.profile_id
  where r.run_id = (p_body->>'run_id')::uuid and r.agent_id = v_key.agent_id
    and private.range_key_can_access_run(r.run_id, v_key.key_id)
    and e.user_id = (p_body->>'owner_id')::uuid and e.cancelled_at is null
    and o.enabled and l.auth_user_id = e.user_id and s.status = 'active' and s.role in ('owner', 'staff')
    and t.inference_requested_at is null
    and e.configurations->t.configuration_index->>'provider' like 'compatible-_%'
  for update of r for share of s;
  if found then
    v_trial := private.range_live_trial(v_key.agent_id, v_run);
    if v_trial is not null then
      update private.range_evaluation_trials set inference_requested_at = clock_timestamp() where run_id = v_run;
      insert into private.range_audit (action, actor_id, resource_id)
      values ('evaluation_inference', v_key.key_id, v_run);
    end if;
  end if;
  return jsonb_build_object('trial', v_trial);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_evaluation_list (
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
  v_page jsonb;
  v_after uuid;
  v_created timestamptz;
  v_next uuid;
begin
  if not private.jsonb_matches_object_shape(p_body, '{}', '{"after":"string"}') then
    raise sqlstate 'PT400' using message = 'invalid_evaluation';
  end if;
  if p_body->>'after' is not null then
    v_after := private.range_owned_evaluation(v_operator, jsonb_build_object('evaluation_id', p_body->'after'));
    select created_at into strict v_created from private.range_evaluations where evaluation_id = v_after;
  end if;
  select jsonb_agg(private.range_evaluation_summary(plan) order by (plan).created_at desc, (plan).evaluation_id desc)
  into v_page from (
    select e as plan from private.range_evaluations e
    join private.range_releases r using (release_id)
    join private.range_manifests m using (digest)
    join public.offering_memberships s using (offering_id)
    join private.auth_user_links l using (profile_id)
    where e.user_id = v_operator.user_id and m.track_key = v_operator.track_key
      and l.auth_user_id = v_operator.user_id and s.status = 'active' and s.role in ('owner', 'staff')
      and (v_after is null or (e.created_at, e.evaluation_id) < (v_created, v_after))
    order by e.created_at desc, e.evaluation_id desc limit 31
  ) page;
  if jsonb_array_length(v_page) > 30 then
    v_next := (v_page#>>'{29,evaluation_id}')::uuid;
    v_page := v_page - 30;
  end if;
  return jsonb_build_object('evaluations', coalesce(v_page, '[]'::jsonb), 'next_after', v_next);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_evaluation_replay (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_id uuid := private.range_find_evaluation(private.range_operator(p_credential), p_body);
begin
  if v_id is null then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  return jsonb_build_object('evaluation_id', v_id);
end
$function$;

ALTER FUNCTION "private"."range_evaluation_replay"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_find_evaluation (
  p_operator private.range_operators,
  p_body     jsonb
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_request uuid;
  v_plan private.range_evaluations;
begin
  if jsonb_typeof(p_body->'request_id') is distinct from 'string'
    or not pg_input_is_valid(p_body->>'request_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_evaluation'; end if;
  v_request := (p_body->>'request_id')::uuid;
  perform pg_advisory_xact_lock(hashtextextended('evaluation:' || p_operator.user_id || ':' || v_request, 0));
  select * into v_plan from private.range_evaluations
  where user_id = p_operator.user_id and request_id = v_request;
  if not found then return null; end if;
  perform private.range_owned_evaluation(p_operator, jsonb_build_object('evaluation_id', v_plan.evaluation_id));
  if v_plan.fingerprint <> private.range_hash(p_body::text) then
    raise sqlstate 'PT409' using message = 'request_conflict';
  end if;
  return v_plan.evaluation_id;
end
$function$;

ALTER FUNCTION "private"."range_find_evaluation"(private.range_operators, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_key_can_access_run (
  p_run_id uuid,
  p_key_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (NOT (EXISTS ( SELECT
            FROM private.range_evaluation_trials t
           WHERE ((t.run_id = range_key_can_access_run.p_run_id) AND (COALESCE(t.claim_key_id, ( SELECT a.actor_id
                    FROM private.range_audit a
                   WHERE ((a.resource_id = t.run_id) AND (a.action = 'start'::text)))) IS DISTINCT FROM range_key_can_access_run.p_key_id)))));
END;

ALTER FUNCTION "private"."range_key_can_access_run"(uuid, uuid) OWNER TO "ainigma_function_owner";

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
  v_key private.range_keys;
  v_result jsonb;
begin
  if left(p_credential, 3) = 'rs_' then
    v_release := private.range_run_release(private.range_operator(p_credential), p_body);
  else
    v_key := private.range_key(p_credential);
  end if;
  -- Read status and metrics in the same snapshot, including during closure.
  select private.range_report(u) into v_result from private.range_runs u
  where u.run_id = v_run_id and (u.release_id = v_release or
    (u.agent_id = v_key.agent_id and private.range_key_can_access_run(u.run_id, v_key.key_id)));
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  return v_result;
end
$function$;

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_check1" CHECK (((claim_key_id IS NULL) OR (run_id IS NOT NULL)));

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_check2" CHECK (((inference_requested_at IS NULL) OR (run_id IS NOT NULL)));

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_claim_key_id_fkey" FOREIGN KEY (claim_key_id) REFERENCES private.range_keys(key_id);

REVOKE ALL ON FUNCTION "private"."range_evaluation_replay"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_replay"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_find_evaluation"(private.range_operators, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_key_can_access_run"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ("claim_key_id") ON TABLE "private"."range_evaluation_trials" FROM "ainigma_function_owner";

GRANT UPDATE ("claim_key_id") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";
