SET local check_function_bodies = off;

ALTER TABLE "private"."range_agents"
  DROP CONSTRAINT "range_agents_track_key_name_key";

ALTER TABLE "private"."range_provider_secrets"
  DROP CONSTRAINT "range_provider_secrets_pkey";

ALTER TABLE "private"."range_provider_secrets"
  DROP CONSTRAINT "range_provider_secrets_vault_secret_id_key";

ALTER TABLE "private"."range_runs"
  DROP CONSTRAINT "range_runs_check1";

ALTER TABLE "private"."range_runs"
  DROP CONSTRAINT "range_runs_check2";

DROP FUNCTION "private"."range_evaluation_summary"(private.range_evaluations);

ALTER TABLE "private"."range_evaluations"
  ADD COLUMN "pricing" jsonb;

ALTER TABLE "private"."range_provider_secrets"
  ADD COLUMN "user_id" uuid;

ALTER TABLE "private"."range_runs"
  ADD COLUMN "deleted_at" timestamp WITH time zone;

ALTER TABLE "private"."range_compatible_endpoints"
  ALTER COLUMN "database_login_role" DROP NOT NULL;

ALTER TABLE "private"."range_provider_secrets"
  ALTER COLUMN "database_login_role" DROP NOT NULL;

CREATE OR REPLACE FUNCTION private.range_activity_events (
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
  v_run uuid := (p_body->>'run_id')::uuid;
  v_after bigint;
  v_own boolean;
  v_before bigint;
  v_page jsonb;
  v_cursor bigint;
begin
  if p_body ? 'after' and (
    jsonb_typeof(p_body->'after') <> 'number'
    or not private.range_trace_count(p_body->'after')) then
    raise sqlstate 'PT400' using message = 'invalid_activity_query';
  end if;
  if p_body ? 'before' and (
    jsonb_typeof(p_body->'before') <> 'number'
    or not private.range_trace_count(p_body->'before')) then
    raise sqlstate 'PT400' using message = 'invalid_activity_query';
  end if;
  if p_body ? 'after' and p_body ? 'before' then
    raise sqlstate 'PT400' using message = 'invalid_activity_query';
  end if;
  v_after := (p_body->>'after')::bigint;
  v_before := (p_body->>'before')::bigint;
  perform private.range_run_release(v_operator, p_body - 'after' - 'before');
  select private.range_run_owner(r) = v_operator.user_id into v_own from private.range_runs r where run_id = v_run;
  if v_before is not null then
    with page as (
      select e.sequence, case when not coalesce(v_own,false) and e.payload->>'provider' like 'compatible-_%'
        then e.payload || '{"provider":"private"}'::jsonb else e.payload end as payload from private.range_activity_events e
      where e.run_id = v_run and e.sequence < v_before
      order by e.sequence desc limit 100
    )
    select coalesce(jsonb_agg(p.payload order by p.sequence), '[]'::jsonb), min(p.sequence)
    into v_page, v_cursor from page p;
    if v_cursor is not null and exists (
      select 1 from private.range_activity_events e
      where e.run_id = v_run and e.sequence < v_cursor
    ) then
      return jsonb_build_object('events', v_page, 'next_after', null,
        'next_before', v_cursor);
    end if;
    return jsonb_build_object('events', v_page, 'next_after', null);
  end if;
  v_after := coalesce(v_after, 0);
  with page as (
    select e.sequence, case when not coalesce(v_own,false) and e.payload->>'provider' like 'compatible-_%'
        then e.payload || '{"provider":"private"}'::jsonb else e.payload end as payload from private.range_activity_events e
    where e.run_id = v_run and e.sequence > v_after
    order by e.sequence limit 100
  )
  select coalesce(jsonb_agg(p.payload order by p.sequence), '[]'::jsonb), max(p.sequence)
  into v_page, v_after from page p;
  return jsonb_build_object('events', v_page, 'next_after', v_after);
end
$function$;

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
  perform pg_advisory_xact_lock(hashtextextended('agent:' || v_operator.user_id || ':' || (p_body->>'name'), 0));
  if exists (select from private.range_agents where track_key = v_operator.track_key
      and name = p_body->>'name' and private.range_agent_owner(agent_id) = v_operator.user_id)
  then raise sqlstate 'PT409' using message = 'name_taken'; end if;
  insert into private.range_agents (name, track_key) values (p_body->>'name', v_operator.track_key)
  returning agent_id into v_agent_id;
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

CREATE OR REPLACE FUNCTION private.range_agent_owner (
  p_agent_id uuid
)
  RETURNS uuid
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (count(*) = 1) THEN (min((range_audit.actor_id)::text))::uuid
             ELSE NULL::uuid
         END
  AS "case"
    FROM private.range_audit
   WHERE ((range_audit.resource_id = range_agent_owner.p_agent_id) AND (range_audit.action = 'agent'::text));
END;

ALTER FUNCTION "private"."range_agent_owner"(uuid) OWNER TO "ainigma_function_owner";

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
  select * into v_run from private.range_runs r
  where run_id = (p_body->>'run_id')::uuid and release_id = v_release
    and private.range_run_owner(r) = v_operator.user_id and r.deleted_at is null for update;
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  if v_run.status = 'running' and clock_timestamp() < v_run.deadline_at then
    perform private.range_finish(v_run, 'operator_cancelled', v_operator.user_id);
  elsif v_run.status <> 'cancelled' then
    raise sqlstate 'PT409' using message = 'run_closed';
  end if;
  return jsonb_build_object('run_id', v_run.run_id, 'status', 'cancelled');
end
$function$;

CREATE OR REPLACE FUNCTION private.range_clear_evidence (
  p_runs uuid[]
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  delete from private.range_requests where run_id = any(p_runs);
  delete from private.range_snapshots where run_id = any(p_runs);
  delete from private.range_activity_events where run_id = any(p_runs);
  delete from private.range_stream_events where run_id = any(p_runs);
  delete from private.range_operator_starts where run_id = any(p_runs);
end
$function$;

ALTER FUNCTION "private"."range_clear_evidence"(uuid[]) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_compatible_check_binding (
  p_entry private.range_compatible_endpoints
)
  RETURNS void
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_id uuid;
begin
  if p_entry.profile is null then return; end if;
  v_id := private.range_provider_id(p_entry.user_id, 'compatible-' || p_entry.profile);
  if v_id is null then
    raise no_data_found using message = 'range_provider_secret_missing';
  end if;
  if p_entry.database_login_role is not null and not exists (
    select from private.range_provider_secrets
    where vault_secret_id = v_id and database_login_role = p_entry.database_login_role
  ) then
    raise insufficient_privilege using message = 'range_provider_owner_ambiguous';
  end if;
end
$function$;

ALTER FUNCTION "private"."range_compatible_check_binding"(private.range_compatible_endpoints) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_compatible_list (
  p_owner uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform private.range_require_provider_owner(p_owner);
  perform private.range_compatible_check_binding(e)
  from private.range_compatible_endpoints e where user_id = p_owner and revision is not null;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'profile', profile, 'name', name, 'base_url', base_url, 'revision', revision,
      'models', models, 'efforts', efforts
    ) || jsonb_strip_nulls(jsonb_build_object(
      'connection', nullif(connection, '{}'::jsonb),
      'header_names', nullif(header_names, '[]'::jsonb),
      'model_defaults', nullif(model_defaults, '{}'::jsonb)
    )) order by profile), '[]'::jsonb)
    from private.range_compatible_endpoints
    where user_id = p_owner and revision is not null
  );
end
$function$;

CREATE OR REPLACE FUNCTION private.range_compatible_remove (
  p_owner             uuid,
  p_profile           text,
  p_expected_revision uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_entry private.range_compatible_endpoints;
  v_previous text;
begin
  perform pg_advisory_xact_lock(hashtextextended('range-compatible:' || p_owner, 0));
  perform private.range_require_provider_owner(p_owner);
  select * into v_entry from private.range_compatible_endpoints
  where user_id = p_owner and profile = p_profile and revision = p_expected_revision;
  if not found then return false; end if;
  perform private.range_compatible_check_binding(v_entry);
  v_previous := private.range_provider_read(p_owner, 'compatible-' || p_profile);
  if v_previous is null then raise no_data_found using message = 'range_provider_secret_missing'; end if;

  -- Keep the Vault reference but erase the old credential. This marker cannot
  -- authorize even an unauthenticated provider if a reader races removal.
  if not private.range_provider_store(p_owner, 'compatible-' || p_profile, '{"removed":true}', v_previous)
  then return false; end if;
  update private.range_compatible_endpoints set revision = null, name = null, models = null, efforts = null,
    connection = default, header_names = default, model_defaults = default
  where user_id = p_owner and profile = p_profile;
  return true;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_compatible_save (
  p_owner             uuid,
  p_body              jsonb,
  p_secret            text,
  p_expected_revision uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile text := p_body->>'profile';
  v_base text := p_body->>'base_url';
  v_efforts jsonb := coalesce(p_body->'efforts', '{}');
  v_connection jsonb := coalesce(p_body->'connection', '{}');
  v_header_names jsonb := coalesce(p_body->'header_names', '[]');
  v_model_defaults jsonb := coalesce(p_body->'model_defaults', '{}');
  v_model_pattern constant text := '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$';
  v_header_pattern constant text := '^[a-z0-9][a-z0-9-]{0,63}$';
  v_entry private.range_compatible_endpoints;
  v_previous text;
  v_credential jsonb;
  v_headers jsonb;
  v_active integer;
  v_total integer;
begin
  if not private.jsonb_matches_object_shape(p_body,
      '{"profile":"string","base_url":"string","name":"string","models":"array"}',
      '{"efforts":"object","connection":"object","header_names":"array","model_defaults":"object"}')
    or octet_length(p_body::text) > 524288
    or jsonb_typeof(v_efforts) <> 'object'
    or jsonb_typeof(v_model_defaults) <> 'object'
    or not private.jsonb_matches_object_shape(v_connection, '{}', '{"org_id":"string","project_id":"string"}')
    or (v_connection->>'org_id') collate "C" !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'
    or (v_connection->>'project_id') collate "C" !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'
    or not private.range_compatible_tokens(v_header_names, 16, v_header_pattern)
    or octet_length(v_base) > 512
    or v_base collate "C" !~ '^https?://([a-z0-9._-]+|\[[a-f0-9:]+\])(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)*$'
    or (p_body->>'name') collate "C" !~ '^[A-Za-z0-9+._()-]([A-Za-z0-9 +._()-]{0,126}[A-Za-z0-9+._()-])?$'
  then raise invalid_parameter_value using message = 'invalid_range_endpoint'; end if;

  if not private.range_compatible_tokens(p_body->'models', 256, v_model_pattern)
    or (select count(*) from jsonb_object_keys(v_efforts)) > 256
    or (select count(*) from jsonb_object_keys(v_model_defaults)) > 256
    or exists (
      select from jsonb_each(v_efforts) where key collate "C" !~ v_model_pattern
        or not private.range_compatible_tokens(value, 16, '^[a-z0-9][a-z0-9_-]{0,31}$')
    )
    or exists (
      select from jsonb_each(v_model_defaults)
      where key collate "C" !~ v_model_pattern or jsonb_typeof(value) <> 'object'
    )
  then raise invalid_parameter_value using message = 'invalid_range_endpoint'; end if;

  -- Never let a malformed secret appear in a cast error or in endpoint data.
  if p_secret is not null then
    if octet_length(p_secret) > 16384 or not pg_input_is_valid(p_secret, 'jsonb') then
      raise invalid_parameter_value using message = 'invalid_range_endpoint_credential';
    end if;
    v_credential := p_secret::jsonb;
    v_headers := coalesce(v_credential->'headers', '{}');
    if not private.jsonb_matches_object_shape(v_credential, '{"base_url":"string"}',
        '{"api_key":"string","headers":"object"}')
      or not v_credential ? 'api_key'
      or jsonb_typeof(v_headers) <> 'object'
      or (v_credential->>'base_url') collate "C" <> v_base
      or octet_length(v_credential->>'api_key') not between 1 and 4096
      or (v_credential->>'api_key') collate "C" ~ '[^!-~]'
    then raise invalid_parameter_value using message = 'invalid_range_endpoint_credential'; end if;

    if v_header_names is distinct from (
      select coalesce(jsonb_agg(key order by key collate "C"), '[]'::jsonb) from jsonb_object_keys(v_headers) key
    ) or exists (
      select from jsonb_each(v_headers)
      where jsonb_typeof(value) <> 'string' or octet_length(value#>>'{}') not between 1 and 2048
        or (value#>>'{}') collate "C" ~ '[^ -~]'
    ) then raise invalid_parameter_value using message = 'invalid_range_endpoint_credential'; end if;
  end if;

  -- Serialize the quota and initial profile binding for this operator.
  perform pg_advisory_xact_lock(hashtextextended('range-compatible:' || p_owner, 0));
  select * into v_entry from private.range_compatible_endpoints
  where user_id = p_owner and profile = v_profile;
  perform private.range_compatible_check_binding(v_entry);
  v_previous := private.range_provider_read(p_owner, 'compatible-' || v_profile);
  if v_entry.revision is distinct from p_expected_revision
    or v_entry.base_url <> v_base
    or (v_entry.revision is null and p_secret is null)
    or (p_secret is null and v_entry.header_names <> v_header_names)
  then return false; end if;

  if v_entry.revision is null then
    select count(revision), count(*) into v_active, v_total
    from private.range_compatible_endpoints where user_id = p_owner;
    if v_active >= 8 or (v_entry.profile is null and v_total >= 4096) then return false; end if;
  end if;

  if v_entry.profile is not null and v_previous is null then
    raise no_data_found using message = 'range_provider_secret_missing';
  end if;
  -- Older Vault entries predate endpoint metadata. Adopt one only at its
  -- original destination and reuse its Vault reference.
  if v_entry.profile is null and v_previous is not null then
    if not pg_input_is_valid(v_previous, 'jsonb') then return false; end if;
    if (v_previous::jsonb->>'base_url') collate "C" is distinct from v_base then return false; end if;
  end if;
  if p_secret is not null and not private.range_provider_store(
    p_owner, 'compatible-' || v_profile, p_secret, v_previous
  ) then return false; end if;

  insert into private.range_compatible_endpoints
    (user_id, profile, base_url, revision, name, models, efforts,
      connection, header_names, model_defaults)
  values (p_owner, v_profile, v_base, gen_random_uuid(), p_body->>'name', p_body->'models', v_efforts,
    v_connection, v_header_names, v_model_defaults)
  on conflict (user_id, profile) do update set
    revision = excluded.revision, name = excluded.name, models = excluded.models, efforts = excluded.efforts,
    connection = excluded.connection, header_names = excluded.header_names, model_defaults = excluded.model_defaults;
  return true;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_delete_run (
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

ALTER FUNCTION "private"."range_delete_run"(text, jsonb) OWNER TO "ainigma_function_owner";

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
  where agent_id = v_agent and track_key = v_operator.track_key
    and private.range_agent_owner(agent_id) = v_operator.user_id for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if v_enabled then
    update private.range_agents set enabled = false where agent_id = v_agent;
    update private.range_keys set revoked_at = clock_timestamp()
    where agent_id = v_agent and revoked_at is null;
    insert into private.range_audit (action, actor_id, resource_id)
    values ('disable_agent', v_operator.user_id, v_agent);
  end if;
  return jsonb_build_object('disabled', true);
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

CREATE OR REPLACE FUNCTION private.range_evaluation_delete (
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
        'pricing', private.range_pricing(r,e.pricing->t.configuration_index),
        'deleted', t.run_id is not null and r.run_id is null,
        'status', case when t.run_id is not null and r.run_id is null then 'cancelled' else coalesce(private.range_run_status(r),
          case when e.cancelled_at is null then 'queued' else 'cancelled' end) end,
        'reason', case when t.run_id is not null and r.run_id is null then 'Run deleted'
          when e.user_id <> v_operator.user_id then null when r.run_id is null then
          case when e.cancelled_at is not null then 'Evaluation cancelled' else null end
          else private.range_run_reason(r) end,
        'points', case when r.run_id is not null then private.range_awarded_points(r.profile_id, t.task_id) end,
        'max_points', v.points_numerator,
        'elapsed_ms', private.range_duration_ms(r.started_at, private.range_run_cutoff(r))) order by t.trial_id)
      from private.range_evaluation_trials t
      join private.tasks a on a.id = t.task_id
      join private.task_versions v on v.id = a.task_version_id
      left join private.range_runs r on r.run_id = t.run_id and r.deleted_at is null
      where t.evaluation_id = e.evaluation_id
    )) into strict v_result
  from private.range_evaluations e where e.evaluation_id = v_id;
  return v_result;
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

CREATE OR REPLACE FUNCTION private.range_evaluation_plan_owner (
  p_credential text,
  p_run_id     uuid,
  p_model      text,
  p_effort     text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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

ALTER FUNCTION "private"."range_evaluation_plan_owner"(text, uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_summary (
  p_plan   private.range_evaluations,
  p_viewer uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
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

ALTER FUNCTION "private"."range_evaluation_summary"(private.range_evaluations, uuid) OWNER TO "ainigma_function_owner";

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
    and private.range_agent_owner(agent_id) = v_operator.user_id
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
    and private.range_agent_owner(a.agent_id) is not null
    and (exists (select from private.range_runner_leases x where x.key_id = k.key_id)
      or private.range_key_owner(k.key_id) = private.range_agent_owner(a.agent_id))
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

CREATE OR REPLACE FUNCTION private.range_key_owner (
  p_key_id uuid
)
  RETURNS uuid
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (count(*) = 1) THEN (min((range_audit.actor_id)::text))::uuid
             ELSE NULL::uuid
         END
  AS "case"
    FROM private.range_audit
   WHERE ((range_audit.resource_id = range_key_owner.p_key_id) AND (range_audit.action = 'issue_key'::text));
END;

ALTER FUNCTION "private"."range_key_owner"(uuid) OWNER TO "ainigma_function_owner";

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
  if p_operation = 'start' and exists (
    select from private.range_runner_leases where key_id = v_key.key_id
  ) then raise sqlstate 'PT403' using message = 'runner_key_restricted'; end if;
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
    where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id and deleted_at is null for update;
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

CREATE OR REPLACE FUNCTION private.range_offering_access (
  p_user_id     uuid,
  p_offering_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT
            FROM ((((private.range_operators o
              JOIN private.range_releases r ON ((r.offering_id = range_offering_access.p_offering_id)))
              JOIN private.range_manifests m USING (digest))
              JOIN private.auth_user_links l ON ((l.auth_user_id = o.user_id)))
              LEFT JOIN public.offering_memberships s ON (((s.profile_id = l.profile_id) AND (s.offering_id = r.offering_id))))
           WHERE
             ((o.user_id = range_offering_access.p_user_id) AND o.enabled AND private.managed_track_allowed((o.track_key)::text, (m.track_key)::text) AND ((s.profile_id IS NULL) OR
             ((s.status = 'active'::private.offering_membership_status) AND (s.role = ANY (ARRAY['owner'::private.offering_membership_role,
             'staff'::private.offering_membership_role])))))))
  AS "exists";
END;

ALTER FUNCTION "private"."range_offering_access"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_operator_name (
  p_user_id uuid
)
  RETURNS text
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT p.display_name
    FROM (private.auth_user_links l
      JOIN public.profiles p ON ((p.id = l.profile_id)))
   WHERE (l.auth_user_id = range_operator_name.p_user_id);
END;

ALTER FUNCTION "private"."range_operator_name"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_operator_report (
  p_run    private.range_runs,
  p_viewer uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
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
      jsonb_build_object('model',v_config->'model','harness',v_config->'harness'), 'pricing',v_pricing);
  end if;
  v_report := v_report || private.range_report_agent(p_run.agent_id,p_run.release_id,v_owner,p_viewer);
  if v_report ? 'agent_private' then
    v_report := v_report || jsonb_build_object('agent_name','Private agent','reason',null,'instance_id',null);
  end if;
  return v_report || jsonb_build_object('operator_id',v_owner,'operator_name',private.range_operator_name(v_owner));
end
$function$;

ALTER FUNCTION "private"."range_operator_report"(private.range_runs, uuid) OWNER TO "ainigma_function_owner";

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
    and track_key = v_operator.track_key
    and private.range_agent_owner(agent_id) = v_operator.user_id for no key update;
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
  v_id uuid := private.range_visible_evaluation(p_operator, p_body);
begin
  if not exists (select from private.range_evaluations where evaluation_id = v_id and user_id = p_operator.user_id)
  then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  return v_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_price_terms (
  p_owner  uuid,
  p_card   jsonb,
  p_config jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  STRICT
  SET search_path TO ''
  AS $function$
declare
  v_provider text := p_config->>'provider';
  v_source jsonb;
begin
  if v_provider like 'compatible-_%' and exists (
    select from private.range_compatible_endpoints
    where user_id = p_owner and 'compatible-' || profile = v_provider and revision is not null
      and rtrim(base_url,'/') = 'https://openrouter.ai/api/v1'
  ) then v_provider := 'openrouter';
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

ALTER FUNCTION "private"."range_price_terms"(uuid, jsonb, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_pricing (
  p_run   private.range_runs,
  p_terms jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (range_pricing.p_terms || jsonb_build_object('coverage',
         CASE
             WHEN ((range_pricing.p_run).status = 'completed'::text) THEN 'final_direct'::text
             ELSE 'incomplete'::text
         END,
           'input_tokens',
           (range_snapshots.counters -> 'input_tokens'::text),
           'output_tokens',
           (range_snapshots.counters -> 'output_tokens'::text),
           'cache_read_tokens',
           (range_snapshots.counters -> 'cache_read_tokens'::text),
           'cache_write_tokens', (range_snapshots.counters -> 'cache_write_tokens'::text), 'reasoning_tokens', (range_snapshots.counters -> 'reasoning_tokens'::text)))
    FROM private.range_snapshots
   WHERE ((range_snapshots.run_id = (range_pricing.p_run).run_id) AND ((range_pricing.p_run).deleted_at IS NULL) AND (jsonb_typeof(range_pricing.p_terms) = 'object'::text))
   ORDER BY range_snapshots.sequence DESC
  LIMIT 1;
END;

ALTER FUNCTION "private"."range_pricing"(private.range_runs, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_provider_id (
  p_owner    uuid,
  p_provider text
)
  RETURNS uuid
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_ids uuid[];
begin
  if p_provider is null or p_provider collate "C" !~ '^(chatgpt|compatible-[a-z0-9][a-z0-9._-]{0,31})$' then
    raise invalid_parameter_value using message = 'invalid_range_provider';
  end if;
  perform private.range_require_provider_owner(p_owner);
  select array(select vault_secret_id from (
      select vault_secret_id from private.range_provider_secrets
      where user_id = p_owner and provider = p_provider
      union all
      select s.vault_secret_id from private.range_provider_secrets s
      join private.range_provider_owners b using (database_login_role)
      where b.user_id = p_owner and s.provider = p_provider
    ) candidates limit 2) into v_ids;
  if cardinality(v_ids) > 1 then
    raise insufficient_privilege using message = 'range_provider_owner_ambiguous';
  end if;
  return v_ids[1];
end
$function$;

CREATE OR REPLACE FUNCTION private.range_provider_store (
  p_owner    uuid,
  p_provider text,
  p_value    text,
  p_expected text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_id uuid;
  v_current text;
begin
  if p_value is null or octet_length(p_value) not between 1 and 262144
    or octet_length(p_expected) > 262144
  then
    raise invalid_parameter_value using message = 'invalid_range_provider_value';
  end if;

  -- First writes have no row to lock. Serialize short transactions on the
  -- same operator/provider, including writes through a replacement API login.
  perform pg_advisory_xact_lock(hashtextextended('range-provider:' || p_owner || ':' || p_provider, 0));
  v_id := private.range_provider_id(p_owner, p_provider);
  if v_id is null then
    if p_expected is not null then return false; end if;
    -- Vault's create_secret inserts its argument before encrypting it. Only
    -- pass an inert placeholder there. update_secret encrypts before writing.
    v_id := vault.create_secret('uninitialized');
    insert into private.range_provider_secrets (user_id, provider, vault_secret_id)
    values (p_owner, p_provider, v_id);
  else
    select decrypted_secret into strict v_current from vault.decrypted_secrets where id = v_id;
    if v_current collate "C" is distinct from p_expected then return false; end if;
  end if;
  perform vault.update_secret(v_id, p_value);
  -- Vault returns void even if an administrator removed the row mid-write.
  if not exists (select from vault.decrypted_secrets where id = v_id) then
    raise no_data_found using message = 'range_provider_secret_missing';
  end if;
  return true;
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
      private.range_offering_access(v_operator.user_id, r.offering_id) as visible
    from private.range_releases r
    join private.track_releases c on c.id = r.release_id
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

CREATE OR REPLACE FUNCTION private.range_report_agent (
  p_agent   uuid,
  p_release uuid,
  p_owner   uuid,
  p_viewer  uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN ((p_owner = p_viewer) AND (private.range_agent_owner(p_agent) = p_viewer)) THEN jsonb_build_object('agent_id', p_agent)
             ELSE
               jsonb_build_object('agent_private', true, 'agent_id', ("left"(encode(private.range_hash((((p_release)::text || ':'::text) || (p_agent)::text)), 'hex'::text),
               32))::uuid)
         END
  AS jsonb_build_object;
END;

ALTER FUNCTION "private"."range_report_agent"(uuid, uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_require_provider_owner (
  p_owner uuid
)
  RETURNS void
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
begin
  -- Refuse the default platform grants or later drift until the Vault owner
  -- reconciles access. The installer and the Vault owner administer Vault.
  if exists (
    select from pg_roles
    where (rolname in ('anon', 'authenticated', 'service_role')
      or (rolname like 'ainigma\_%' and rolname <> 'ainigma_function_owner')
      or (rolname = session_user and rolname not in ('postgres', 'supabase_admin')))
      and has_schema_privilege(oid, 'vault', 'USAGE')
  ) then
    raise insufficient_privilege using message = 'range_provider_vault_access_unsafe';
  end if;

  if not pg_has_role(session_user, 'ainigma_range_api', 'SET')
    or not exists (select from private.range_operators where user_id = p_owner and enabled)
  then
    raise insufficient_privilege using message = 'range_provider_owner_required';
  end if;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_require_staff (
  p_user_id     uuid,
  p_offering_id uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform 1 from public.offering_memberships m join private.auth_user_links l using (profile_id)
  where l.auth_user_id = p_user_id and m.offering_id = p_offering_id for share of m;
  if not private.range_offering_access(p_user_id, p_offering_id) then
    raise sqlstate 'PT403' using message = 'staff_required';
  end if;
end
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
    and private.range_agent_owner(a.agent_id) = p_operator.user_id
    and private.range_key_owner(p_key_id) = p_operator.user_id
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
  insert into private.range_audit (action, actor_id, resource_id)
  values (case when p_rotate then 'rotate_key' else 'revoke_key' end, p_operator.user_id, p_key_id);
  return v_key;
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
  v_operator private.range_operators;
  v_run_id uuid := (p_body->>'run_id')::uuid;
  v_release uuid;
  v_key private.range_keys;
  v_result jsonb;
begin
  if left(p_credential, 3) = 'ra_' then
    v_key := private.range_key(p_credential);
  else
    v_operator := private.range_operator(p_credential);
    v_release := private.range_run_release(v_operator, p_body);
  end if;
  -- Read status and metrics in the same snapshot, including during closure.
  select case when v_release is null then private.range_report(u) else private.range_operator_report(u, v_operator.user_id) end into v_result from private.range_runs u
  where u.run_id = v_run_id and u.deleted_at is null and (u.release_id = v_release or
    (u.agent_id = v_key.agent_id and private.range_key_can_access_run(u.run_id, v_key.key_id)));
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_run_owner (
  p_run private.range_runs
)
  RETURNS uuid
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT COALESCE(( SELECT e.user_id
            FROM (private.range_evaluation_trials t
              JOIN private.range_evaluations e USING (evaluation_id))
           WHERE (t.run_id = (range_run_owner.p_run).run_id)), ( SELECT s.user_id
            FROM private.range_operator_starts s
           WHERE (s.run_id = (range_run_owner.p_run).run_id)), ( SELECT
                 CASE
                     WHEN (count(*) = 1) THEN private.range_key_owner((min((range_audit.actor_id)::text))::uuid)
                     ELSE NULL::uuid
                 END AS "case"
            FROM private.range_audit
           WHERE ((range_audit.action = 'start'::text) AND (range_audit.resource_id = (range_run_owner.p_run).run_id))))
  AS "coalesce";
END;

CREATE OR REPLACE FUNCTION private.range_key_can_access_run (
  p_run_id uuid,
  p_key_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT COALESCE(( SELECT (NOT (COALESCE(t.claim_key_id, ( SELECT
                         CASE
                             WHEN (count(*) = 1) THEN (min((a.actor_id)::text))::uuid
                             ELSE NULL::uuid
                         END AS "case"
                    FROM private.range_audit a
                   WHERE ((a.resource_id = t.run_id) AND (a.action = 'start'::text)))) IS DISTINCT FROM range_key_can_access_run.p_key_id))
            FROM private.range_evaluation_trials t
           WHERE (t.run_id = range_key_can_access_run.p_run_id)), (EXISTS ( SELECT
            FROM private.range_runs r
           WHERE
             ((r.run_id = range_key_can_access_run.p_run_id) AND (r.deleted_at IS NULL) AND (private.range_run_owner(r.*) =
             private.range_key_owner(range_key_can_access_run.p_key_id))))))
  AS "coalesce";
END;

ALTER FUNCTION "private"."range_run_owner"(private.range_runs) OWNER TO "ainigma_function_owner";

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
  where u.run_id = (p_body->>'run_id')::uuid and u.deleted_at is null and private.managed_track_allowed(p_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  perform private.range_require_staff(p_operator.user_id, v_offering);
  return v_release;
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
      private.range_awarded_points(u.profile_id, coalesce(u.task_id, r.task_id)) as points,
      private.range_duration_ms(u.started_at, private.range_run_cutoff(u)) as elapsed_ms
    from private.range_runs u join private.range_releases r using (release_id)
    where u.release_id = v_release and u.deleted_at is null
  ), ordered as (
    select evaluation, bucket,
      rank() over (partition by bucket, assignment order by points desc, elapsed_ms asc) as place,
      row_number() over (partition by bucket order by
        case when bucket = 'ranked' then points end desc,
        case when bucket = 'ranked' then elapsed_ms end asc,
        (evaluation).started_at desc, (evaluation).run_id) as position
    from cohort
  ), page as (
    select *, position <= case when bucket = 'ranked' then 100 else 25 end as visible
    from ordered
  ), entries as (
    select bucket, position, visible, place,
      case when visible then private.range_operator_report(evaluation, v_operator.user_id) end as report
    from page
  )
  select jsonb_build_object(
    'runs', coalesce(jsonb_agg(report || jsonb_build_object('rank', place)
      order by position) filter (where bucket = 'ranked' and visible), '[]'::jsonb),
    'provisional', coalesce(jsonb_agg(report order by position)
      filter (where bucket = 'provisional' and visible), '[]'::jsonb),
    'cancelled', coalesce(jsonb_agg(report order by position)
      filter (where bucket = 'cancelled' and visible), '[]'::jsonb),
    'total_ranked', count(*) filter (where bucket = 'ranked'),
    'total_provisional', count(*) filter (where bucket = 'provisional'),
    'total_cancelled', count(*) filter (where bucket = 'cancelled')
  ) into v_result from entries;
  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_start_trial (
  p_agent_id uuid
)
  RETURNS private.range_evaluation_trials
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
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

CREATE OR REPLACE FUNCTION private.range_stream (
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
  v_run uuid := (p_body->>'run_id')::uuid;
  v_after bigint;
  v_own boolean;
  v_before bigint;
  v_page jsonb;
  v_cursor bigint;
begin
  if p_body ? 'after' and (
    jsonb_typeof(p_body->'after') <> 'number'
    or not private.range_trace_count(p_body->'after')) then
    raise sqlstate 'PT400' using message = 'invalid_stream_query';
  end if;
  if p_body ? 'before' and (
    jsonb_typeof(p_body->'before') <> 'number'
    or not private.range_trace_count(p_body->'before')) then
    raise sqlstate 'PT400' using message = 'invalid_stream_query';
  end if;
  if p_body ? 'after' and p_body ? 'before' then
    raise sqlstate 'PT400' using message = 'invalid_stream_query';
  end if;
  v_after := (p_body->>'after')::bigint;
  v_before := (p_body->>'before')::bigint;
  perform private.range_run_release(v_operator, p_body - 'after' - 'before');
  select private.range_run_owner(r) = v_operator.user_id into v_own from private.range_runs r where run_id = v_run;
  if v_before is not null then
    -- Return the newest page older than the cursor, still chronological.
    with page as (
      select s.sequence, private.range_stream_report(s,v_own) as event
      from private.range_stream_events s
      where s.run_id = v_run and s.sequence < v_before
      order by s.sequence desc limit 100
    ), sized as (
      select sequence, event,
        sum(octet_length(event::text)) over (order by sequence desc) as bytes
      from page
    )
    select coalesce(jsonb_agg(event order by sequence), '[]'::jsonb), min(sequence)
    into v_page, v_cursor from sized where bytes <= 1900000;
    if v_cursor is not null and exists (
      select 1 from private.range_stream_events s
      where s.run_id = v_run and s.sequence < v_cursor
    ) then
      return jsonb_build_object('events', v_page, 'next_after', null,
        'next_before', v_cursor);
    end if;
    return jsonb_build_object('events', v_page, 'next_after', null);
  end if;
  v_after := coalesce(v_after, 0);
  -- Keep the serialized response under the client's 2 MiB limit, including
  -- JSON escaping and envelope fields. A short page may have a successor.
  with page as (
    select s.sequence, private.range_stream_report(s,v_own) as event
    from private.range_stream_events s
    where s.run_id = v_run and s.sequence > v_after
    order by s.sequence limit 100
  ), sized as (
    select sequence, event, sum(octet_length(event::text)) over (order by sequence) as bytes
    from page
  )
  select coalesce(jsonb_agg(event order by sequence), '[]'::jsonb), max(sequence)
  into v_page, v_after from sized where bytes <= 1900000;
  return jsonb_build_object('events', v_page, 'next_after', v_after);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_stream_report (
  s     private.range_stream_events,
  p_own boolean
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   jsonb_strip_nulls(jsonb_build_object('schema_version', (s).schema_version, 'sequence', (s).sequence, 'captured_at', (s).captured_at, 'session_id', (s).session_id, 'kind',
   (s).kind, 'iteration', (s).iteration, 'tool_call_id', (s).tool_call_id, 'tool_name', (s).tool_name, 'tool_code', (s).tool_code, 'outcome', (s).outcome, 'text',
         CASE
             WHEN p_own THEN (s).text
             WHEN ((s).text IS NOT NULL) THEN '[redacted]'::text
             ELSE NULL::text
         END, 'http_exchange',
         CASE
             WHEN p_own THEN (s).http_exchange
             WHEN ((s).http_exchange IS
               NOT NULL) THEN
               (((s).http_exchange - ARRAY['request_body'::text, 'response_body'::text]) ||
               '{"url": "https://redacted.invalid/", "request_headers": [], "response_headers": [], "request_body_truncated": false, "response_body_truncated": false, "request_body_unavailable": "filtered", "response_body_unavailable": "filtered"}'::jsonb)
             ELSE NULL::jsonb
         END))
  AS jsonb_strip_nulls;
END;

ALTER FUNCTION "private"."range_stream_report"(private.range_stream_events, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_visible_evaluation (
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
    and private.managed_track_allowed(p_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  perform private.range_require_staff(p_operator.user_id, v_offering);
  return v_id;
end
$function$;

ALTER FUNCTION "private"."range_visible_evaluation"(private.range_operators, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_range_operator (
  p_user_id   uuid,
  p_track_key text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform pg_advisory_xact_lock(hashtextextended('operator:' || p_user_id, 0));
  if exists (select from private.range_audit where action = 'provision_operator' and resource_id = p_user_id)
    and not exists (select from private.range_operators where user_id = p_user_id)
  then raise unique_violation using message = 'operator_entitlement_conflict'; end if;
  insert into private.range_operators (user_id, track_key)
  values (p_user_id, p_track_key) on conflict (user_id) do nothing;
  if found then
    insert into private.range_audit (action, resource_id)
    values ('provision_operator', p_user_id);
  elsif not exists (
    select 1 from private.range_operators o
    where o.user_id = p_user_id and o.track_key = p_track_key and o.enabled
  ) then
    raise unique_violation using message = 'operator_entitlement_conflict';
  end if;
  return p_user_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.register_range_operator (
  p_user_id      uuid,
  p_track_key    text,
  p_display_name text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile uuid;
begin
  if p_display_name is null or p_display_name ~ '[[:cntrl:]]' or btrim(p_display_name) = ''
    or char_length(p_display_name) > 100 then
    raise invalid_parameter_value using message = 'invalid_operator_name';
  end if;
  perform private.register_range_operator(p_user_id, p_track_key);
  v_profile := private.ensure_auth_user_profile(p_user_id);
  update public.profiles set display_name = btrim(p_display_name) where id = v_profile and display_name is distinct from btrim(p_display_name);
  return p_user_id;
end
$function$;

ALTER FUNCTION "private"."register_range_operator"(uuid, text, text) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."range_provider_secrets"
  ADD CONSTRAINT "range_provider_secrets_check" CHECK ((num_nonnulls(database_login_role, user_id) = 1));

ALTER TABLE "private"."range_provider_secrets"
  ADD CONSTRAINT "range_provider_secrets_database_login_role_provider_key" UNIQUE (database_login_role, PROVIDER);

ALTER TABLE "private"."range_provider_secrets"
  ADD CONSTRAINT "range_provider_secrets_pkey" PRIMARY KEY (vault_secret_id);

ALTER TABLE "private"."range_provider_secrets"
  ADD CONSTRAINT "range_provider_secrets_user_id_provider_key" UNIQUE (user_id, PROVIDER);

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_check1" CHECK (((deleted_at IS NULL) OR (status <> 'running'::text)));

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_check2" CHECK (((closed_at IS NULL) = (status = 'running'::text)));

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_check3" CHECK (((close_reason IS NULL) OR (closed_at IS NOT NULL)));

CREATE INDEX range_agents_directory_idx ON private.range_agents USING btree (track_key, name);

CREATE INDEX range_audit_creation_idx ON private.range_audit USING btree (resource_id, action)
  WHERE (action = ANY (ARRAY['agent'::text, 'issue_key'::text, 'start'::text, 'operator_start'::text]));

CREATE INDEX range_evaluations_history_idx ON private.range_evaluations USING btree (created_at DESC, evaluation_id DESC);

CREATE INDEX range_provider_owners_user_idx ON private.range_provider_owners USING btree (user_id);

REVOKE ALL ON FUNCTION "private"."range_agent_owner"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_clear_evidence"(uuid[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_compatible_check_binding"(private.range_compatible_endpoints) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_delete_run"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_delete_run"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_plan_owner"(text, uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_plan_owner"(text, uuid, text, text) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_summary"(private.range_evaluations, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_key_owner"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_offering_access"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_operator_name"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_operator_report"(private.range_runs, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_price_terms"(uuid, jsonb, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_pricing"(private.range_runs, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_report_agent"(uuid, uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_run_owner"(private.range_runs) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_stream_report"(private.range_stream_events, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_visible_evaluation"(private.range_operators, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."register_range_operator"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_range_operator"(uuid, text, text) TO "ainigma_maintenance";
