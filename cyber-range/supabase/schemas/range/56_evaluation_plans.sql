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
  pricing jsonb,
  configurations jsonb not null check (jsonb_array_length(configurations) > 0),
  created_at timestamptz not null default clock_timestamp(),
  cancelled_at timestamptz,
  max_parallel_challenges integer not null default 1 check (max_parallel_challenges > 0),
  max_parallel_repetitions integer not null default 1 check (max_parallel_repetitions > 0),
  unique (user_id, request_id),
  unique (evaluation_id, agent_id)
);
create index range_evaluations_history_idx on private.range_evaluations (created_at desc, evaluation_id desc);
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

-- Model IDs are opaque storage keys. The connector owns provider-specific syntax.
create function private.range_model_token(p_value text)
returns boolean language sql immutable set search_path = ''
begin atomic
  select p_value is not null and p_value collate "C" ~ '^[!-~]{1,128}$';
end;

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
    and private.range_model_token(p_config->>'model')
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
  v_card jsonb := p_body->'rate_card';
  v_id uuid := private.range_find_evaluation(v_operator, p_body - 'rate_card');
  v_release private.range_releases;
  v_duration integer;
  v_configs jsonb := p_body->'configurations';
  v_policy jsonb := private.range_evaluation_policy();
  v_challenges jsonb := coalesce(p_body->'max_parallel_challenges', '1'::jsonb);
  v_repetitions jsonb := coalesce(p_body->'max_parallel_repetitions', '1'::jsonb);
  v_tasks uuid[];
begin
  p_body := p_body - 'rate_card';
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
    and track_key = v_operator.track_key
    and private.range_agent_owner(agent_id) = v_operator.user_id for no key update;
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
    agent_id, release_id, configurations, pricing, max_parallel_challenges, max_parallel_repetitions)
  values (v_operator.user_id, v_operator.entitlement_version, (p_body->>'request_id')::uuid,
    private.range_evaluation_fingerprint(p_body), v_agent, v_release.release_id, v_configs,
    (select jsonb_agg(private.range_price_terms(v_operator.user_id, v_card, value) order by ordinality)
      from jsonb_array_elements(v_configs) with ordinality),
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

-- Anyone with access to the release can read the plan. Mutations also
-- require the original creator's identity.
create function private.range_visible_evaluation(p_operator private.range_operators, p_body jsonb)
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
    and private.managed_track_allowed(p_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  perform private.range_require_staff(p_operator.user_id, v_offering);
  return v_id;
end
$function$;

create function private.range_owned_evaluation(p_operator private.range_operators, p_body jsonb)
returns uuid language plpgsql set search_path = ''
as $function$
declare
  v_id uuid := private.range_visible_evaluation(p_operator, p_body);
begin
  if not exists (select from private.range_evaluations where evaluation_id = v_id and user_id = p_operator.user_id)
  then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  return v_id;
end
$function$;

-- Prefer the actual plan creator or manual start. For direct runs, the
-- immutable key issuance identifies the actor even for formerly shared agents.
create function private.range_run_owner(p_run private.range_runs)
returns uuid language sql stable strict set search_path = ''
begin atomic
  select coalesce(
    (select e.user_id from private.range_evaluation_trials t join private.range_evaluations e using (evaluation_id)
      where t.run_id = p_run.run_id),
    (select s.user_id from private.range_operator_starts s where s.run_id = p_run.run_id),
    (select case when count(*) = 1 then private.range_key_owner(min(actor_id::text)::uuid) end
      from private.range_audit where action = 'start' and resource_id = p_run.run_id)
  );
end;

-- Only another key of the same operator may continue ordinary work. A trial belongs
-- exclusively to its claiming key, including after closure. Older trials
-- recorded that exact key in the immutable start audit in the same commit.
create function private.range_key_can_access_run(p_run_id uuid, p_key_id uuid)
returns boolean language sql stable set search_path = ''
begin atomic
  select coalesce((
    select coalesce(t.claim_key_id, (
      select case when count(*) = 1 then min(a.actor_id::text)::uuid end
      from private.range_audit a where a.resource_id = t.run_id and a.action = 'start'
    )) is not distinct from p_key_id
    from private.range_evaluation_trials t where t.run_id = p_run_id
  ), exists (
    select from private.range_runs r where r.run_id = p_run_id and r.deleted_at is null
      and private.range_run_owner(r) = private.range_key_owner(p_key_id)
  ));
end;

-- Server-supplied rate sources are pinned to the original plan.
-- Only a unique official endpoint and model match is eligible for pricing.
create function private.range_price_terms(p_owner uuid, p_card jsonb, p_config jsonb)
returns jsonb language plpgsql stable strict set search_path = ''
as $function$
declare
  v_provider text := p_config->>'provider';
  v_source jsonb;
begin
  if v_provider like 'compatible-_%' then
    -- Older bundled cards only supported OpenRouter.
    select coalesce(p_card->'providers', '{"https://openrouter.ai/api/v1":"openrouter"}'::jsonb)
      ->>rtrim(base_url,'/') into v_provider
    from private.range_compatible_endpoints
    where user_id = p_owner and 'compatible-' || profile = v_provider and revision is not null;
    if v_provider is null then return null; end if;
  elsif v_provider is distinct from 'chatgpt' then return null; end if;
  select case when count(*) = 1 then jsonb_agg(s.value || jsonb_build_object('models',jsonb_build_array(m.value)))->0 end
    into v_source from jsonb_array_elements(p_card->'sources') s
    cross join lateral jsonb_array_elements(s.value->'models') m
    where s.value->>'provider' = v_provider and m.value->>'model' = p_config->>'model';
  if v_source is null then return null; end if;
  return jsonb_build_object('card', jsonb_build_object('revision',p_card->'revision',
      'sources',jsonb_build_array(v_source)),
    'provider', v_provider, 'model', p_config->'model', 'tariff', v_source->'tariff');
end
$function$;

-- A queued trial has no run yet. Keep its pinned rates visible before the
-- first snapshot without turning unreported counters into measured zeros.
create function private.range_pricing(p_run private.range_runs, p_terms jsonb)
returns jsonb language sql stable set search_path = ''
begin atomic
  select p_terms || jsonb_build_object(
    'coverage', case when trial.status = 'completed' then 'final_direct' else 'incomplete' end,
    'input_tokens', counters->'input_tokens', 'output_tokens', counters->'output_tokens',
    'cache_read_tokens', counters->'cache_read_tokens', 'cache_write_tokens', counters->'cache_write_tokens',
    'reasoning_tokens', counters->'reasoning_tokens')
  from (values (p_run.run_id, private.range_run_status(p_run))) trial(run_id, status)
  left join lateral (
    select s.counters from private.range_snapshots s
    where s.run_id = trial.run_id order by s.sequence desc limit 1
  ) sample on true
  where jsonb_typeof(p_terms) = 'object' and p_run.deleted_at is null
    and (trial.run_id is null or trial.status = 'running' or sample.counters is not null);
end;

-- Benchmark selection needs a stable equality key within one release.
-- A peer's grouping ID must not resolve to a private agent directory entry.
create function private.range_report_agent(p_agent uuid, p_release uuid, p_owner uuid, p_viewer uuid)
returns jsonb language sql stable set search_path = ''
begin atomic
  select case when p_owner = p_viewer and private.range_agent_owner(p_agent) = p_viewer
    then jsonb_build_object('agent_id',p_agent)
    else jsonb_build_object('agent_private',true,'agent_id',
      left(encode(private.range_hash(p_release::text || ':' || p_agent::text),'hex'),32)::uuid)
    end;
end;

create function private.range_operator_report(p_run private.range_runs, p_viewer uuid)
returns jsonb language plpgsql stable set search_path = ''
as $function$
declare
  v_owner uuid := private.range_run_owner(p_run);
  v_report jsonb := private.range_report(p_run);
  v_config jsonb;
  v_pricing jsonb;
begin
  select e.configurations->t.configuration_index, private.range_pricing(p_run,e.pricing->t.configuration_index)
  into v_config, v_pricing from private.range_evaluation_trials t
  join private.range_evaluations e using (evaluation_id) where t.run_id = p_run.run_id;
  if found then
    v_report := v_report || jsonb_build_object('configuration',
      jsonb_strip_nulls(jsonb_build_object('model',v_config->'model','harness',v_config->'harness',
        'effort',v_config->'effort')), 'pricing',v_pricing);
  end if;
  v_report := v_report || private.range_report_agent(p_run.agent_id,p_run.release_id,v_owner,p_viewer);
  if v_report ? 'agent_private' then
    -- Share only the explicit outcome code. Never forward diagnostics or stream text.
    v_report := v_report || jsonb_build_object('agent_name','Private agent','instance_id',null,
      'reason',case when p_run.status = 'completed' and p_run.close_reason = 'refuse_task'
        then 'refuse_task' end);
  end if;
  return v_report || jsonb_build_object('operator_id',v_owner,'operator_name',private.range_operator_name(v_owner));
end
$function$;

create function private.range_evaluation_summary(p_plan private.range_evaluations, p_viewer uuid)
returns jsonb language sql stable set search_path = ''
as $function$
  select private.range_report_agent(p_plan.agent_id,p_plan.release_id,p_plan.user_id,p_viewer) || jsonb_build_object(
    'evaluation_id', p_plan.evaluation_id,
    'operator_id',p_plan.user_id,'operator_name',private.range_operator_name(p_plan.user_id),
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
  if not private.jsonb_matches_object_shape(p_body, '{}', '{"after":"string","operator_id":"string"}')
    or (p_body ? 'operator_id' and not pg_input_is_valid(p_body->>'operator_id','uuid')) then
    raise sqlstate 'PT400' using message = 'invalid_evaluation';
  end if;
  if p_body->>'after' is not null then
    v_after := private.range_visible_evaluation(v_operator, jsonb_build_object('evaluation_id', p_body->'after'));
    select created_at into v_created from private.range_evaluations where evaluation_id = v_after
      and (not p_body ? 'operator_id' or user_id = (p_body->>'operator_id')::uuid);
    if not found then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  end if;
  select jsonb_agg(private.range_evaluation_summary(plan,v_operator.user_id) || jsonb_build_object('configurations', (
    select jsonb_agg(jsonb_build_object('model', c.value->'model', 'harness', c.value->'harness') order by c.ordinality)
    from jsonb_array_elements((plan).configurations) with ordinality as c
  )) order by (plan).created_at desc, (plan).evaluation_id desc)
  into v_page from (
    select e as plan from private.range_evaluations e
    join private.range_releases r using (release_id)
    join private.range_manifests m using (digest)
    where private.managed_track_allowed(v_operator.track_key, m.track_key)
      and private.range_offering_access(v_operator.user_id,r.offering_id)
      and (not p_body ? 'operator_id' or e.user_id = (p_body->>'operator_id')::uuid)
      and (v_after is null or (e.created_at, e.evaluation_id) < (v_created, v_after))
    order by e.created_at desc, e.evaluation_id desc limit 31
  ) page;
  if jsonb_array_length(v_page) > 30 then
    v_next := (v_page#>>'{29,evaluation_id}')::uuid;
    v_page := v_page - 30;
  end if;
  return jsonb_build_object('evaluations', coalesce(v_page, '[]'::jsonb), 'next_after', v_next,
    'operators', (select coalesce(jsonb_agg(jsonb_build_object('operator_id',user_id,
      'operator_name',coalesce(private.range_operator_name(user_id),'Unknown operator')) order by user_id),'[]'::jsonb)
      from (select distinct e.user_id from private.range_evaluations e join private.range_releases r using(release_id)
        where private.range_offering_access(v_operator.user_id,r.offering_id)) authors));
end
$function$;

create function private.range_evaluation_get(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_id uuid := private.range_visible_evaluation(v_operator, p_body);
  v_result jsonb;
begin
  -- Read status and every score in a single snapshot, even during closure.
  select private.range_evaluation_summary(e,v_operator.user_id) - 'trial_count' - 'finished_count'
    || jsonb_build_object('configurations', case when e.user_id = v_operator.user_id then e.configurations else
      (select jsonb_agg(case when value->>'provider' like 'compatible-_%'
        then value || '{"provider":"private"}'::jsonb else value end order by ordinality)
       from jsonb_array_elements(e.configurations) with ordinality) end, 'trials', (
      select jsonb_agg(jsonb_build_object(
        'configuration_index', t.configuration_index, 'repetition', t.repetition,
        'task_id', t.task_id, 'task_key', a.task_key, 'run_id', r.run_id,
        'pricing', case when r.run_id is not null or (t.run_id is null and e.cancelled_at is null)
          then private.range_pricing(r,e.pricing->t.configuration_index) end,
        'deleted', t.run_id is not null and r.run_id is null,
        'status', case when t.run_id is not null and r.run_id is null then 'cancelled' else coalesce(private.range_run_status(r),
          case when e.cancelled_at is null then 'queued' else 'cancelled' end) end,
        'reason', case when t.run_id is not null and r.run_id is null then 'Run deleted'
          when e.user_id <> v_operator.user_id then null when r.run_id is null then
          case when e.cancelled_at is not null then 'Evaluation cancelled' else null end
          else private.range_run_reason(r) end,
        'points', case when r.run_id is not null then private.range_awarded_points(r.profile_id, t.task_id) end,
        'max_points', v.points_numerator,
        'elapsed_ms', private.range_duration_ms(r.started_at, private.range_run_cutoff(r)))
        || settings.limits order by t.trial_id)
      from private.range_evaluation_trials t
      join private.tasks a on a.id = t.task_id
      join private.range_release_task_limits(e.release_id) settings on settings.task_key = a.task_key
      join private.task_versions v on v.id = a.task_version_id
      left join private.range_runs r on r.run_id = t.run_id and r.deleted_at is null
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

create function private.range_clear_evidence(p_runs uuid[])
returns void language plpgsql set search_path = ''
as $function$
begin
  delete from private.range_requests where run_id = any(p_runs);
  delete from private.range_snapshots where run_id = any(p_runs);
  delete from private.range_activity_events where run_id = any(p_runs);
  delete from private.range_stream_events where run_id = any(p_runs);
  delete from private.range_operator_starts where run_id = any(p_runs);
end
$function$;

-- Keep a terminal trial's run link so the scheduler can never requeue it.
-- Remove evidence and the diagnostic reason, and exclude it from reports.
create function private.range_delete_run(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_release uuid := private.range_run_release(v_operator,p_body);
  v_run private.range_runs;
begin
  select * into v_run from private.range_runs r where r.run_id = (p_body->>'run_id')::uuid
    and r.release_id = v_release and r.deleted_at is null
    and private.range_run_owner(r) = v_operator.user_id for update;
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  if v_run.status = 'running' then raise sqlstate 'PT409' using message = 'run_active'; end if;
  perform private.range_clear_evidence(array[v_run.run_id]);
  update private.range_runs set deleted_at = clock_timestamp(), close_reason = null where run_id = v_run.run_id;
  insert into private.range_audit (action,actor_id,resource_id) values ('run_delete',v_operator.user_id,v_run.run_id);
  return jsonb_build_object('run_id',v_run.run_id);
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
  perform private.range_clear_evidence(v_runs);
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
    'configuration', e.configurations->t.configuration_index) || (settings.limits - 'sandbox_limits')
  from private.range_evaluation_trials t
  join private.range_evaluations e using (evaluation_id, agent_id)
  join private.range_runs r using (run_id, agent_id, release_id, task_id)
  join private.tasks a on a.id = t.task_id
  join lateral private.range_release_task_limits(e.release_id) settings on settings.task_key = a.task_key
  where t.agent_id = p_agent_id and r.run_id = p_run_id and e.cancelled_at is null
    and r.status = 'running' and r.deadline_at > clock_timestamp();
end;

-- Resolve the verified live assignment, never an owner supplied by the runner.
create function private.range_evaluation_plan_owner(p_credential text, p_run_id uuid, p_model text, p_effort text)
returns uuid language plpgsql security definer set search_path = ''
as $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_owner uuid;
begin
  select e.user_id into v_owner from private.range_evaluation_trials t
  join private.range_evaluations e using (evaluation_id,agent_id)
  join private.range_operators o using (user_id,entitlement_version)
  join private.range_releases rel using (release_id)
  where t.run_id = p_run_id and t.agent_id = v_key.agent_id and o.enabled
    and private.range_key_can_access_run(p_run_id,v_key.key_id)
    and private.range_live_trial(t.agent_id,t.run_id) is not null
    and private.range_offering_access(e.user_id,rel.offering_id)
    and e.configurations->t.configuration_index->>'provider' = 'chatgpt'
    and e.configurations->t.configuration_index->>'model' = p_model
    and e.configurations->t.configuration_index->>'effort' is not distinct from p_effort;
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  return v_owner;
end
$function$;

-- Reserve one paid inference before releasing the transaction. A live
-- trial may make backend-mediated provider calls without a fixed request cap.
create function private.range_evaluation_inference(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_run uuid;
  v_owner uuid;
  v_trial jsonb;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"run_id":"string"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_run'; end if;
  select r.run_id, e.user_id into v_run, v_owner
  from private.range_evaluation_trials t join private.range_evaluations e using (evaluation_id, agent_id)
  join private.range_runs r using (run_id, agent_id, release_id, task_id)
  join private.range_operators o using (user_id, entitlement_version)
  join private.range_releases rel on rel.release_id = r.release_id
  where r.run_id = (p_body->>'run_id')::uuid and r.agent_id = v_key.agent_id
    and private.range_key_can_access_run(r.run_id, v_key.key_id)
    and e.cancelled_at is null
    and o.enabled and private.range_offering_access(e.user_id, rel.offering_id)
    and e.configurations->t.configuration_index->>'provider' like 'compatible-_%'
  for update of r;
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
  if v_trial is null then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  return jsonb_build_object('owner_id', v_owner, 'trial', v_trial);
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
  where a.enabled and t.run_id is null and e.cancelled_at is null
    and o.enabled and private.range_offering_access(e.user_id,r.offering_id)
    and private.range_agent_owner(a.agent_id) is not null
    and (p_agent_id is null or private.range_agent_owner(a.agent_id) = e.user_id)
  order by available desc, ready.active, ready.task_active, t.trial_id
  limit 1 for no key update of a, e, t skip locked;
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
