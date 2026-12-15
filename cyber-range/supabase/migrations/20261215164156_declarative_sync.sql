SET local check_function_bodies = off;

ALTER TABLE "private"."worker_release_registrations"
  DROP CONSTRAINT "worker_release_registrations_pkey";

CREATE TABLE "private"."managed_track_members" (
  "track_key" private.track_key NOT NULL,
  "scope_key" private.track_key NOT NULL,
  CONSTRAINT "managed_track_members_check" CHECK (((track_key)::text <> (scope_key)::text)),
  CONSTRAINT "managed_track_members_pkey" PRIMARY KEY (track_key)
);

ALTER TABLE "private"."managed_track_members"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."managed_track_members"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.builder_supports_track (
  p_labels jsonb,
  p_track  text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (p_labels ? 'source_catalog'::text) THEN ((NOT (p_labels ? 'source_track'::text)) AND (EXISTS ( SELECT
                FROM private.managed_track_members
               WHERE
                 (((managed_track_members.track_key)::text = builder_supports_track.p_track) AND ((managed_track_members.scope_key)::text = (builder_supports_track.p_labels ->>
                 'source_catalog'::text))))))
             ELSE COALESCE(((p_labels ->> 'source_track'::text) = p_track), false)
         END
  AS "coalesce";
END;

ALTER FUNCTION "private"."builder_supports_track"(jsonb, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.managed_track_allowed (
  p_scope text,
  p_track text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((p_scope = p_track) OR (EXISTS ( SELECT
            FROM private.managed_track_members
           WHERE (((managed_track_members.track_key)::text = managed_track_allowed.p_track) AND ((managed_track_members.scope_key)::text = managed_track_allowed.p_scope)))));
END;

CREATE OR REPLACE FUNCTION private.instance_worker_serves_generation (
  p_worker_host_id uuid,
  p_generation_id  uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM ((private.worker_hosts host
              JOIN private.task_generations generation ON ((generation.generation_id = instance_worker_serves_generation.p_generation_id)))
              LEFT JOIN private.managed_worker_hosts scope USING (worker_host_id))
           WHERE
             ((host.worker_host_id = instance_worker_serves_generation.p_worker_host_id) AND (host.worker_kind = 'instance_worker'::private.worker_kind) AND (generation.backend =
             'instance'::private.task_backend) AND
             (((scope.worker_host_id IS NULL) AND (host.offering_id = generation.offering_id)) OR ((host.offering_id IS NULL) AND (EXISTS ( SELECT 1
                    FROM ((private.managed_participants participant
                      JOIN public.offerings offering ON ((offering.id = participant.offering_id)))
                      JOIN private.track_releases release ON ((release.id = offering.track_release_id)))
                   WHERE
                     ((participant.offering_id = generation.offering_id) AND (participant.profile_id = generation.profile_id) AND
                     private.managed_track_allowed((scope.track_key)::text, (offering.track_key)::text) AND (offering.track_release_id = generation.track_release_id) AND
                     (release.artifact_ref ~ '^source://sha256/[0-9a-f]{64}$'::text)))))))))
  AS "exists";
END;

ALTER FUNCTION "private"."managed_track_allowed"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_begin_run (
  p_agent_id        uuid,
  p_release         private.range_releases,
  p_manifest        private.range_manifests,
  p_body            jsonb,
  p_timeout_seconds integer                 DEFAULT NULL::integer
)
  RETURNS private.range_runs
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_run private.range_runs;
  v_version uuid;
begin
  if (select count(*) from private.range_runs where agent_id = p_agent_id and status = 'running') >= 4
  then raise sqlstate 'PT429' using message = 'active_run_limit'; end if;
  if p_body->>'task_id' is null and (p_body ? 'task_id' or p_manifest.task->1 is not null) then
    raise sqlstate 'PT400' using message = 'task_required';
  end if;
  select t.id, t.task_version_id into v_run.task_id, v_version from private.tasks t
  where t.id = coalesce((p_body->>'task_id')::uuid, p_release.task_id)
    and t.offering_id = p_release.offering_id and t.track_release_id = p_release.release_id
    and t.availability = 'enabled';
  if not found then raise sqlstate 'PT404' using message = 'task_not_found'; end if;
  if not private.range_manifest_registered(p_manifest.digest, p_manifest.track_key) then
    raise sqlstate 'PT409' using message = 'builder_registration_required';
  end if;
  if not exists (
    select from private.worker_hosts h
    left join private.managed_worker_hosts scope using (worker_host_id)
    where (h.offering_id = p_release.offering_id or private.managed_track_allowed(scope.track_key, p_manifest.track_key))
      and private.worker_supports_task_version(h.worker_host_id, v_version)
      and private.worker_route_ready(h.worker_host_id)
  ) then
    raise sqlstate 'PT503' using message = 'range_workers_unavailable';
  end if;
  v_run.started_at := clock_timestamp();
  v_run.deadline_at := v_run.started_at
    + make_interval(secs => least(p_manifest.duration_seconds, p_timeout_seconds));
  v_run.profile_id := private.enroll_managed_participant(p_release.offering_id, v_run.deadline_at);
  insert into private.range_runs (release_id, task_id, agent_id, profile_id, started_at, deadline_at)
  values (p_release.release_id, v_run.task_id, p_agent_id, v_run.profile_id, v_run.started_at, v_run.deadline_at)
  returning run_id into v_run.run_id;
  return v_run;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_challenges (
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
  v_result jsonb;
begin
  if p_body is distinct from '{}'::jsonb and (
    p_body is null or not private.jsonb_matches_object_shape(p_body, '{"after":"string"}')
    or not private.valid_sha256_hex(p_body->>'after')
  ) then
    raise sqlstate 'PT400' using message = 'invalid_catalog_request';
  end if;
  with available as (
    select m.* from private.range_manifests m
    where m.digest > coalesce(p_body->>'after', '')
      and private.managed_track_allowed(v_operator.track_key, m.track_key)
      and private.range_manifest_registered(m.digest, m.track_key)
    order by m.digest limit 65
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'track_key', m.track_key,
    'manifest_digest', m.digest, 'source_revision', m.source_revision, 'duration_seconds', m.duration_seconds,
    'tasks', (select jsonb_agg(jsonb_build_object('key', value->>'task_key',
        'version', value->>'task_version', 'points', value#>'{points,numerator}', 'alias', value->>'alias')
        order by ordinality)
      from jsonb_array_elements(m.task) with ordinality)) order by m.digest), '[]'::jsonb)
  into v_result from available m;
  if jsonb_array_length(v_result) > 64 then
    return jsonb_build_object('manifests', v_result - 64, 'next_after', v_result->63->>'manifest_digest');
  end if;
  return jsonb_build_object('manifests', v_result);
end
$function$;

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
  v_skip_releases uuid[] := array[]::uuid[];
  v_skip_tasks uuid[] := array[]::uuid[];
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
    join private.range_manifests m on m.digest = r.digest and private.managed_track_allowed(o.track_key, m.track_key)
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
  where r.release_id = (p_body->>'release_id')::uuid and private.managed_track_allowed(v_operator.track_key, m.track_key);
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
    where e.user_id = v_operator.user_id and private.managed_track_allowed(v_operator.track_key, m.track_key)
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

CREATE OR REPLACE FUNCTION private.range_operator_start (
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
  v_request uuid := (p_body->>'request_id')::uuid;
  v_agent uuid := (p_body->>'agent_id')::uuid;
  v_release private.range_releases;
  v_manifest private.range_manifests;
  v_run private.range_runs;
begin
  if not private.jsonb_matches_object_shape(p_body,
      '{"request_id":"string","agent_id":"string","release_id":"string","task_id":"string"}')
    then raise sqlstate 'PT400' using message = 'invalid_start'; end if;
  perform 1 from private.range_agents where agent_id = v_agent and enabled
    and track_key = v_operator.track_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  select r.* into v_release from private.range_releases r
  join private.range_manifests m using (digest)
  where r.release_id = (p_body->>'release_id')::uuid and private.managed_track_allowed(v_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);
  perform pg_advisory_xact_lock(hashtextextended('operator-start:' || v_operator.user_id || ':' || v_request, 0));
  select u.* into v_run from private.range_operator_starts s join private.range_runs u using (run_id)
  where s.user_id = v_operator.user_id and s.request_id = v_request;
  if found then
    if (v_run.release_id, v_run.agent_id, v_run.task_id) is distinct from
        (v_release.release_id, v_agent, (p_body->>'task_id')::uuid)
      then raise sqlstate 'PT409' using message = 'request_conflict'; end if;
  else
    select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
    v_run := private.range_begin_run(v_agent, v_release, v_manifest, p_body);
    insert into private.range_operator_starts (user_id, request_id, run_id)
    values (v_operator.user_id, v_request, v_run.run_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('operator_start', v_operator.user_id, v_run.run_id);
  end if;
  return jsonb_build_object('run_id', v_run.run_id, 'task_id', v_run.task_id,
    'started_at', v_run.started_at, 'deadline_at', v_run.deadline_at);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_owned_evaluation (
  p_operator private.range_operators,
  p_body     jsonb
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_offering uuid;
  v_id uuid;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"evaluation_id":"string"}')
    or not pg_input_is_valid(p_body->>'evaluation_id', 'uuid') then
    raise sqlstate 'PT400' using message = 'invalid_evaluation';
  end if;
  select e.evaluation_id, r.offering_id into v_id, v_offering
  from private.range_evaluations e join private.range_releases r using (release_id)
  join private.range_manifests m using (digest)
  where e.evaluation_id = (p_body->>'evaluation_id')::uuid
    and e.user_id = p_operator.user_id and private.managed_track_allowed(p_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  perform private.range_require_staff(p_operator.user_id, v_offering);
  return v_id;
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
  v_existing private.range_manifests;
  v_versions bytea;
  v_release private.range_releases;
  v_route text;
  v_key text;
  v_tasks jsonb;
begin
  select * into v_manifest from private.range_manifests
  where digest = p_body->>'manifest_digest' and private.managed_track_allowed(v_operator.track_key, track_key);
  if not found then raise sqlstate 'PT404' using message = 'manifest_not_found'; end if;
  -- Serialize publications, including approvals made at two different Git
  -- revisions. A replay always returns the original offering and task IDs.
  perform private.lock_offering_key(v_manifest.track_key, 'range-publication');
  v_versions := private.range_hash(private.range_versions(v_manifest.task, v_manifest.image_digest)::text);
  select m.* into v_existing from private.range_manifests m
  join private.range_releases r using (digest)
  where m.track_key = v_manifest.track_key
    and private.range_hash(private.range_versions(m.task, m.image_digest)::text) = v_versions
  order by m.digest = v_manifest.digest desc, m.digest limit 1;
  if found then
    if v_existing.duration_seconds <> v_manifest.duration_seconds or v_existing.policy <> v_manifest.policy
      or (jsonb_typeof(v_manifest.task) = 'array' and jsonb_typeof(v_existing.task) = 'array'
        and not (v_existing.task @> v_manifest.task and v_manifest.task @> v_existing.task))
      or exists (
        select contract, image_digest from private.range_manifest_items(v_manifest.task, v_manifest.image_digest)
        except
        select contract, image_digest from private.range_manifest_items(v_existing.task, v_existing.image_digest)
      )
    then raise sqlstate 'PT409' using message = 'release_settings_or_content_conflict'; end if;
    v_manifest := v_existing;
  end if;
  v_key := 'r' || v_manifest.digest;
  select * into v_release from private.range_releases where digest = v_manifest.digest;
  if not found then
    if not private.range_manifest_registered(v_manifest.digest, v_manifest.track_key) then
      raise sqlstate 'PT409' using message = 'builder_registration_required';
    end if;
    perform private.register_track(v_manifest.track_key);
    v_release.release_id := private.register_track_release(v_manifest.track_key,
      v_manifest.source_revision, v_manifest.digest, v_manifest.image_ref);
    v_release.offering_id := private.provision_live_offering(v_key, v_manifest.track_key,
      'Range ' || left(v_manifest.digest, 12), v_operator.user_id);
    perform private.pin_managed_offering(v_release.offering_id);
    select route_key into strict v_route from public.offerings where id = v_release.offering_id;
    -- Release policy can change without rebuilding the image. Keep the
    -- request budget and ticket lifetime in the approval digest only.
    select jsonb_agg(contract || jsonb_build_object('content_digest',
      encode(private.range_hash(jsonb_build_array(contract - 'ingress_policy', image_digest,
        v_manifest.policy - 'ticket_ttl_seconds')::text), 'hex'))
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

CREATE OR REPLACE FUNCTION private.range_release_history (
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
  v_after uuid := (p_body->>'after')::uuid;
  v_page jsonb;
  v_next uuid;
begin
  with ordered as (
    select r.release_id, r.offering_id, r.digest, c.track_key, c.created_at,
      m.status = 'active' and m.role in ('owner','staff') as visible
    from private.range_releases r
    join private.track_releases c on c.id = r.release_id
    left join private.auth_user_links l on l.auth_user_id = v_operator.user_id
    left join public.offering_memberships m on m.profile_id = l.profile_id and m.offering_id = r.offering_id
    where private.managed_track_allowed(v_operator.track_key, c.track_key)
  ), history as (
    select *, lag(case when visible then release_id end) over (partition by track_key order by created_at, release_id) as previous_id
    from ordered
  ), page as (
    select * from history
    where visible and (v_after is null or (created_at, release_id) <
      (select created_at, release_id from history where release_id = v_after and visible))
    order by created_at desc, release_id desc limit 11
  ), inventories as materialized (
    select h.*, a.source_revision, a.duration_seconds, a.policy, a.task, a.image_digest,
      private.range_versions(a.task, a.image_digest) as versions,
      private.range_versions(b.task, b.image_digest) as previous_versions
    from page h join private.range_manifests a using (digest)
    left join private.range_releases prev on prev.release_id = h.previous_id
    left join private.range_manifests b on b.digest = prev.digest
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'track_key', h.track_key, 'release_id', h.release_id, 'published_at', h.created_at, 'previous_release_id', h.previous_id,
    'source_revision', h.source_revision, 'duration_seconds', h.duration_seconds,
    'ticket_ttl_seconds', coalesce((h.policy->>'ticket_ttl_seconds')::integer, 300),
    'version_digest', case when h.image_digest <> h.task#>>'{0,image_digest}'
      then h.image_digest else encode(private.range_hash(h.versions::text), 'hex') end,
    'tasks', (
      select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key,
        'version', i.contract->>'task_version', 'image_digest', i.image_digest,
        'previous_version', h.previous_versions->>t.task_key,
        'points', i.contract#>'{points,numerator}',
        'max_concurrent_sessions', i.contract#>'{ingress_policy,max_concurrent_sessions}',
        'bucket_capacity', i.contract#>'{ingress_policy,bucket_capacity}') order by i.item_no)
      from private.range_manifest_items(h.task, h.image_digest) i
      join private.tasks t on t.track_release_id = h.release_id and t.offering_id = h.offering_id
        and t.task_key = i.contract->>'task_key'
    ),
    'removed', array(select key from jsonb_object_keys(h.previous_versions) as k(key)
       where not h.versions ? key order by key)
  ) order by h.created_at desc, h.release_id desc), '[]'::jsonb) into v_page
  from inventories h;
  if jsonb_array_length(v_page) > 10 then
    v_next := (v_page->9->>'release_id')::uuid;
    v_page := v_page - 10;
  end if;
  return jsonb_build_object('releases', v_page, 'next_after', v_next);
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
  where u.run_id = (p_body->>'run_id')::uuid and private.managed_track_allowed(p_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  perform private.range_require_staff(p_operator.user_id, v_offering);
  return v_release;
end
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
  where r.release_id = v_release and private.managed_track_allowed(v_operator.track_key, m.track_key);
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

CREATE OR REPLACE FUNCTION private.register_range_inventory (
  p_process_generation uuid,
  p_inventory          jsonb
)
  RETURNS text
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
  v_track text;
  v_labels jsonb;
  v_catalog text;
  v_ingress jsonb;
  v_duration integer;
  v_policy jsonb;
  v_tasks jsonb;
  v_source text;
  v_ref text;
  v_revision text;
  v_digest text;
  v_registered text;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  select h.* into v_host from private.worker_hosts h
  where h.worker_host_id = private.current_worker_host_id() for update;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  if not private.jsonb_matches_object_shape(p_inventory,
      '{"track_key":"string","version":"string","duration_seconds":"number","ingress":"object","tasks":"array"}',
      '{"source_revision":"string"}')
    or octet_length(p_inventory::text) > 262144 then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  v_track := p_inventory->>'track_key';
  select s.labels into v_labels from private.worker_task_support s
  where s.worker_host_id = v_host.worker_host_id and s.task_backend = 'instance' for share;
  v_catalog := v_labels->>'source_catalog';
  if v_track !~ '^[a-z][a-z0-9-]{2,63}$' then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  if v_catalog is null and not coalesce(private.builder_supports_track(v_labels, v_track), false)
    or v_catalog is not null and (v_labels ? 'source_track' or v_catalog = v_track) then
    raise sqlstate 'PT403' using message = 'range_track_not_authorized';
  end if;

  v_ingress := p_inventory->'ingress';
  if not private.valid_task_semver(p_inventory->>'version')
    or not private.jsonb_is_nonnegative_integer(p_inventory->'duration_seconds')
    or p_inventory->'duration_seconds' not between '10'::jsonb and '3600'::jsonb
    or not private.jsonb_matches_object_shape(v_ingress,
      '{"ticket_ttl_seconds":"number","max_concurrent_sessions":"number","bucket_capacity":"number"}')
    or not private.jsonb_is_nonnegative_integer(v_ingress->'ticket_ttl_seconds')
    or v_ingress->'ticket_ttl_seconds' not between '1'::jsonb and '3600'::jsonb
    or jsonb_array_length(p_inventory->'tasks') not between 1 and 64
    or exists (
      select 1 from jsonb_array_elements(p_inventory->'tasks') as t
      where not private.jsonb_matches_object_shape(t,
        '{"key":"string","version":"string","points":"number","stages":"array","digest":"string"}',
        '{"alias":"string"}')
        or t->>'key' !~ '^[a-z][a-z0-9_-]{2,127}$'
        or t->>'alias' !~ '^[a-z0-9_-]{1,128}$'
        or not private.valid_task_semver(t->>'version')
        or not private.valid_sha256_hex(t->>'digest')
    )
    or exists (
      select 1 from jsonb_array_elements(p_inventory->'tasks') as t
      cross join lateral (values (t->>'key'), (t->>'alias')) as names(name)
      where name is not null group by name having count(*) > 1
    )
  then raise sqlstate 'PT400' using message = 'invalid_range_inventory'; end if;

  v_duration := (p_inventory->>'duration_seconds')::integer;
  v_policy := private.range_layer_policy((v_ingress->>'ticket_ttl_seconds')::integer);
  select jsonb_agg(private.range_http_task(value - 'version' - 'alias', value->>'version',
      v_ingress - 'ticket_ttl_seconds') || jsonb_strip_nulls(jsonb_build_object(
        'image_digest', value->>'digest', 'alias', value->>'alias')) order by ordinality)
  into v_tasks from jsonb_array_elements(p_inventory->'tasks') with ordinality;
  -- The historical image columns here describe source. Only the leased
  -- generation artifact contains the output image ID.
  v_source := private.range_source_digest(v_tasks);
  v_ref := 'source://sha256/' || v_source;
  v_revision := coalesce(p_inventory->>'source_revision', v_source);
  if v_revision !~ '^[0-9a-f]{40}([0-9a-f]{24})?$' then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;

  perform private.lock_offering_key(v_track, 'range-publication');
  -- Only maintenance can delegate a catalog. Its builder can introduce new
  -- tracks but cannot adopt a previously independent track or another catalog.
  if v_catalog is not null and not private.builder_supports_track(v_labels, v_track) then
    if not exists (select from private.managed_worker_hosts where track_key = v_catalog)
      or exists (select from private.tracks where track_key = v_track)
      or exists (select from private.range_manifests where track_key = v_track)
      or exists (select from private.range_operators where track_key = v_track)
      or exists (select from private.managed_track_members where track_key = v_track)
    then raise sqlstate 'PT403' using message = 'range_track_not_authorized'; end if;
    insert into private.managed_track_members (scope_key, track_key) values (v_catalog, v_track);
  end if;
  -- An unrelated commit or different enumeration order must not leave the
  -- only compatible worker bound to a different digest than the release.
  select m.digest into v_digest from private.range_manifests m
  where m.track_key = v_track and m.image_ref = v_ref
    and m.duration_seconds = v_duration and m.policy = v_policy
    and jsonb_typeof(m.task) = 'array'
    and (select jsonb_agg(value order by value->>'task_key') from jsonb_array_elements(m.task))
      = (select jsonb_agg(value order by value->>'task_key') from jsonb_array_elements(v_tasks))
  order by m.digest limit 1;
  if not found then
    v_digest := encode(sha256(convert_to(jsonb_build_array(
      v_track, v_revision, v_source, v_ref, v_duration, v_tasks, v_policy)::text, 'UTF8')), 'hex');
    insert into private.range_manifests (digest, track_key, source_revision, image_digest,
      image_ref, duration_seconds, task, policy)
    values (v_digest, v_track, v_revision, v_source, v_ref, v_duration, v_tasks, v_policy);
  end if;
  select b.release_digest into v_registered from private.worker_release_registrations b
  join private.range_manifests m on m.digest = b.release_digest
  where b.worker_host_id = v_host.worker_host_id and b.process_generation = p_process_generation
    and m.track_key = v_track;
  if not found then
    insert into private.worker_release_registrations (worker_host_id, process_generation, release_digest)
    values (v_host.worker_host_id, p_process_generation, v_digest);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('register_inventory', v_host.worker_host_id, p_process_generation);
  elsif v_registered <> v_digest then
    raise sqlstate 'PT409' using message = 'builder_already_registered';
  end if;
  return v_digest;
end
$function$;

ALTER TABLE "private"."managed_track_members"
  ADD CONSTRAINT "managed_track_members_scope_key_fkey" FOREIGN KEY (scope_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

CREATE TRIGGER managed_track_members_reject_mutation
  BEFORE DELETE OR UPDATE ON private.managed_track_members
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE POLICY "managed_track_members_function_access" ON "private"."managed_track_members"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

COMMENT ON TABLE "private"."managed_worker_hosts" IS 'Immutable sandbox scope for managed participants on a track or its catalog and pinned source releases.';

REVOKE ALL ON FUNCTION "private"."builder_supports_track"(jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."managed_track_allowed"(text, text) FROM PUBLIC;

GRANT INSERT, SELECT ON TABLE "private"."managed_track_members" TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_manifest_registered (
  p_digest    text,
  p_track_key text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM ((private.worker_hosts h
              JOIN private.worker_task_support s USING (worker_host_id))
              JOIN private.worker_release_registrations b USING (worker_host_id))
           WHERE
             ((h.worker_kind = 'artifact_builder'::private.worker_kind) AND (h.status = 'active'::private.worker_host_status) AND private.worker_recent(h.last_seen_at) AND
             (b.process_generation = h.current_process_generation) AND ((b.release_digest)::text = range_manifest_registered.p_digest) AND
             (s.task_backend = 'instance'::private.task_backend) AND private.builder_supports_track((s.labels)::jsonb, range_manifest_registered.p_track_key))))
  AS "exists";
END;

CREATE OR REPLACE FUNCTION private.worker_builds_release (
  p_host_id    uuid,
  p_release_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (((private.worker_hosts h
              JOIN private.track_releases r ON ((r.id = worker_builds_release.p_release_id)))
              LEFT JOIN private.worker_release_registrations b ON (((b.worker_host_id = h.worker_host_id) AND (b.process_generation = h.current_process_generation))))
              LEFT JOIN private.worker_task_support s ON (((s.worker_host_id = h.worker_host_id) AND (s.task_backend = 'instance'::private.task_backend))))
           WHERE
             ((h.worker_host_id = worker_builds_release.p_host_id) AND (h.worker_kind = 'artifact_builder'::private.worker_kind) AND (h.status =
             'active'::private.worker_host_status) AND
                 CASE
                     WHEN (r.artifact_ref ~~ 'source://%'::text) THEN
                       (((b.release_digest)::text = (r.track_release_digest)::text) AND private.builder_supports_track((s.labels)::jsonb, (r.track_key)::text))
                     ELSE ((b.release_digest IS NULL) AND (NOT COALESCE(((s.labels)::jsonb ?| ARRAY['source_track'::text, 'source_catalog'::text]), false)))
                 END)))
  AS "exists";
END;

ALTER TABLE "private"."worker_release_registrations"
  ADD CONSTRAINT "worker_release_registrations_pkey" PRIMARY KEY (worker_host_id, release_digest);
