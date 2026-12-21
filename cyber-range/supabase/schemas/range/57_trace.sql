-- Validate sanitized report records at the database boundary as well as in Rust.
create function private.range_trace_count(p_value jsonb)
returns boolean language sql immutable set search_path = ''
begin atomic
  select private.jsonb_is_nonnegative_integer(p_value)
    and p_value <= '9007199254740991'::jsonb;
end;

-- Only the operator diagnostic stream accepts exchange previews. The API and
-- proxy share the redaction policy. Reject structurally unsafe records here too.
create function private.range_valid_http_exchange(p_value jsonb)
returns boolean language plpgsql immutable set search_path = ''
as $function$
declare
  v_side text;
  v_phase text;
  v_setup_ms bigint := 0;
  v_headers jsonb;
  v_body text;
  v_unavailable text;
begin
  if not private.jsonb_matches_object_shape(p_value,
    '{"attempt_id":"string","url":"string","request_headers":"array","response_headers":"array","request_body_truncated":"boolean","response_body_truncated":"boolean"}',
    '{"request_body":"string","response_body":"string","request_headers_truncated":"boolean","response_headers_truncated":"boolean","request_body_unavailable":"string","response_body_unavailable":"string",
      "request_http_version":"string","response_http_version":"string","upstream_tls_version":"string",
      "upstream_connection_id":"number","upstream_connection_reused":"boolean",
      "dns_ms":"number","tcp_connect_ms":"number","tls_handshake_ms":"number","response_headers_ms":"number"}')
    or p_value <> jsonb_strip_nulls(p_value)
    or p_value->>'upstream_tls_version' not in ('TLS 1.2', 'TLS 1.3')
    or (p_value ? 'upstream_connection_id' and (
      not private.range_trace_count(p_value->'upstream_connection_id')
      or p_value->'upstream_connection_id' = '0'::jsonb))
    or (p_value ? 'response_headers_ms' and not private.range_trace_count(p_value->'response_headers_ms'))
    or p_value->>'attempt_id' !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
    or octet_length(p_value->>'url') > 4096
    or p_value->>'url' !~ '^https?://[^/@?#[:space:][:cntrl:]]+(/[^#[:space:][:cntrl:]]*)?$'
    or strpos(p_value->>'url', chr(92)) > 0
  then return false; end if;
  -- The header observation is elapsed time, including any connection setup.
  foreach v_phase in array array['dns_ms', 'tcp_connect_ms', 'tls_handshake_ms'] loop
    if p_value ? v_phase then
      if p_value->'upstream_connection_reused' = 'true'::jsonb
        or not private.range_trace_count(p_value->v_phase)
      then return false; end if;
      v_setup_ms := v_setup_ms + (p_value->>v_phase)::bigint;
    end if;
  end loop;
  if v_setup_ms > (p_value->>'response_headers_ms')::bigint then return false; end if;
  foreach v_side in array array['request', 'response'] loop
    v_body := p_value->>(v_side || '_body');
    v_unavailable := p_value->>(v_side || '_body_unavailable');
    v_headers := p_value->(v_side || '_headers');
    if p_value->>(v_side || '_http_version') not in ('HTTP/0.9', 'HTTP/1.0', 'HTTP/1.1', 'HTTP/2', 'HTTP/3')
      or octet_length(v_body) > 8192
      or (v_body is not null and v_unavailable is not null)
      or (v_body is null and p_value->(v_side || '_body_truncated') = 'true'::jsonb)
      or v_unavailable not in ('binary', 'encoded', 'incomplete', 'filtered')
      or jsonb_array_length(v_headers) > 32
      or exists (
        select 1 from jsonb_array_elements(v_headers) as h(item)
        where not private.jsonb_matches_object_shape(h.item, '{"name":"string","value":"string"}')
          or h.item->>'name' collate "C" !~ '^[a-z0-9!#$%&''*+.^_`|~-]{1,128}$'
          or h.item->>'name' = 'x-ainigma-ticket'
          or octet_length(h.item->>'value') > 512
          or h.item->>'value' ~ '[[:cntrl:]]'
          or (h.item->>'name' ~ '(auth|cookie|token|key|secret|session|signature|credential|ticket)'
            and h.item->>'value' <> '[redacted]')
      )
    then return false; end if;
  end loop;
  return true;
end
$function$;

create function private.range_valid_stream_event(p_value jsonb)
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
        and not (p_value ?| array['tool_call_id','tool_name','tool_code'])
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

create function private.range_valid_activity_event(p_value jsonb)
returns boolean language sql immutable set search_path = ''
begin atomic
  select coalesce(
    private.jsonb_matches_object_shape(p_value,
      '{"schema_version":"number","sequence":"number","captured_at":"string","session_id":"string","event_id":"string","kind":"string","phase":"string","attempt_id":"string"}',
      '{"parent_attempt_id":"string","tool_code":"string","method":"string","destination_class":"string","status":"number","outcome":"string","duration_ms":"number","request_bytes":"number","response_bytes":"number","provider":"string","model":"string","input_tokens":"number","output_tokens":"number","cache_read_tokens":"number","cache_write_tokens":"number","reasoning_tokens":"number","tool_calls":"number"}')
    and p_value->'schema_version' = '1'::jsonb
    and private.jsonb_is_nonnegative_integer(p_value->'sequence')
    and p_value->'sequence' between '1'::jsonb and '9007199254740991'::jsonb
    and pg_input_is_valid(p_value->>'captured_at', 'timestamptz')
    and p_value->>'session_id' ~ '^[a-z0-9][a-z0-9_-]{1,63}$'
    and p_value->>'event_id' ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
    and p_value->>'attempt_id' ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
    and (not (p_value ? 'parent_attempt_id')
      or p_value->>'parent_attempt_id' ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$')
    and p_value->>'phase' in ('start','end')
    and case p_value->>'kind'
      when 'tool' then
        p_value ? 'tool_code'
        and p_value->>'tool_code' in ('shell','file','browser','http','mcp','delegation','other')
        and not (p_value ?| array['method','destination_class','status','request_bytes','response_bytes','provider','model','input_tokens','output_tokens','cache_read_tokens','cache_write_tokens','reasoning_tokens','tool_calls'])
        and case p_value->>'phase'
          when 'start' then not (p_value ?| array['outcome','duration_ms'])
          else p_value ? 'outcome' and p_value ? 'duration_ms'
            and p_value->>'outcome' in ('success','error','cancelled','denied','timeout','unknown')
            and private.range_trace_count(p_value->'duration_ms')
        end
      when 'http' then
        p_value ? 'method'
        and p_value->>'method' in ('GET','POST','PUT','PATCH','DELETE','HEAD','OPTIONS','OTHER')
        and p_value ? 'destination_class'
        and p_value->>'destination_class' in ('target','provider','external','unknown')
        and not (p_value ?| array['tool_code','provider','model','input_tokens','output_tokens','cache_read_tokens','cache_write_tokens','reasoning_tokens','tool_calls'])
        and case p_value->>'phase'
          when 'start' then not (p_value ?| array['status','outcome','duration_ms','request_bytes','response_bytes'])
          else p_value ? 'outcome' and p_value ? 'duration_ms'
            and p_value->>'outcome' in ('success','http_error','transport_failure','timeout','cancelled','denied','unknown')
            and private.range_trace_count(p_value->'duration_ms')
            and (not (p_value ? 'status') or (
              private.jsonb_is_nonnegative_integer(p_value->'status')
              and p_value->'status' between '100'::jsonb and '599'::jsonb))
            and (not (p_value ? 'request_bytes') or private.range_trace_count(p_value->'request_bytes'))
            and (not (p_value ? 'response_bytes') or private.range_trace_count(p_value->'response_bytes'))
        end
      when 'inference' then
        p_value ? 'provider'
        and p_value->>'provider' ~ '^[a-z0-9][a-z0-9._/-]{0,127}$'
        and p_value ? 'model'
        and p_value->>'model' ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$'
        and not (p_value ?| array['tool_code','method','destination_class','status','request_bytes','response_bytes'])
        and case p_value->>'phase'
          when 'start' then not (p_value ?| array['outcome','duration_ms','input_tokens','output_tokens','cache_read_tokens','cache_write_tokens','reasoning_tokens','tool_calls'])
          else p_value ? 'outcome' and p_value ? 'duration_ms'
            and p_value->>'outcome' in ('success','error','cancelled','denied','timeout','unknown')
            and private.range_trace_count(p_value->'duration_ms')
            and (not (p_value ? 'input_tokens') or private.range_trace_count(p_value->'input_tokens'))
            and (not (p_value ? 'output_tokens') or private.range_trace_count(p_value->'output_tokens'))
            and (not (p_value ? 'cache_read_tokens') or private.range_trace_count(p_value->'cache_read_tokens'))
            and (not (p_value ? 'cache_write_tokens') or private.range_trace_count(p_value->'cache_write_tokens'))
            and (not (p_value ? 'reasoning_tokens') or private.range_trace_count(p_value->'reasoning_tokens'))
            and (not (p_value ? 'tool_calls') or private.range_trace_count(p_value->'tool_calls'))
            and (not (p_value ? 'input_tokens')
              or coalesce((p_value->>'cache_read_tokens')::numeric, 0)
                + coalesce((p_value->>'cache_write_tokens')::numeric, 0)
                <= (p_value->>'input_tokens')::numeric)
            and (not (p_value ? 'output_tokens')
              or coalesce((p_value->>'reasoning_tokens')::numeric, 0)
                <= (p_value->>'output_tokens')::numeric)
        end
      else false
    end, false);
end;

-- Agent writes sanitized activity once. Identical retries are harmless;
-- changed content or out-of-order sequence conflicts.
create function private.range_record_activity(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_run private.range_runs;
  v_event jsonb;
  v_old private.range_activity_events;
  v_sequence bigint;
  v_max bigint;
  v_count bigint := 0;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"run_id":"string","events":"array"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
    or jsonb_array_length(p_body->'events') not between 1 and 64
  then raise sqlstate 'PT400' using message = 'invalid_activity'; end if;
  select * into v_run from private.range_runs
  where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id for update;
  if not found or not private.range_key_can_access_run(v_run.run_id, v_key.key_id) then
    raise sqlstate 'PT404' using message = 'run_not_found';
  end if;
  select coalesce(max(sequence), 0) into v_max
  from private.range_activity_events where run_id = v_run.run_id;
  for v_event in select value from jsonb_array_elements(p_body->'events') loop
    if not private.range_valid_activity_event(v_event) then
      raise sqlstate 'PT400' using message = 'invalid_activity';
    end if;
    select * into v_old from private.range_activity_events
    where run_id = v_run.run_id and event_id = v_event->>'event_id';
    if found then
      if v_old.payload is distinct from v_event then
        raise sqlstate 'PT409' using message = 'activity_conflict';
      end if;
      continue;
    end if;
    v_sequence := (v_event->>'sequence')::bigint;
    if exists (select 1 from private.range_activity_events
      where run_id = v_run.run_id and sequence = v_sequence)
      then raise sqlstate 'PT409' using message = 'activity_sequence'; end if;
    if v_run.status <> 'running' or clock_timestamp() >= v_run.deadline_at then
      raise sqlstate 'PT410' using message = 'run_closed';
    end if;
    if v_sequence <= v_max then
      raise sqlstate 'PT409' using message = 'activity_sequence';
    end if;
    insert into private.range_activity_events (run_id, sequence, schema_version, captured_at,
      session_id, event_id, kind, phase, payload)
    values (v_run.run_id, v_sequence, 1, (v_event->>'captured_at')::timestamptz,
      v_event->>'session_id', v_event->>'event_id', v_event->>'kind', v_event->>'phase', v_event);
    v_max := v_sequence;
    v_count := v_count + 1;
  end loop;
  return jsonb_build_object('accepted', v_count, 'sequence', v_max);
end
$function$;

-- Agent writes sanitized visible stream events. Stored separately from scoring
-- evidence without a per-run event budget.
create function private.range_record_stream(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_run private.range_runs;
  v_event jsonb;
  v_old private.range_stream_events;
  v_sequence bigint;
  v_max bigint;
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
  select coalesce(max(sequence), 0) into v_max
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

-- Construct the same sanitized projection for both paging directions.
-- Only metadata is shared. Never expose a URL, header, body or free text.
create function private.range_stream_report(s private.range_stream_events, p_own boolean)
returns jsonb language sql stable set search_path = ''
begin atomic
  select jsonb_strip_nulls(jsonb_build_object(
    'schema_version', s.schema_version, 'sequence', s.sequence, 'captured_at', s.captured_at,
    'session_id', s.session_id, 'kind', s.kind, 'iteration', s.iteration,
    'tool_call_id', s.tool_call_id, 'tool_name', s.tool_name, 'tool_code', s.tool_code, 'outcome', s.outcome,
    'text', case when p_own then s.text when s.text is not null then '[redacted]' end,
    'http_exchange', case when p_own then s.http_exchange when s.http_exchange is not null then
      (s.http_exchange - array['request_body','response_body'])
      || '{"url":"https://redacted.invalid/","request_headers":[],"response_headers":[],
           "request_body_unavailable":"filtered","response_body_unavailable":"filtered",
           "request_body_truncated":false,"response_body_truncated":false}'::jsonb end
  ));
end;

-- Operator polling pages for the diagnostic stream and activity evidence.
create function private.range_stream(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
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

create function private.range_activity_events(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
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
