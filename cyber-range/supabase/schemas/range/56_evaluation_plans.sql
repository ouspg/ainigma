-- Plans describe requested work. A trial only gets a participant, deadline
-- and run when the selected agent claims it. Core run evidence remains the
-- sole source of outcomes, scores and time measurements.
create table private.range_evaluations (
  evaluation_id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  entitlement_version bigint not null,
  request_id uuid not null,
  fingerprint bytea not null,
  agent_id uuid not null references private.range_agents (agent_id),
  release_id uuid not null references private.range_releases (release_id),
  configurations jsonb not null check (jsonb_array_length(configurations) > 0),
  created_at timestamptz not null default clock_timestamp(),
  cancelled_at timestamptz,
  max_parallel_challenges integer not null default 1 check (max_parallel_challenges > 0),
  max_parallel_repetitions integer not null default 1 check (max_parallel_repetitions > 0),
  unique (user_id, request_id),
  unique (evaluation_id, agent_id)
);
create index range_evaluations_recent_idx on private.range_evaluations (user_id, created_at desc, evaluation_id desc);

create table private.range_evaluation_trials (
  trial_id bigint generated always as identity primary key,
  evaluation_id uuid not null,
  agent_id uuid not null,
  configuration_index smallint not null check (configuration_index >= 0),
  task_id uuid not null references private.tasks (id),
  repetition smallint not null check (repetition > 0),
  claim_id uuid,
  claim_key_id uuid references private.range_keys (key_id),
  run_id uuid unique references private.range_runs (run_id),
  inference_requested_at timestamptz,
  inference_requests integer not null default 0 check (inference_requests >= 0),
  foreign key (evaluation_id, agent_id) references private.range_evaluations (evaluation_id, agent_id),
  unique (evaluation_id, configuration_index, task_id, repetition),
  unique (agent_id, claim_id),
  check ((run_id is null) = (claim_id is null)),
  check (claim_key_id is null or run_id is not null),
  check (inference_requested_at is null or run_id is not null),
  check (inference_requests = 0 or run_id is not null)
);
create index range_evaluation_queue_idx on private.range_evaluation_trials (agent_id, trial_id)
  where run_id is null;
create index range_evaluation_claim_key_idx on private.range_evaluation_trials (claim_key_id)
  where claim_key_id is not null;
create index range_runs_live_agent_idx on private.range_runs (agent_id) where status = 'running';

-- A replacement non-runner key may continue ordinary work. A trial belongs
-- exclusively to its claiming key, including after closure. Older trials
-- recorded that exact key in the immutable start audit in the same commit.
create function private.range_key_can_access_run(p_run_id uuid, p_key_id uuid)
returns boolean language sql stable set search_path = ''
begin atomic
  select coalesce((
    select coalesce(t.claim_key_id, (
      select a.actor_id from private.range_audit a where a.resource_id = t.run_id and a.action = 'start'
    )) is not distinct from p_key_id
    from private.range_evaluation_trials t where t.run_id = p_run_id
  ), not exists (select from private.range_runner_leases where key_id = p_key_id));
end;

-- Explicit serial scheduling and old requests without either field identify
-- the same plan, including plans whose fingerprints predate parallelism.
create function private.range_evaluation_fingerprint(p_body jsonb)
returns bytea language sql immutable set search_path = ''
begin atomic
  select private.range_hash((p_body - array(
    select name from unnest(array['max_parallel_challenges', 'max_parallel_repetitions']) name
    where (p_body->name)::text = '1'
  ))::text);
end;

-- Serialize the operator's idempotency key before checking its complete
-- original input. Authorization is against the stored plan, even when the
-- retry contains a different agent or release.
create function private.range_find_evaluation(p_operator private.range_operators, p_body jsonb)
returns uuid language plpgsql set search_path = ''
as $function$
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
  if v_plan.fingerprint <> private.range_evaluation_fingerprint(p_body) then
    raise sqlstate 'PT409' using message = 'request_conflict';
  end if;
  return v_plan.evaluation_id;
end
$function$;

-- Discovery may have changed or be temporarily unavailable. This endpoint
-- can only recover an already committed plan, never create new work.
create function private.range_evaluation_replay(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_id uuid := private.range_find_evaluation(private.range_operator(p_credential), p_body);
begin
  if v_id is null then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  return jsonb_build_object('evaluation_id', v_id);
end
$function$;

-- The same settings can be saved before a release is chosen. At launch the
-- actual release duration replaces the general timeout ceiling.
create function private.range_valid_configuration(p_config jsonb, p_max_timeout integer)
returns boolean language plpgsql stable set search_path = ''
as $function$
declare
  v_policy jsonb := private.range_evaluation_policy();
begin
  if not private.jsonb_matches_object_shape(p_config,
    '{"provider":"string","model":"string","harness":"string","repetitions":"number","timeout_seconds":"number"}',
    '{"effort":"string","tool_calling":"string","tools":"array","iteration_limit":"number","show_time_remaining":"boolean","show_stage_count":"boolean"}')
    or p_config <> jsonb_strip_nulls(p_config)
  then return false; end if;
  return p_config->>'provider' ~ '^[a-z0-9][a-z0-9._-]{0,63}$'
    and p_config->>'harness' ~ '^[a-z0-9][a-z0-9._-]{0,63}$'
    and p_config->>'model' ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$'
    and (not p_config ? 'effort' or p_config->>'effort' ~ '^[a-z0-9][a-z0-9_-]{0,31}$')
    and (not p_config ? 'tool_calling' or p_config->>'tool_calling' = 'openai_chat')
    and (not p_config ? 'tools' or (
      jsonb_array_length(p_config->'tools') between 1 and 8
      and p_config->'tools' <@ '["http","shell"]'::jsonb
      and (select count(distinct tool) from jsonb_array_elements_text(p_config->'tools') tool)
        = jsonb_array_length(p_config->'tools')))
    and (not p_config ? 'iteration_limit' or (
      private.jsonb_is_nonnegative_integer(p_config->'iteration_limit')
      and p_config->'iteration_limit' between '1'::jsonb and v_policy->'max_iteration_limit'))
    and private.jsonb_is_nonnegative_integer(p_config->'repetitions')
    and p_config->'repetitions' between '1'::jsonb and v_policy->'max_repetitions'
    and private.jsonb_is_nonnegative_integer(p_config->'timeout_seconds')
    and p_config->'timeout_seconds' between '1'::jsonb and to_jsonb(p_max_timeout);
end
$function$;

create function private.range_valid_parallelism(p_challenges jsonb, p_repetitions jsonb)
returns boolean language sql immutable set search_path = ''
begin atomic
  select not exists (
    select from (values (p_challenges), (p_repetitions)) limits(value)
    where not private.jsonb_is_nonnegative_integer(value)
      or value not between '1'::jsonb and private.range_evaluation_policy()->'max_active_runs'
  );
end;

create function private.range_evaluation_create(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent uuid;
  v_id uuid := private.range_find_evaluation(v_operator, p_body);
  v_release private.range_releases;
  v_duration integer;
  v_configs jsonb := p_body->'configurations';
  v_policy jsonb := private.range_evaluation_policy();
  v_challenges jsonb := coalesce(p_body->'max_parallel_challenges', '1'::jsonb);
  v_repetitions jsonb := coalesce(p_body->'max_parallel_repetitions', '1'::jsonb);
  v_tasks uuid[];
begin
  if v_id is not null then return jsonb_build_object('evaluation_id', v_id); end if;
  if not private.jsonb_matches_object_shape(p_body,
      '{"request_id":"string","agent_id":"string","release_id":"string","task_ids":"array","configurations":"array"}',
      '{"max_parallel_challenges":"number","max_parallel_repetitions":"number"}')
    or not private.range_valid_parallelism(v_challenges, v_repetitions)
    or not pg_input_is_valid(p_body->>'agent_id', 'uuid')
    or not pg_input_is_valid(p_body->>'release_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_evaluation'; end if;
  if jsonb_array_length(p_body->'task_ids') not between 1 and (v_policy->>'max_tasks')::integer
    or jsonb_array_length(v_configs) not between 1 and (v_policy->>'max_configurations')::integer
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
    or exists (select from jsonb_array_elements(v_configs)
      where not private.range_valid_configuration(value, v_duration))
  then raise sqlstate 'PT400' using message = 'invalid_configuration'; end if;
  if (select sum((value->>'repetitions')::integer) from jsonb_array_elements(v_configs))
        * cardinality(v_tasks) > (v_policy->>'max_trials')::integer
    or (select count(distinct task_id) from unnest(v_tasks) t(task_id)) <> cardinality(v_tasks)
  then raise sqlstate 'PT400' using message = 'invalid_evaluation'; end if;
  if (select count(*) from private.tasks t where t.id = any(v_tasks) and t.availability = 'enabled'
    and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id) <> cardinality(v_tasks)
  then raise sqlstate 'PT404' using message = 'task_not_found'; end if;

  insert into private.range_evaluations (user_id, entitlement_version, request_id, fingerprint,
    agent_id, release_id, configurations, max_parallel_challenges, max_parallel_repetitions)
  values (v_operator.user_id, v_operator.entitlement_version, (p_body->>'request_id')::uuid,
    private.range_evaluation_fingerprint(p_body), v_agent, v_release.release_id, v_configs,
    v_challenges::integer, v_repetitions::integer)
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

-- Reading or cancelling a plan requires both its creator's identity and
-- continuing authority over the release.
create function private.range_owned_evaluation(p_operator private.range_operators, p_body jsonb)
returns uuid language plpgsql set search_path = ''
as $function$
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

create function private.range_evaluation_summary(p_plan private.range_evaluations)
returns jsonb language sql stable set search_path = ''
as $function$
  select jsonb_build_object(
    'evaluation_id', p_plan.evaluation_id, 'agent_id', p_plan.agent_id,
    'release_id', p_plan.release_id, 'created_at', p_plan.created_at,
    'max_parallel_challenges', p_plan.max_parallel_challenges,
    'max_parallel_repetitions', p_plan.max_parallel_repetitions,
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

create function private.range_evaluation_list(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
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
  select jsonb_agg(private.range_evaluation_summary(plan) || jsonb_build_object('configurations', (
    select jsonb_agg(jsonb_build_object('model', c.value->'model', 'harness', c.value->'harness') order by c.ordinality)
    from jsonb_array_elements((plan).configurations) with ordinality as c
  )) order by (plan).created_at desc, (plan).evaluation_id desc)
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

create function private.range_evaluation_get(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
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
        'reason', case when r.run_id is null then
          case when e.cancelled_at is not null then 'Evaluation cancelled' else null end
          else private.range_run_reason(r) end,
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

create function private.range_evaluation_cancel(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_id uuid := private.range_owned_evaluation(v_operator, p_body);
  v_run private.range_runs;
  v_closed boolean := false;
begin
  -- The plan lock fences claims. A busy sibling may need an offering lock
  -- held by a previous close. Fail atomically with a retryable lock error.
  perform 1 from private.range_evaluations where evaluation_id = v_id and cancelled_at is null for no key update;
  if found then
    for v_run in
      select r.* from private.range_evaluation_trials t join private.range_runs r using (run_id)
      where t.evaluation_id = v_id and r.status = 'running' and r.deadline_at > clock_timestamp()
      order by r.run_id for update of r nowait
    loop
      perform private.range_finish(v_run, 'evaluation_cancelled', v_operator.user_id);
      v_closed := true;
    end loop;
    if v_closed or exists (select from private.range_evaluation_trials where evaluation_id = v_id and run_id is null) then
      update private.range_evaluations set cancelled_at = clock_timestamp() where evaluation_id = v_id;
      insert into private.range_audit (action, actor_id, resource_id)
      values ('evaluation_cancel', v_operator.user_id, v_id);
    end if;
  end if;
  return jsonb_build_object('evaluation_id', v_id);
end
$function$;

-- Delete an evaluation and every run-scoped record and diagnostic trace.
-- Live runs must be cancelled first so runner ownership and cleanup stay intact.
create function private.range_evaluation_delete(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_id uuid := private.range_owned_evaluation(v_operator, p_body);
  v_runs uuid[];
begin
  perform 1 from private.range_evaluations where evaluation_id = v_id for update;
  if not found then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  select coalesce(array_agg(t.run_id), array[]::uuid[]) into v_runs
  from private.range_evaluation_trials t
  where t.evaluation_id = v_id and t.run_id is not null;
  if exists (
    select from private.range_runs r where r.run_id = any(v_runs) and r.status = 'running'
  ) then raise sqlstate 'PT409' using message = 'evaluation_active'; end if;
  delete from private.range_requests q where q.run_id = any(v_runs);
  delete from private.range_snapshots s where s.run_id = any(v_runs);
  delete from private.range_activity_events a where a.run_id = any(v_runs);
  delete from private.range_stream_events e where e.run_id = any(v_runs);
  delete from private.range_operator_starts o where o.run_id = any(v_runs);
  delete from private.range_evaluation_trials t where t.evaluation_id = v_id;
  delete from private.range_runs r where r.run_id = any(v_runs);
  delete from private.range_evaluations e where e.evaluation_id = v_id;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('evaluation_delete', v_operator.user_id, v_id);
  return jsonb_build_object('evaluation_id', v_id);
end
$function$;

-- An agent never sees another agent's queue or the other configurations.
create function private.range_live_trial(p_agent_id uuid, p_run_id uuid)
returns jsonb language sql stable set search_path = ''
begin atomic
  select jsonb_build_object('evaluation_id', e.evaluation_id, 'run_id', r.run_id,
    'task_id', r.task_id, 'task_key', a.task_key, 'release_id', r.release_id,
    'started_at', r.started_at, 'deadline_at', r.deadline_at,
    'configuration', e.configurations->t.configuration_index)
  from private.range_evaluation_trials t
  join private.range_evaluations e using (evaluation_id, agent_id)
  join private.range_runs r using (run_id, agent_id, release_id, task_id)
  join private.tasks a on a.id = t.task_id
  where t.agent_id = p_agent_id and r.run_id = p_run_id and e.cancelled_at is null
    and r.status = 'running' and r.deadline_at > clock_timestamp();
end;

-- The configured host owner must have created this plan. Reserve one paid
-- inference before releasing the transaction, even if delivery fails. A live
-- trial may make backend-mediated provider calls without a fixed request cap.
create function private.range_evaluation_inference(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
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
    and e.configurations->t.configuration_index->>'provider' like 'compatible-_%'
  for update of r for share of s;
  if found then
    v_trial := private.range_live_trial(v_key.agent_id, v_run);
    if v_trial is not null then
      update private.range_evaluation_trials
      set inference_requests = inference_requests + 1,
        inference_requested_at = coalesce(inference_requested_at, clock_timestamp())
      where run_id = v_run;
      if not found then
        v_trial := null;
      else
        insert into private.range_audit (action, actor_id, resource_id)
        values ('evaluation_inference', v_key.key_id, v_run);
      end if;
    end if;
  end if;
  return jsonb_build_object('trial', v_trial);
end
$function$;

-- Each live trial occupies one slot. Count distinct challenges separately
-- from repetitions, keeping a challenge on one configuration at a time.
create function private.range_ready_trials(p_agent_id uuid, p_trial_id bigint default null)
returns table (trial_id bigint, active integer, task_active integer, release_id uuid, task_id uuid) language sql stable set search_path = ''
begin atomic
  with eligible as materialized (
    select agent_id from (
      select distinct agent_id from private.range_evaluation_trials
      where run_id is null and (p_agent_id is null or agent_id = p_agent_id)
        and (p_trial_id is null or trial_id = p_trial_id)
    ) pending where private.range_agent_has_capacity(agent_id)
  ), live as (
    select t.evaluation_id, t.task_id, t.configuration_index, count(*)::integer as repetitions
    from private.range_runs r join private.range_evaluation_trials t using (run_id, agent_id)
    where (p_agent_id is null or r.agent_id = p_agent_id)
      -- Expiry releases capacity when it closes the run, just as for the agent cap.
      and r.status = 'running'
    group by t.evaluation_id, t.task_id, t.configuration_index
  ), plans as (
    select evaluation_id, count(*) as challenges, sum(repetitions)::integer as trials
    from live group by evaluation_id
  )
  select min(t.trial_id), coalesce(plans.trials, 0), coalesce(live.repetitions, 0), e.release_id, t.task_id
  from private.range_evaluation_trials t
  join private.range_evaluations e using (evaluation_id, agent_id)
  join eligible using (agent_id)
  left join plans using (evaluation_id)
  left join live using (evaluation_id, task_id)
  where (p_agent_id is null or t.agent_id = p_agent_id)
    and (p_trial_id is null or t.trial_id = p_trial_id)
    and t.run_id is null and e.cancelled_at is null
    and case when live.task_id is null then coalesce(plans.challenges, 0) < e.max_parallel_challenges
      else live.configuration_index = t.configuration_index and live.repetitions < e.max_parallel_repetitions
    end
  group by t.evaluation_id, t.task_id, e.release_id, plans.trials, live.repetitions;
end;

-- Consider only the first pending repetition per plan and challenge. Rank
-- available tasks first so a backlog of unbuildable releases cannot starve
-- other agents. When all are blocked, admission reports the original error.
create function private.range_start_trial(p_agent_id uuid)
returns private.range_evaluation_trials language plpgsql set search_path = ''
as $function$
declare
  v_candidate record;
  v_trial private.range_evaluation_trials;
  v_run private.range_runs;
begin
  with candidates as materialized (
    select * from private.range_ready_trials(p_agent_id)
  ), availability as materialized (
    select release_id, task_id, private.range_task_blocker(release_id, task_id) is null as available
    from (select distinct release_id, task_id from candidates) tasks
  )
  select t as trial, r as release, m as manifest,
    (e.configurations->t.configuration_index->>'timeout_seconds')::integer as timeout_seconds
  into v_candidate
  from candidates ready join availability using (release_id, task_id)
  join private.range_evaluation_trials t using (trial_id, task_id)
  join private.range_evaluations e using (evaluation_id, agent_id, release_id)
  join private.range_agents a using (agent_id)
  join private.range_operators o using (user_id, entitlement_version, track_key)
  join private.range_releases r using (release_id)
  join private.range_manifests m on m.digest = r.digest and private.managed_track_allowed(o.track_key, m.track_key)
  join public.offering_memberships s using (offering_id)
  join private.auth_user_links l using (profile_id)
  where a.enabled and t.run_id is null and e.cancelled_at is null
    and o.enabled and l.auth_user_id = e.user_id and s.status = 'active' and s.role in ('owner', 'staff')
  order by available desc, ready.active, ready.task_active, t.trial_id
  limit 1 for no key update of a, e, t skip locked for share of s;
  if not found then return null; end if;
  v_trial := v_candidate.trial;
  -- Standalone claims already held the agent lock before discovery. A runner
  -- must recheck capacity using a fresh snapshot after acquiring that lock.
  if p_agent_id is null and not exists (
    select from private.range_ready_trials(v_trial.agent_id, v_trial.trial_id)
  ) then return null; end if;
  v_run := private.range_begin_run(v_trial.agent_id, v_candidate.release, v_candidate.manifest,
    jsonb_build_object('task_id', v_trial.task_id), v_candidate.timeout_seconds);
  v_trial.run_id := v_run.run_id;
  return v_trial;
end
$function$;

-- Both callers bind the started run to an authenticated key before commit.
create function private.range_assign_trial(p_trial private.range_evaluation_trials, p_key_id uuid, p_request uuid)
returns jsonb language plpgsql set search_path = ''
as $function$
declare
  v_assigned jsonb;
begin
  update private.range_evaluation_trials
    set run_id = p_trial.run_id, claim_id = p_request, claim_key_id = p_key_id
  where trial_id = p_trial.trial_id and run_id is null;
  if not found then raise exception 'trial already assigned'; end if;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('start', p_key_id, p_trial.run_id);
  v_assigned := private.range_live_trial(p_trial.agent_id, p_trial.run_id);
  if v_assigned is null then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  return v_assigned;
end
$function$;

create function private.range_evaluation_claim(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  -- The same agent lock covers key rotation, concurrent claims and ordinary starts.
  v_key private.range_keys := private.range_key(p_credential);
  v_request uuid;
  v_trial private.range_evaluation_trials;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"request_id":"string"}')
    or not pg_input_is_valid(p_body->>'request_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_claim'; end if;
  if exists (select from private.range_runner_leases where key_id = v_key.key_id) then
    return '{"trial":null}'::jsonb;
  end if;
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
  v_trial := private.range_start_trial(v_key.agent_id);
  if v_trial.run_id is null then return '{"trial":null}'::jsonb; end if;
  return jsonb_build_object('trial', private.range_assign_trial(v_trial, v_key.key_id, v_request));
end
$function$;
