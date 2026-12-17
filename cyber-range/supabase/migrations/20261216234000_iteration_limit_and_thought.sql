SET local check_function_bodies = off;

ALTER TABLE private.range_stream_events DROP CONSTRAINT range_stream_events_kind_check;
ALTER TABLE private.range_stream_events ADD CONSTRAINT range_stream_events_kind_check CHECK (kind IN ('session_start', 'session_end', 'iteration_start', 'iteration_end', 'system_message', 'user_message', 'assistant_thought', 'assistant_message', 'tool_call', 'tool_result', 'status', 'http_exchange'));

create or replace function private.range_valid_stream_event(p_value jsonb)
returns boolean language sql immutable set search_path = ''
begin atomic
  select coalesce(
    private.jsonb_matches_object_shape(p_value,
      '{"schema_version":"number","sequence":"number","captured_at":"string","session_id":"string","kind":"string"}',
      '{"iteration":"number","tool_call_id":"string","tool_name":"string","tool_code":"string","outcome":"string","text":"string","http_exchange":"object"}')
    and p_value->'schema_version' = '1'::jsonb
    and private.jsonb_is_nonnegative_integer(p_value->'sequence')
    and p_value->'sequence' between '1'::jsonb and '9007199254740991'::jsonb
    and pg_input_is_valid(p_value->>'captured_at', 'timestamptz')
    and p_value->>'session_id' ~ '^[a-z0-9][a-z0-9_-]{1,63}$'
    and ((p_value->>'kind' = 'http_exchange') = (p_value ? 'http_exchange'))
    and (not (p_value ? 'tool_name') or p_value->>'tool_name' ~ '^[a-z][a-z0-9_-]{0,63}$')
    and (not (p_value ? 'text') or (
      jsonb_typeof(p_value->'text') = 'string'
      and octet_length(p_value->>'text') between 1 and 32768))
    and case p_value->>'kind'
      when 'http_exchange' then
        not (p_value ?| array['iteration','tool_call_id','tool_name','tool_code','outcome','text'])
        and private.range_valid_http_exchange(p_value->'http_exchange')
      when 'session_start' then not (p_value ?| array['iteration','tool_call_id','tool_name','tool_code','outcome','text'])
      when 'session_end' then
        not (p_value ?| array['iteration','tool_call_id','tool_name','tool_code'])
        and (not (p_value ? 'outcome') or p_value->>'outcome' in
          ('success','error','cancelled','denied','timeout','unknown'))
      when 'status' then not (p_value ?| array['iteration','tool_call_id','tool_name','tool_code','outcome','text'])
      when 'iteration_start' then
        p_value ? 'iteration'
        and private.jsonb_is_nonnegative_integer(p_value->'iteration')
        and p_value->'iteration' <= '2147483647'::jsonb
        and not (p_value ?| array['tool_call_id','tool_name','tool_code','outcome','text'])
      when 'iteration_end' then
        p_value ? 'iteration'
        and private.jsonb_is_nonnegative_integer(p_value->'iteration')
        and p_value->'iteration' <= '2147483647'::jsonb
        and not (p_value ?| array['tool_call_id','tool_name','tool_code','text'])
        and (not (p_value ? 'outcome') or p_value->>'outcome' in
          ('success','error','cancelled','denied','timeout','unknown'))
      when 'system_message' then
        p_value ? 'text'
        and not (p_value ?| array['iteration','tool_call_id','tool_name','tool_code','outcome'])
      when 'user_message' then
        p_value ? 'text'
        and not (p_value ?| array['tool_call_id','tool_name','tool_code','outcome'])
        and (not (p_value ? 'iteration') or (
          private.jsonb_is_nonnegative_integer(p_value->'iteration')
          and p_value->'iteration' <= '2147483647'::jsonb))
      when 'assistant_thought' then
        p_value ? 'text'
        and not (p_value ?| array['tool_call_id','tool_name','tool_code','outcome'])
        and (not (p_value ? 'iteration') or (
          private.jsonb_is_nonnegative_integer(p_value->'iteration')
          and p_value->'iteration' <= '2147483647'::jsonb))
      when 'assistant_message' then
        p_value ? 'text'
        and not (p_value ?| array['tool_call_id','tool_name','tool_code','outcome'])
        and (not (p_value ? 'iteration') or (
          private.jsonb_is_nonnegative_integer(p_value->'iteration')
          and p_value->'iteration' <= '2147483647'::jsonb))
      when 'tool_call' then
        p_value ? 'tool_call_id'
        and p_value->>'tool_call_id' ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
        and p_value ? 'tool_code'
        and p_value->>'tool_code' in ('shell','file','browser','http','mcp','delegation','other')
        and not (p_value ?| array['iteration','outcome'])
      when 'tool_result' then
        p_value ? 'tool_call_id'
        and p_value->>'tool_call_id' ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
        and p_value ? 'tool_code'
        and p_value->>'tool_code' in ('shell','file','browser','http','mcp','delegation','other')
        and p_value ? 'outcome'
        and p_value->>'outcome' in ('success','error','cancelled','denied','timeout','unknown')
        and not (p_value ? 'iteration')
      else false
    end, false);
end;

create or replace function private.range_evaluation_create(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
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
        '{"effort":"string","tool_calling":"string","iteration_limit":"number"}')
        or value->>'provider' !~ '^[a-z0-9][a-z0-9._-]{0,63}$'
        or value->>'harness' !~ '^[a-z0-9][a-z0-9._-]{0,63}$'
        or value->>'model' !~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$'
        or (value ? 'effort' and coalesce(value->>'effort', '') !~ '^[a-z0-9][a-z0-9_-]{0,31}$')
        or (value ? 'tool_calling' and coalesce(value->>'tool_calling', '') not in ('openai_chat'))
        or (value ? 'iteration_limit' and (
          not private.jsonb_is_nonnegative_integer(value->'iteration_limit')
          or value->'iteration_limit' not between '1'::jsonb and '1000000'::jsonb))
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

-- Reading or cancelling a plan requires both its creator's identity and
