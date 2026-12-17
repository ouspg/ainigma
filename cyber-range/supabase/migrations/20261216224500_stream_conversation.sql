SET local check_function_bodies = off;

ALTER TABLE private.range_stream_events ADD COLUMN tool_name text;
ALTER TABLE private.range_stream_events ADD CONSTRAINT range_stream_events_tool_name_check CHECK (tool_name ~ '^[a-z][a-z0-9_-]{0,63}$');
ALTER TABLE private.range_stream_events DROP CONSTRAINT range_stream_events_kind_check;
ALTER TABLE private.range_stream_events ADD CONSTRAINT range_stream_events_kind_check CHECK (kind IN ('session_start', 'session_end', 'iteration_start', 'iteration_end', 'system_message', 'user_message', 'assistant_message', 'tool_call', 'tool_result', 'status', 'http_exchange'));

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
      when 'session_end' then not (p_value ?| array['iteration','tool_call_id','tool_name','tool_code','outcome','text'])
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


create or replace function private.range_record_stream(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_run private.range_runs;
  v_event jsonb;
  v_old private.range_stream_events;
  v_sequence bigint;
  v_max bigint;
  v_total bigint;
  v_count bigint := 0;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"run_id":"string","events":"array"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
    or jsonb_array_length(p_body->'events') not between 1 and 32
  then raise sqlstate 'PT400' using message = 'invalid_stream'; end if;
  select * into v_run from private.range_runs
  where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id for update;
  if not found or not private.range_key_can_access_run(v_run.run_id, v_key.key_id) then
    raise sqlstate 'PT404' using message = 'run_not_found';
  end if;
  select count(*), coalesce(max(sequence), 0) into v_total, v_max
  from private.range_stream_events where run_id = v_run.run_id;
  for v_event in select value from jsonb_array_elements(p_body->'events') loop
    if not private.range_valid_stream_event(v_event) then
      raise sqlstate 'PT400' using message = 'invalid_stream';
    end if;
    v_sequence := (v_event->>'sequence')::bigint;
    select * into v_old from private.range_stream_events
    where run_id = v_run.run_id and sequence = v_sequence;
    if found then
      if (v_old.schema_version, v_old.captured_at, v_old.session_id, v_old.kind, v_old.iteration,
          v_old.tool_call_id, v_old.tool_name, v_old.tool_code, v_old.outcome, v_old.text,
          v_old.http_exchange)
        is distinct from
        (1, (v_event->>'captured_at')::timestamptz, v_event->>'session_id', v_event->>'kind',
         (v_event->>'iteration')::integer, v_event->>'tool_call_id', v_event->>'tool_name',
         v_event->>'tool_code', v_event->>'outcome', v_event->>'text', v_event->'http_exchange')
      then raise sqlstate 'PT409' using message = 'stream_conflict'; end if;
      continue;
    end if;
    if v_run.status <> 'running' or clock_timestamp() >= v_run.deadline_at then
      raise sqlstate 'PT410' using message = 'run_closed';
    end if;
    if v_sequence <= v_max then
      raise sqlstate 'PT409' using message = 'stream_sequence';
    end if;
    if v_total + v_count >= 2000 then
      raise sqlstate 'PT429' using message = 'stream_limit';
    end if;
    insert into private.range_stream_events (run_id, sequence, schema_version, captured_at,
      session_id, kind, iteration, tool_call_id, tool_name, tool_code, outcome, text,
      http_exchange)
    values (v_run.run_id, v_sequence, 1, (v_event->>'captured_at')::timestamptz,
      v_event->>'session_id', v_event->>'kind',
      (v_event->>'iteration')::integer, v_event->>'tool_call_id', v_event->>'tool_name',
      v_event->>'tool_code', v_event->>'outcome', v_event->>'text', v_event->'http_exchange');
    v_max := v_sequence;
    v_count := v_count + 1;
  end loop;
  return jsonb_build_object('accepted', v_count, 'sequence', v_max);
end
$function$;


create or replace function private.range_stream(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_after bigint;
  v_page jsonb;
begin
  if p_body ? 'after' and (
    jsonb_typeof(p_body->'after') <> 'number'
    or not private.range_trace_count(p_body->'after')) then
    raise sqlstate 'PT400' using message = 'invalid_stream_query';
  end if;
  v_after := coalesce((p_body->>'after')::bigint, 0);
  perform private.range_run_release(v_operator, p_body - 'after');
  -- Keep the serialized response under the client's 2 MiB limit, including
  -- JSON escaping and envelope fields. A short page may have a successor.
  with page as (
    select s.sequence, jsonb_strip_nulls(jsonb_build_object(
      'schema_version', s.schema_version,
      'sequence', s.sequence,
      'captured_at', s.captured_at,
      'session_id', s.session_id,
      'kind', s.kind,
      'iteration', s.iteration,
      'tool_call_id', s.tool_call_id,
      'tool_name', s.tool_name,
      'tool_code', s.tool_code,
      'outcome', s.outcome,
      'text', s.text,
      'http_exchange', s.http_exchange
    )) as event
    from private.range_stream_events s
    where s.run_id = (p_body->>'run_id')::uuid and s.sequence > v_after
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

