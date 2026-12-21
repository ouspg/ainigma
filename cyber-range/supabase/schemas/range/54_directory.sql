-- Keep saved settings private, including historical copies of a formerly shared agent.
create table private.range_agent_runners (
  agent_id uuid not null references private.range_agents (agent_id),
  user_id uuid not null references auth.users (id) on delete cascade,
  runner jsonb not null check (private.jsonb_matches_object_shape(runner,
    '{"configuration":"object","max_parallel_challenges":"number","max_parallel_repetitions":"number"}')),
  revision uuid not null default gen_random_uuid(),
  primary key (agent_id, user_id)
);
create index range_agent_runners_user_idx on private.range_agent_runners (user_id);

create function private.range_agent_summary(p_agent private.range_agents, p_user_id uuid)
returns jsonb language sql stable set search_path = ''
begin atomic
  select jsonb_build_object('agent_id', p_agent.agent_id, 'name', p_agent.name, 'enabled', p_agent.enabled)
    || coalesce((
      select jsonb_build_object('runner', r.runner, 'runner_revision', r.revision)
      from private.range_agent_runners r where r.agent_id = p_agent.agent_id and r.user_id = p_user_id
    ), '{}'::jsonb);
end;

create function private.range_save_agent_runner(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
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
    and private.range_agent_owner(agent_id) = v_operator.user_id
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

-- Use stable, scoped cursors. The next cursor is the final visible ID,
-- and the extra row only indicates whether there is another page.
create function private.range_list_agents(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_after text := '';
  v_agents jsonb;
  v_next uuid;
begin
  if p_body->>'after' is not null then
    select name into v_after from private.range_agents
    where track_key = v_operator.track_key and private.range_agent_owner(agent_id) = v_operator.user_id and agent_id = (p_body->>'after')::uuid;
    if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  end if;
  select coalesce(jsonb_agg(private.range_agent_summary(page.agent, v_operator.user_id)
    order by page.name), '[]'::jsonb) into v_agents
  from (
    select a as agent, a.name from private.range_agents a
    where track_key = v_operator.track_key and private.range_agent_owner(agent_id) = v_operator.user_id and name > v_after
    order by name limit 51
  ) page;
  if jsonb_array_length(v_agents) > 50 then
    v_next := (v_agents->49->>'agent_id')::uuid;
    v_agents := v_agents - 50;
  end if;
  return jsonb_build_object('agents', v_agents, 'next_after', v_next);
end
$function$;

create function private.range_agent_detail(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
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
    and private.range_agent_owner(agent_id) = v_operator.user_id
  for share;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if v_after is not null then
    select created_at into v_created from private.range_keys
    where key_id = v_after and agent_id = v_agent.agent_id
      and private.range_key_owner(key_id) = v_operator.user_id;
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
    where k.agent_id = v_agent.agent_id and private.range_key_owner(k.key_id) = v_operator.user_id and (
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
    where u.agent_id = v_agent.agent_id and u.deleted_at is null
      and private.range_offering_access(v_operator.user_id, r.offering_id)
      and private.range_run_owner(u) = v_operator.user_id
    order by u.started_at desc, u.run_id desc limit 20
  ) recent;
  return jsonb_build_object('agent', private.range_agent_summary(v_agent, v_operator.user_id),
    'keys', v_keys, 'next_after', v_next, 'runs', v_runs);
end
$function$;
