SET local check_function_bodies = off;

DROP INDEX "private"."range_keys_agent_idx";

DROP INDEX "private"."range_runs_agent_idx";

ALTER TABLE "private"."range_keys"
  ADD COLUMN "name" text NOT NULL DEFAULT 'Agent key'::text;

ALTER TABLE "private"."range_keys"
  ADD COLUMN "created_at" timestamp WITH time zone;

ALTER TABLE "private"."range_keys"
  ADD COLUMN "last_used_at" timestamp WITH time zone;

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
  return jsonb_build_object('agent', jsonb_build_object('agent_id', v_agent.agent_id,
    'name', v_agent.name, 'enabled', v_agent.enabled), 'keys', v_keys, 'next_after', v_next, 'runs', v_runs);
end
$function$;

ALTER FUNCTION "private"."range_agent_detail"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_disable_agent (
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
  v_agent uuid := (p_body->>'agent_id')::uuid;
  v_enabled boolean;
begin
  select enabled into v_enabled from private.range_agents
  where agent_id = v_agent and track_key = v_operator.track_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if v_enabled then
    update private.range_agents set enabled = false where agent_id = v_agent;
    update private.range_keys set revoked_at = clock_timestamp()
    where agent_id = v_agent and revoked_at is null;
    delete from private.range_target_tokens t using private.range_keys k
    where t.key_id = k.key_id and k.agent_id = v_agent;
    insert into private.range_audit (action, actor_id, resource_id)
    values ('disable_agent', v_operator.user_id, v_agent);
  end if;
  return jsonb_build_object('disabled', true);
end
$function$;

ALTER FUNCTION "private"."range_disable_agent"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_issue_key (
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
begin
  select * into v_agent from private.range_agents
  where agent_id = (p_body->>'agent_id')::uuid and track_key = v_operator.track_key
  for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if not v_agent.enabled then raise sqlstate 'PT409' using message = 'agent_disabled'; end if;
  return private.range_new_key(v_operator, v_agent.agent_id, p_body, 'Agent key');
end
$function$;

CREATE OR REPLACE FUNCTION private.range_key (
  p_credential text
)
  RETURNS private.range_keys
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys;
begin
  select k.key_id into v_key.key_id from private.range_keys k join private.range_agents a using (agent_id)
  where k.verifier = private.range_hash(p_credential) and a.enabled
    and k.revoked_at is null and k.expires_at > clock_timestamp()
  for no key update of a;
  update private.range_keys set last_used_at = clock_timestamp()
  where key_id = v_key.key_id and revoked_at is null and expires_at > clock_timestamp()
  returning * into v_key;
  if not found then
    raise sqlstate 'PT401' using message = 'agent_key_required';
  end if;
  return v_key;
end
$function$;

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
  select coalesce(jsonb_agg(page order by page.name), '[]'::jsonb) into v_agents
  from (
    select agent_id, name, enabled from private.range_agents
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

ALTER FUNCTION "private"."range_list_agents"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_new_key (
  p_operator     private.range_operators,
  p_agent_id     uuid,
  p_body         jsonb,
  p_default_name text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_name text := coalesce(p_body->>'name', p_default_name);
  v_days integer := coalesce((p_body->>'expires_in_days')::integer, 30);
  v_secret text := 'ra_' || encode(extensions.gen_random_bytes(32), 'hex');
  v_key_id uuid;
  v_created timestamptz := clock_timestamp();
begin
  if char_length(v_name) not between 1 and 64 or v_name <> btrim(v_name)
    or v_name ~ '[[:cntrl:]]' or v_days not between 1 and 365 then
    raise sqlstate 'PT400' using message = 'invalid_key_settings';
  end if;
  insert into private.range_keys (agent_id, verifier, name, created_at, expires_at)
  values (p_agent_id, private.range_hash(v_secret), v_name, v_created, v_created + make_interval(days => v_days))
  returning key_id into v_key_id;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('issue_key', p_operator.user_id, v_key_id);
  return jsonb_build_object('key_id', v_key_id, 'key', v_secret);
end
$function$;

ALTER FUNCTION "private"."range_new_key"(private.range_operators, uuid, jsonb, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_points (
  p_profile_id uuid
)
  RETURNS integer
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (COALESCE(sum(e.points_awarded_numerator), (0)::numeric))::integer
  AS "coalesce"
    FROM private.task_score_events e
   WHERE ((e.profile_id = range_points.p_profile_id) AND (e.event_kind = 'solve'::private.task_score_event_kind));
END;

ALTER FUNCTION "private"."range_points"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_report (
  p_run private.range_runs
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select jsonb_build_object(
    'run_id', p_run.run_id, 'release_id', r.release_id, 'agent_id', p_run.agent_id, 'task_id', r.task_id,
    'agent_name', a.name, 'status', private.range_run_status(p_run), 'rank', null,
    'elapsed_ms', greatest(0, floor(extract(epoch from
      least(coalesce(p_run.closed_at, statement_timestamp()), p_run.deadline_at) - p_run.started_at) * 1000))::bigint,
    'requested_at', (select min(t.requested_at) from private.task_generations t where t.profile_id = p_run.profile_id),
    'http_requests', (select count(*) from private.task_instances i
      join private.range_audit audit on audit.action = 'admit' and audit.resource_id = i.instance_id
      where i.profile_id = p_run.profile_id),
    'started_at', p_run.started_at, 'deadline_at', p_run.deadline_at,
    'instance_id', g.instance_id,
    'target_state', case
      when g.status is null then 'not_requested'
      when g.state = 'cleanup_pending' then 'stopping'
      when g.status = 'failed' then 'failed'
      when g.state = 'stopped' or g.status in ('cancelled', 'superseded') then 'stopped'
      when least(p_run.deadline_at, g.expires_at) <= statement_timestamp() then 'expired'
      when g.state = 'ready' then 'ready'
      when g.state = 'provisioning' then 'provisioning' else 'queued' end,
    'ready_at', (select min(i.ready_at) from private.task_instances i where i.profile_id = p_run.profile_id),
    'attempts', (select count(*) from private.task_submissions s where s.profile_id = p_run.profile_id),
    'solved_at', (select min(e.created_at) from private.task_score_events e
      where e.profile_id = p_run.profile_id and e.event_kind = 'solve'),
    'points', private.range_points(p_run.profile_id), 'output_tokens', sample.counters->'output_tokens',
    'input_tokens', sample.counters->'input_tokens', 'cache_read_tokens', sample.counters->'cache_read_tokens',
    'cache_hit_percent', (sample.counters->>'cache_read_tokens')::numeric * 100 /
      nullif((sample.counters->>'input_tokens')::numeric, 0)
  )
  from private.range_releases r
  join private.range_agents a on a.agent_id = p_run.agent_id
  left join lateral (
    select t.status, i.instance_id, i.state, i.expires_at
    from private.task_generations t left join private.task_instances i using (generation_id)
    where t.profile_id = p_run.profile_id order by t.requested_at desc, i.created_at desc limit 1
  ) g on true
  left join lateral (
    select s.counters from private.range_snapshots s where s.run_id = p_run.run_id
    order by s.sequence desc limit 1
  ) sample on true
  where r.release_id = p_run.release_id;
$function$;

CREATE OR REPLACE FUNCTION private.range_retire_key (
  p_operator private.range_operators,
  p_key_id   uuid,
  p_rotate   boolean
)
  RETURNS private.range_keys
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_enabled boolean;
  v_key private.range_keys;
begin
  select a.enabled into v_enabled from private.range_agents a
  join private.range_keys k using (agent_id)
  where k.key_id = p_key_id and a.track_key = p_operator.track_key
  for no key update of a;
  if not found then raise sqlstate 'PT404' using message = 'key_not_found'; end if;

  update private.range_keys set revoked_at = clock_timestamp()
  where key_id = p_key_id and revoked_at is null
    and (not p_rotate or (v_enabled and expires_at > clock_timestamp()))
  returning * into v_key;
  if not found then
    if p_rotate then raise sqlstate 'PT409' using message = 'key_inactive'; end if;
    return null;
  end if;
  delete from private.range_target_tokens where key_id = p_key_id;
  insert into private.range_audit (action, actor_id, resource_id)
  values (case when p_rotate then 'rotate_key' else 'revoke_key' end, p_operator.user_id, p_key_id);
  return v_key;
end
$function$;

ALTER FUNCTION "private"."range_retire_key"(private.range_operators, uuid, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_revoke_key (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform private.range_retire_key(private.range_operator(p_credential), (p_body->>'key_id')::uuid, false);
  return jsonb_build_object('revoked', true);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_rotate_key (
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
  v_previous private.range_keys := private.range_retire_key(v_operator, (p_body->>'key_id')::uuid, true);
begin
  return private.range_new_key(v_operator, v_previous.agent_id, p_body, v_previous.name);
end
$function$;

ALTER FUNCTION "private"."range_rotate_key"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_run_status (
  p_run private.range_runs
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select case when p_run.status = 'running' and p_run.deadline_at <= statement_timestamp()
    then 'expired' else p_run.status end;
$function$;

ALTER FUNCTION "private"."range_run_status"(private.range_runs) OWNER TO "ainigma_function_owner";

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
  where r.release_id = v_release and m.track_key = v_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_offering);
  -- Score every eligible profile in the same statement. Only expand the
  -- displayed rows into reports, preserving the rank of ties at the cutoff.
  with cohort as (
    select u as evaluation,
      case private.range_run_status(u)
        when 'running' then 'provisional'
        when 'cancelled' then 'cancelled'
        else 'ranked'
      end as bucket,
      private.range_points(u.profile_id) as points
    from private.range_runs u where u.release_id = v_release
  ), ordered as (
    select evaluation, bucket,
      rank() over (partition by bucket order by points desc) as place,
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

ALTER TABLE "private"."range_keys"
  ADD CONSTRAINT "range_keys_name_check" CHECK ((((char_length(name) >= 1) AND (char_length(name) <= 64)) AND (name = btrim(name)) AND (name !~ '[[:cntrl:]]'::text)));

CREATE INDEX range_audit_admission_idx ON private.range_audit USING btree (resource_id)
  WHERE (action = 'admit'::text);

CREATE INDEX range_keys_agent_idx ON private.range_keys USING btree (agent_id, created_at DESC NULLS LAST, key_id DESC);

CREATE INDEX range_runs_agent_idx ON private.range_runs USING btree (agent_id, started_at DESC, run_id DESC);

CREATE INDEX range_target_tokens_key_idx ON private.range_target_tokens USING btree (key_id);

REVOKE ALL ON FUNCTION "private"."range_agent_detail"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_agent_detail"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_disable_agent"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_disable_agent"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_list_agents"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_list_agents"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_new_key"(private.range_operators, uuid, jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_points"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_retire_key"(private.range_operators, uuid, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_rotate_key"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_rotate_key"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_run_status"(private.range_runs) FROM PUBLIC;
