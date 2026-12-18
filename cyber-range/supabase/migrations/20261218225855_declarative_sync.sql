SET local check_function_bodies = off;

CREATE TABLE "private"."range_agent_runners" (
  "agent_id" uuid  NOT NULL,
  "user_id"  uuid  NOT NULL,
  "runner"   jsonb NOT NULL,
  "revision" uuid  NOT NULL DEFAULT gen_random_uuid(),
  CONSTRAINT "range_agent_runners_pkey" PRIMARY KEY (agent_id, user_id),
  CONSTRAINT "range_agent_runners_runner_check"
    CHECK (private.jsonb_matches_object_shape(runner, '{"configuration": "object", "max_parallel_challenges": "number", "max_parallel_repetitions": "number"}'::jsonb))
);

ALTER TABLE "private"."range_agent_runners"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_agent_runners"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.range_agent (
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
  v_agent_id uuid;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"name":"string"}', '{"runner":"object"}')
    or char_length(p_body->>'name') not between 1 and 64 or p_body->>'name' <> btrim(p_body->>'name')
    or p_body->>'name' ~ '[[:cntrl:]]'
  then raise sqlstate 'PT400' using message = 'invalid_agent'; end if;
  insert into private.range_agents (name, track_key) values (p_body->>'name', v_operator.track_key)
  on conflict do nothing returning agent_id into v_agent_id;
  if not found then raise sqlstate 'PT409' using message = 'name_taken'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('agent', v_operator.user_id, v_agent_id);
  if p_body ? 'runner' then
    perform private.range_save_agent_runner(p_credential,
      jsonb_build_object('agent_id', v_agent_id, 'runner', p_body->'runner'));
  end if;
  return jsonb_build_object('agent_id', v_agent_id);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_agent_detail (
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
  v_agent private.range_agents;
  v_after uuid := (p_body->>'after')::uuid;
  v_created timestamptz;
  v_next uuid;
  v_keys jsonb;
  v_runs jsonb;
begin
  select * into v_agent from private.range_agents
  where agent_id = (p_body->>'agent_id')::uuid and track_key = v_operator.track_key
  for share;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if v_after is not null then
    select created_at into v_created from private.range_keys
    where key_id = v_after and agent_id = v_agent.agent_id;
    if not found then raise sqlstate 'PT404' using message = 'key_not_found'; end if;
  end if;
  select coalesce(jsonb_agg(page order by page.created_at desc nulls last, page.key_id desc),
    '[]'::jsonb) into v_keys
  from (
    select k.key_id, k.name, k.created_at, k.last_used_at, k.expires_at, k.revoked_at,
      case when k.revoked_at is not null then 'revoked'
           when k.expires_at <= statement_timestamp() then 'expired'
           else 'active' end as status
    from private.range_keys k
    where k.agent_id = v_agent.agent_id and (
      v_after is null or (coalesce(k.created_at, '-infinity'::timestamptz), k.key_id)
        < (coalesce(v_created, '-infinity'::timestamptz), v_after)
    )
    order by k.created_at desc nulls last, k.key_id desc limit 51
  ) page;
  if jsonb_array_length(v_keys) > 50 then
    v_next := (v_keys->49->>'key_id')::uuid;
    v_keys := v_keys - 50;
  end if;

  -- Catalog authority alone is insufficient to disclose run history.
  select coalesce(jsonb_agg(recent order by recent.started_at desc, recent.run_id desc), '[]'::jsonb)
  into v_runs
  from (
    select u.run_id, u.release_id, u.started_at, private.range_run_status(u) as status
    from private.range_runs u
    join private.range_releases r using (release_id)
    join public.offering_memberships m using (offering_id)
    join private.auth_user_links l on l.profile_id = m.profile_id
    where u.agent_id = v_agent.agent_id and l.auth_user_id = v_operator.user_id
      and m.status = 'active' and m.role in ('owner', 'staff')
    order by u.started_at desc, u.run_id desc limit 20
  ) recent;
  return jsonb_build_object('agent', private.range_agent_summary(v_agent, v_operator.user_id),
    'keys', v_keys, 'next_after', v_next, 'runs', v_runs);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_agent_summary (
  p_agent   private.range_agents,
  p_user_id uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   (jsonb_build_object('agent_id', (p_agent).agent_id, 'name', (p_agent).name, 'enabled', (p_agent).enabled) || COALESCE(( SELECT jsonb_build_object('runner', r.runner,
   'runner_revision', r.revision) AS jsonb_build_object
            FROM private.range_agent_runners r
           WHERE ((r.agent_id = (range_agent_summary.p_agent).agent_id) AND (r.user_id = range_agent_summary.p_user_id))), '{}'::jsonb));
END;

ALTER FUNCTION "private"."range_agent_summary"(private.range_agents, uuid) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.range_evaluation_policy()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   '{"max_tasks": 64, "max_trials": 100, "max_active_runs": 4, "max_repetitions": 20, "max_configurations": 8, "max_iteration_limit": 1000000, "max_timeout_seconds": 3600}'::jsonb
  AS jsonb;
END;

CREATE OR REPLACE FUNCTION private.range_list_agents (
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
  v_after text := '';
  v_agents jsonb;
  v_next uuid;
begin
  if p_body->>'after' is not null then
    select name into v_after from private.range_agents
    where track_key = v_operator.track_key and agent_id = (p_body->>'after')::uuid;
    if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  end if;
  select coalesce(jsonb_agg(private.range_agent_summary(page.agent, v_operator.user_id)
    order by page.name), '[]'::jsonb) into v_agents
  from (
    select a as agent, a.name from private.range_agents a
    where track_key = v_operator.track_key and name > v_after
    order by name limit 51
  ) page;
  if jsonb_array_length(v_agents) > 50 then
    v_next := (v_agents->49->>'agent_id')::uuid;
    v_agents := v_agents - 50;
  end if;
  return jsonb_build_object('agents', v_agents, 'next_after', v_next);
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
  v_after uuid;
  v_release uuid;
  v_page jsonb;
  v_next uuid;
begin
  if not private.jsonb_matches_object_shape(p_body, '{}', '{"after":"string","release_id":"string"}')
    or (p_body ? 'after' and p_body ? 'release_id')
    or (p_body->>'after' is not null and not pg_input_is_valid(p_body->>'after', 'uuid'))
    or (p_body ? 'release_id' and pg_input_is_valid(p_body->>'release_id', 'uuid') is not true)
  then raise sqlstate 'PT400' using message = 'invalid_release_filter'; end if;
  v_after := (p_body->>'after')::uuid;
  v_release := (p_body->>'release_id')::uuid;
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
    where visible and (v_release is null or release_id = v_release)
      and (v_after is null or (created_at, release_id) <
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
        'rate_limit_enabled', coalesce(p.rate_limit_enabled,
          (i.contract#>>'{ingress_policy,rate_limit_enabled}')::boolean, true),
        'max_concurrent_sessions', coalesce(p.max_concurrent_sessions::integer,
          (i.contract#>>'{ingress_policy,max_concurrent_sessions}')::integer, 8),
        'bucket_capacity', coalesce(p.bucket_capacity::integer,
          (i.contract#>>'{ingress_policy,bucket_capacity}')::integer, 60),
        'refill_tokens', coalesce(p.refill_tokens::integer,
          (i.contract#>>'{ingress_policy,refill_tokens}')::integer, 60),
        'refill_period_seconds', coalesce(p.refill_period_seconds::integer,
          (i.contract#>>'{ingress_policy,refill_period_seconds}')::integer, 60),
        'rolling_hour_limit', coalesce(p.rolling_hour_limit::integer,
          (i.contract#>>'{ingress_policy,rolling_hour_limit}')::integer, 1000)) order by i.item_no)
      from private.range_manifest_items(h.task, h.image_digest) i
      join private.tasks t on t.track_release_id = h.release_id and t.offering_id = h.offering_id
        and t.task_key = i.contract->>'task_key'
      left join private.task_ingress_policies p on p.task_id = t.id
        and p.revision = t.ingress_policy_revision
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

CREATE OR REPLACE FUNCTION private.range_save_agent_runner (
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
  v_agent private.range_agents;
  v_current private.range_agent_runners;
  v_runner jsonb := p_body->'runner';
begin
  if not private.jsonb_matches_object_shape(p_body,
      '{"agent_id":"string","runner":"object"}', '{"expected_revision":"string"}')
    or not pg_input_is_valid(p_body->>'agent_id', 'uuid')
    or (p_body ? 'expected_revision' and pg_input_is_valid(p_body->>'expected_revision', 'uuid') is not true)
    or not private.jsonb_matches_object_shape(v_runner,
      '{"configuration":"object","max_parallel_challenges":"number","max_parallel_repetitions":"number"}')
    or not private.range_valid_parallelism(v_runner->'max_parallel_challenges', v_runner->'max_parallel_repetitions')
    or not private.range_valid_configuration(v_runner->'configuration',
      (private.range_evaluation_policy()->>'max_timeout_seconds')::integer)
  then raise sqlstate 'PT400' using message = 'invalid_agent_runner'; end if;

  -- The agent lock also serializes first saves and disablement. Identical
  -- retries after a lost response leave the revision and audit untouched.
  select * into v_agent from private.range_agents
  where agent_id = (p_body->>'agent_id')::uuid and track_key = v_operator.track_key
  for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if not v_agent.enabled then raise sqlstate 'PT409' using message = 'agent_disabled'; end if;
  select * into v_current from private.range_agent_runners
  where agent_id = v_agent.agent_id and user_id = v_operator.user_id;
  if v_current.runner is distinct from v_runner then
    if v_current.revision is distinct from (p_body->>'expected_revision')::uuid then
      raise sqlstate 'PT409' using message = 'runner_revision_conflict';
    end if;
    insert into private.range_agent_runners (agent_id, user_id, runner)
    values (v_agent.agent_id, v_operator.user_id, v_runner)
    on conflict (agent_id, user_id) do update set runner = excluded.runner, revision = excluded.revision;
    insert into private.range_audit (action, actor_id, resource_id)
    values ('save_agent_runner', v_operator.user_id, v_agent.agent_id);
  end if;
  return private.range_agent_summary(v_agent, v_operator.user_id);
end
$function$;

ALTER FUNCTION "private"."range_save_agent_runner"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_configuration (
  p_config      jsonb,
  p_max_timeout integer
)
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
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

ALTER FUNCTION "private"."range_valid_configuration"(jsonb, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_parallelism (
  p_challenges  jsonb,
  p_repetitions jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (NOT (EXISTS ( SELECT
            FROM ( VALUES (range_valid_parallelism.p_challenges), (range_valid_parallelism.p_repetitions)) limits(VALUE)
           WHERE
             ((NOT private.jsonb_is_nonnegative_integer(limits.value)) OR ((limits.value < '1'::jsonb) OR (limits.value > (private.range_evaluation_policy() ->
             'max_active_runs'::text)))))));
END;

ALTER FUNCTION "private"."range_valid_parallelism"(jsonb, jsonb) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."range_agent_runners"
  ADD CONSTRAINT "range_agent_runners_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_agent_runners"
  ADD CONSTRAINT "range_agent_runners_user_id_fkey" FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

CREATE INDEX range_agent_runners_user_idx ON private.range_agent_runners USING btree (user_id);

CREATE POLICY "range_agent_runners_function_access" ON "private"."range_agent_runners"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."range_agent_summary"(private.range_agents, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_save_agent_runner"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_save_agent_runner"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_valid_configuration"(jsonb, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_parallelism"(jsonb, jsonb) FROM PUBLIC;

GRANT UPDATE ("revision") ON TABLE "private"."range_agent_runners" TO "ainigma_function_owner";

GRANT UPDATE ("runner") ON TABLE "private"."range_agent_runners" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_agent_runners" TO "ainigma_function_owner";
