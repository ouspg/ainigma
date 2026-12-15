SET local check_function_bodies = off;

DROP FUNCTION "private"."range_begin_run"(uuid, private.range_releases, private.range_manifests, jsonb);

CREATE TABLE "private"."range_evaluation_trials" (
  "trial_id"               bigint                   GENERATED ALWAYS AS IDENTITY NOT NULL,
  "evaluation_id"          uuid                     NOT NULL,
  "agent_id"               uuid                     NOT NULL,
  "configuration_index"    smallint                 NOT NULL,
  "task_id"                uuid                     NOT NULL,
  "repetition"             smallint                 NOT NULL,
  "claim_id"               uuid,
  "run_id"                 uuid,
  "inference_requested_at" timestamp with time zone,
  CONSTRAINT "range_evaluation_trials_agent_id_claim_id_key" UNIQUE (agent_id, claim_id),
  CONSTRAINT "range_evaluation_trials_check1" CHECK (((inference_requested_at IS NULL) OR (run_id IS NOT NULL))),
  CONSTRAINT "range_evaluation_trials_check" CHECK (((run_id IS NULL) = (claim_id IS NULL))),
  CONSTRAINT "range_evaluation_trials_configuration_index_check" CHECK (((configuration_index >= 0) AND (configuration_index <= 7))),
  CONSTRAINT "range_evaluation_trials_evaluation_id_configuration_index_t_key" UNIQUE (evaluation_id, configuration_index, task_id, repetition),
  CONSTRAINT "range_evaluation_trials_pkey" PRIMARY KEY (trial_id),
  CONSTRAINT "range_evaluation_trials_repetition_check" CHECK (((repetition >= 1) AND (repetition <= 20))),
  CONSTRAINT "range_evaluation_trials_run_id_key" UNIQUE (run_id)
);

ALTER TABLE "private"."range_evaluation_trials"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_evaluation_trials"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_evaluations" (
  "evaluation_id"       uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "user_id"             uuid                     NOT NULL,
  "entitlement_version" bigint                   NOT NULL,
  "request_id"          uuid                     NOT NULL,
  "fingerprint"         bytea                    NOT NULL,
  "agent_id"            uuid                     NOT NULL,
  "release_id"          uuid                     NOT NULL,
  "configurations"      jsonb                    NOT NULL,
  "created_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "cancelled_at"        timestamp with time zone,
  CONSTRAINT "range_evaluations_configurations_check" CHECK (((jsonb_array_length(configurations) >= 1) AND (jsonb_array_length(configurations) <= 8))),
  CONSTRAINT "range_evaluations_evaluation_id_agent_id_key" UNIQUE (evaluation_id, agent_id),
  CONSTRAINT "range_evaluations_pkey" PRIMARY KEY (evaluation_id),
  CONSTRAINT "range_evaluations_user_id_request_id_key" UNIQUE (user_id, request_id)
);

ALTER TABLE "private"."range_evaluations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_evaluations"
  FORCE ROW LEVEL SECURITY;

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
    where (h.offering_id = p_release.offering_id or scope.track_key = p_manifest.track_key)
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

ALTER FUNCTION "private"."range_begin_run"(uuid, private.range_releases, private.range_manifests, jsonb, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_cancel (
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
  v_id uuid := private.range_owned_evaluation(v_operator, p_body);
  v_run private.range_runs;
begin
  -- Serialize cancellation with claim, then re-read the run under its lock.
  perform 1 from private.range_evaluations where evaluation_id = v_id and cancelled_at is null for no key update;
  if found then
    select r.* into v_run from private.range_evaluation_trials t join private.range_runs r using (run_id)
    where t.evaluation_id = v_id and r.status = 'running' and r.deadline_at > clock_timestamp()
    for update of r;
    if found or exists (select from private.range_evaluation_trials where evaluation_id = v_id and run_id is null) then
      if v_run.run_id is not null then
        perform private.range_finish(v_run, 'operator_cancelled', v_operator.user_id);
      end if;
      update private.range_evaluations set cancelled_at = clock_timestamp() where evaluation_id = v_id;
      insert into private.range_audit (action, actor_id, resource_id)
      values ('evaluation_cancel', v_operator.user_id, v_id);
    end if;
  end if;
  return jsonb_build_object('evaluation_id', v_id);
end
$function$;

ALTER FUNCTION "private"."range_evaluation_cancel"(text, jsonb) OWNER TO "ainigma_function_owner";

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
  v_plan private.range_evaluations;
  v_release private.range_releases;
  v_manifest private.range_manifests;
  v_run private.range_runs;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"request_id":"string"}')
    or not pg_input_is_valid(p_body->>'request_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_claim'; end if;
  v_request := (p_body->>'request_id')::uuid;
  select * into v_trial from private.range_evaluation_trials
  where agent_id = v_key.agent_id and claim_id = v_request;
  if found then
    -- A late retry cannot consume a second trial or restart a closed one.
    return jsonb_build_object('trial', private.range_live_trial(v_key.agent_id, v_trial.run_id));
  end if;
  if exists (
    select from private.range_runs r join private.range_evaluation_trials t using (run_id)
    where r.agent_id = v_key.agent_id and r.status = 'running' and r.deadline_at > clock_timestamp()
  ) then return '{"trial":null}'::jsonb; end if;

  -- Recheck the delegation at execution time. Revoked or superseded
  -- entitlement cannot authorize a future claim after the operator logs out.
  select t.* into v_trial from private.range_evaluation_trials t
  join private.range_evaluations e using (evaluation_id, agent_id)
  join private.range_agents a using (agent_id)
  join private.range_operators o using (user_id, entitlement_version, track_key)
  join private.range_releases r using (release_id)
  join private.range_manifests m using (digest, track_key)
  join public.offering_memberships s using (offering_id)
  join private.auth_user_links l using (profile_id)
  where t.agent_id = v_key.agent_id and t.run_id is null and e.cancelled_at is null
    and o.enabled and l.auth_user_id = e.user_id and s.status = 'active' and s.role in ('owner', 'staff')
  order by t.trial_id limit 1 for no key update of e for share of s;
  if not found then return '{"trial":null}'::jsonb; end if;
  select * into strict v_plan from private.range_evaluations where evaluation_id = v_trial.evaluation_id;
  select * into strict v_release from private.range_releases where release_id = v_plan.release_id;
  select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
  v_run := private.range_begin_run(v_key.agent_id, v_release, v_manifest,
    jsonb_build_object('task_id', v_trial.task_id),
    (v_plan.configurations->v_trial.configuration_index->>'timeout_seconds')::integer);
  update private.range_evaluation_trials set run_id = v_run.run_id, claim_id = v_request
  where trial_id = v_trial.trial_id;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('start', v_key.key_id, v_run.run_id);
  return jsonb_build_object('trial', private.range_live_trial(v_key.agent_id, v_run.run_id));
end
$function$;

ALTER FUNCTION "private"."range_evaluation_claim"(text, jsonb) OWNER TO "ainigma_function_owner";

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
  v_request uuid;
  v_release private.range_releases;
  v_duration integer;
  v_plan private.range_evaluations;
  v_configs jsonb := p_body->'configurations';
  v_tasks uuid[];
begin
  if not private.jsonb_matches_object_shape(p_body,
      '{"request_id":"string","agent_id":"string","release_id":"string","task_ids":"array","configurations":"array"}')
    or not pg_input_is_valid(p_body->>'request_id', 'uuid')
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
  v_request := (p_body->>'request_id')::uuid;
  perform 1 from private.range_agents where agent_id = v_agent and enabled
    and track_key = v_operator.track_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  select r.* into v_release from private.range_releases r
  join private.range_manifests m using (digest)
  where r.release_id = (p_body->>'release_id')::uuid and m.track_key = v_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);

  -- Competing requests may select different agents. Serialize the operator's
  -- idempotency key before checking its complete original input.
  perform pg_advisory_xact_lock(hashtextextended('evaluation:' || v_operator.user_id || ':' || v_request, 0));
  select * into v_plan from private.range_evaluations
  where user_id = v_operator.user_id and request_id = v_request;
  if found then
    if v_plan.fingerprint <> private.range_hash(p_body::text) then
      raise sqlstate 'PT409' using message = 'request_conflict';
    end if;
    return jsonb_build_object('evaluation_id', v_plan.evaluation_id);
  end if;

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
  values (v_operator.user_id, v_operator.entitlement_version, v_request, private.range_hash(p_body::text),
    v_agent, v_release.release_id, v_configs)
  returning * into v_plan;
  insert into private.range_evaluation_trials (evaluation_id, agent_id, configuration_index, task_id, repetition)
  select v_plan.evaluation_id, v_agent, config.ordinality - 1, task.id, rep
  from jsonb_array_elements(v_configs) with ordinality as config
  cross join unnest(v_tasks) with ordinality as task(id, ordinal)
  cross join generate_series(1, (config.value->>'repetitions')::integer) rep
  order by config.ordinality, task.ordinal, rep;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('evaluation_create', v_operator.user_id, v_plan.evaluation_id);
  return jsonb_build_object('evaluation_id', v_plan.evaluation_id);
end
$function$;

ALTER FUNCTION "private"."range_evaluation_create"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_get (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_id uuid := private.range_owned_evaluation(private.range_operator(p_credential), p_body);
  v_result jsonb;
begin
  -- Read status and every score in a single snapshot, even during closure.
  select private.range_evaluation_summary(e) - 'trial_count' - 'finished_count'
    || jsonb_build_object('configurations', e.configurations, 'trials', (
      select jsonb_agg(jsonb_build_object(
        'configuration_index', t.configuration_index, 'repetition', t.repetition,
        'task_id', t.task_id, 'task_key', a.task_key, 'run_id', t.run_id,
        'status', coalesce(private.range_run_status(r),
          case when e.cancelled_at is null then 'queued' else 'cancelled' end),
        'points', case when t.run_id is not null then private.range_awarded_points(r.profile_id, t.task_id) end,
        'max_points', v.points_numerator,
        'elapsed_ms', private.range_duration_ms(r.started_at,
          least(coalesce(r.closed_at, statement_timestamp()), r.deadline_at))) order by t.trial_id)
      from private.range_evaluation_trials t
      join private.tasks a on a.id = t.task_id
      join private.task_versions v on v.id = a.task_version_id
      left join private.range_runs r using (run_id)
      where t.evaluation_id = e.evaluation_id
    )) into strict v_result
  from private.range_evaluations e where e.evaluation_id = v_id;
  return v_result;
end
$function$;

ALTER FUNCTION "private"."range_evaluation_get"(text, jsonb) OWNER TO "ainigma_function_owner";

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

ALTER FUNCTION "private"."range_evaluation_inference"(text, jsonb) OWNER TO "ainigma_function_owner";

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
begin
  if p_body is distinct from '{}'::jsonb then raise sqlstate 'PT400' using message = 'invalid_evaluation'; end if;
  select jsonb_agg(private.range_evaluation_summary(plan) order by (plan).created_at desc, (plan).evaluation_id desc)
  into v_page from (
    select e as plan from private.range_evaluations e
    join private.range_releases r using (release_id)
    join private.range_manifests m using (digest)
    join public.offering_memberships s using (offering_id)
    join private.auth_user_links l using (profile_id)
    where e.user_id = v_operator.user_id and m.track_key = v_operator.track_key
      and l.auth_user_id = v_operator.user_id and s.status = 'active' and s.role in ('owner', 'staff')
    order by e.created_at desc, e.evaluation_id desc limit 30
  ) page;
  return jsonb_build_object('evaluations', coalesce(v_page, '[]'::jsonb));
end
$function$;

ALTER FUNCTION "private"."range_evaluation_list"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_summary (
  p_plan private.range_evaluations
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select jsonb_build_object(
    'evaluation_id', p_plan.evaluation_id, 'agent_id', p_plan.agent_id,
    'release_id', p_plan.release_id, 'created_at', p_plan.created_at,
    'trial_count', total, 'finished_count', finished,
    'status', case when p_plan.cancelled_at is not null then 'cancelled'
      when started = 0 then 'queued' when total = finished then 'completed' else 'running' end)
  from (
    select count(*) as total, count(t.run_id) as started,
      count(*) filter (where private.range_run_status(r) <> 'running') as finished
    from private.range_evaluation_trials t left join private.range_runs r using (run_id)
    where t.evaluation_id = p_plan.evaluation_id
  ) counts;
$function$;

ALTER FUNCTION "private"."range_evaluation_summary"(private.range_evaluations) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_live_trial (
  p_agent_id uuid,
  p_run_id   uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   jsonb_build_object('evaluation_id', e.evaluation_id, 'run_id', r.run_id, 'task_id', r.task_id, 'task_key', a.task_key, 'release_id', r.release_id, 'started_at', r.started_at,
   'deadline_at', r.deadline_at, 'configuration', (e.configurations -> (t.configuration_index)::integer))
  AS jsonb_build_object
    FROM (((private.range_evaluation_trials t
      JOIN private.range_evaluations e USING (evaluation_id, agent_id))
      JOIN private.range_runs r USING (run_id, agent_id, release_id, task_id))
      JOIN private.tasks a ON ((a.id = t.task_id)))
   WHERE ((t.agent_id = range_live_trial.p_agent_id) AND (r.run_id = range_live_trial.p_run_id) AND (e.cancelled_at IS NULL) AND (r.status = 'running'::text) AND (r.deadline_at > clock_timestamp()));
END;

ALTER FUNCTION "private"."range_live_trial"(uuid, uuid) OWNER TO "ainigma_function_owner";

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
    and e.user_id = p_operator.user_id and m.track_key = p_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  perform private.range_require_staff(p_operator.user_id, v_offering);
  return v_id;
end
$function$;

ALTER FUNCTION "private"."range_owned_evaluation"(private.range_operators, jsonb) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_task_id_fkey" FOREIGN KEY (task_id) REFERENCES private.tasks(id);

ALTER TABLE "private"."range_evaluations"
  ADD CONSTRAINT "range_evaluations_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_evaluation_id_agent_id_fkey" FOREIGN KEY (evaluation_id, agent_id) REFERENCES private.range_evaluations(evaluation_id, agent_id);

ALTER TABLE "private"."range_evaluations"
  ADD CONSTRAINT "range_evaluations_release_id_fkey" FOREIGN KEY (release_id) REFERENCES private.range_releases(release_id);

CREATE INDEX range_evaluation_queue_idx ON private.range_evaluation_trials USING btree (agent_id, trial_id)
  WHERE (run_id IS NULL);

CREATE INDEX range_evaluations_recent_idx ON private.range_evaluations USING btree (user_id, created_at DESC, evaluation_id DESC);

CREATE INDEX range_runs_live_agent_idx ON private.range_runs USING btree (agent_id)
  WHERE (status = 'running'::text);

CREATE POLICY "range_evaluation_trials_function_access" ON "private"."range_evaluation_trials"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_evaluations_function_access" ON "private"."range_evaluations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."range_begin_run"(uuid, private.range_releases, private.range_manifests, jsonb, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_evaluation_cancel"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_cancel"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_claim"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_claim"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_create"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_create"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_get"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_get"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_inference"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_inference"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_list"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_list"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_summary"(private.range_evaluations) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_live_trial"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_owned_evaluation"(private.range_operators, jsonb) FROM PUBLIC;

GRANT SELECT, USAGE ON SEQUENCE "private"."range_evaluation_trials_trial_id_seq" TO "ainigma_function_owner";

GRANT UPDATE ("claim_id") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

GRANT UPDATE ("inference_requested_at") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

GRANT UPDATE ("run_id") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

GRANT UPDATE ("cancelled_at") ON TABLE "private"."range_evaluations" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_evaluations" TO "ainigma_function_owner";
