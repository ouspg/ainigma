SET local check_function_bodies = off;

ALTER TABLE "private"."range_stream_events"
  DROP CONSTRAINT "range_stream_events_kind_check";

ALTER TABLE "private"."range_stream_events"
  ADD COLUMN "http_exchange" jsonb;

CREATE OR REPLACE FUNCTION private.range_record_stream (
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
          v_old.tool_call_id, v_old.tool_code, v_old.outcome, v_old.text, v_old.http_exchange)
        is distinct from
        (1, (v_event->>'captured_at')::timestamptz, v_event->>'session_id', v_event->>'kind',
         (v_event->>'iteration')::integer, v_event->>'tool_call_id', v_event->>'tool_code',
         v_event->>'outcome', v_event->>'text', v_event->'http_exchange')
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
      session_id, kind, iteration, tool_call_id, tool_code, outcome, text, http_exchange)
    values (v_run.run_id, v_sequence, 1, (v_event->>'captured_at')::timestamptz,
      v_event->>'session_id', v_event->>'kind',
      (v_event->>'iteration')::integer, v_event->>'tool_call_id', v_event->>'tool_code',
      v_event->>'outcome', v_event->>'text', v_event->'http_exchange');
    v_max := v_sequence;
    v_count := v_count + 1;
  end loop;
  return jsonb_build_object('accepted', v_count, 'sequence', v_max);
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

CREATE OR REPLACE FUNCTION private.range_valid_http_exchange (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE plpgsql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
declare
  v_side text;
  v_headers jsonb;
  v_body text;
  v_unavailable text;
begin
  if not private.jsonb_matches_object_shape(p_value,
    '{"attempt_id":"string","url":"string","request_headers":"array","response_headers":"array","request_body_truncated":"boolean","response_body_truncated":"boolean"}',
    '{"request_body":"string","response_body":"string","request_headers_truncated":"boolean","response_headers_truncated":"boolean","request_body_unavailable":"string","response_body_unavailable":"string"}')
    or p_value <> jsonb_strip_nulls(p_value)
    or p_value->>'attempt_id' !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
    or octet_length(p_value->>'url') > 4096
    or p_value->>'url' !~ '^https?://[^/@?#[:space:][:cntrl:]]+(/[^#[:space:][:cntrl:]]*)?$'
    or strpos(p_value->>'url', chr(92)) > 0
  then return false; end if;
  foreach v_side in array array['request', 'response'] loop
    v_body := p_value->>(v_side || '_body');
    v_unavailable := p_value->>(v_side || '_body_unavailable');
    v_headers := p_value->(v_side || '_headers');
    if octet_length(v_body) > 8192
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

ALTER FUNCTION "private"."range_valid_http_exchange"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_stream_event (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   COALESCE((private.jsonb_matches_object_shape(p_value,
   '{"kind": "string", "sequence": "number", "session_id": "string", "captured_at": "string", "schema_version": "number"}'::jsonb,
   '{"text": "string", "outcome": "string", "iteration": "number", "tool_code": "string", "tool_call_id": "string", "http_exchange": "object"}'::jsonb) AND
   ((p_value -> 'schema_version'::text) = '1'::jsonb) AND private.jsonb_is_nonnegative_integer((p_value -> 'sequence'::text)) AND
   (((p_value -> 'sequence'::text) >= '1'::jsonb) AND ((p_value -> 'sequence'::text) <= '9007199254740991'::jsonb)) AND
   pg_input_is_valid((p_value ->> 'captured_at'::text), 'timestamptz'::text) AND ((p_value ->> 'session_id'::text) ~ '^[a-z0-9][a-z0-9_-]{1,63}$'::text) AND
   (((p_value ->> 'kind'::text) = 'http_exchange'::text) = (p_value ? 'http_exchange'::text)) AND
         CASE (p_value ->> 'kind'::text)
             WHEN 'http_exchange'::text THEN
               ((NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_code'::text, 'outcome'::text, 'text'::text])) AND private.range_valid_http_exchange((p_value
               -> 'http_exchange'::text)))
             WHEN 'session_start'::text THEN (NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_code'::text, 'outcome'::text, 'text'::text]))
             WHEN 'session_end'::text THEN (NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_code'::text, 'outcome'::text, 'text'::text]))
             WHEN 'status'::text THEN (NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_code'::text, 'outcome'::text, 'text'::text]))
             WHEN 'iteration_start'::text THEN
               ((p_value ? 'iteration'::text) AND private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb)
               AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_code'::text, 'outcome'::text, 'text'::text])))
             WHEN 'iteration_end'::text THEN
               ((p_value ? 'iteration'::text) AND private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb)
               AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_code'::text, 'text'::text])) AND
               ((NOT (p_value ? 'outcome'::text)) OR ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text, 'cancelled'::text, 'denied'::text, 'timeout'::text,
               'unknown'::text]))))
             WHEN 'assistant_message'::text THEN
               ((p_value ? 'text'::text) AND (jsonb_typeof((p_value -> 'text'::text)) = 'string'::text) AND ((octet_length((p_value ->> 'text'::text)) >= 1) AND
               (octet_length((p_value ->> 'text'::text)) <= 8192)) AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_code'::text, 'outcome'::text])) AND
               ((NOT (p_value ? 'iteration'::text)) OR (private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <=
               '2147483647'::jsonb))))
             WHEN 'tool_call'::text THEN
               ((p_value ? 'tool_call_id'::text) AND ((p_value ->> 'tool_call_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND (p_value ? 'tool_code'::text) AND
               ((p_value ->> 'tool_code'::text) = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text, 'delegation'::text, 'other'::text])) AND
               (NOT (p_value ?| ARRAY['iteration'::text, 'outcome'::text, 'text'::text])))
             WHEN 'tool_result'::text THEN
               ((p_value ? 'tool_call_id'::text) AND ((p_value ->> 'tool_call_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND (p_value ? 'tool_code'::text) AND
               ((p_value ->> 'tool_code'::text) = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text, 'delegation'::text, 'other'::text])) AND
               (p_value ? 'outcome'::text) AND
               ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text, 'cancelled'::text, 'denied'::text, 'timeout'::text, 'unknown'::text])) AND
               (NOT (p_value ?| ARRAY['iteration'::text, 'text'::text])))
             ELSE false
         END), false)
  AS "coalesce";
END;

ALTER TABLE "private"."range_stream_events"
  ADD CONSTRAINT "range_stream_events_check" CHECK (((kind = 'http_exchange'::text) = (http_exchange IS NOT NULL)));

ALTER TABLE "private"."range_stream_events"
  ADD CONSTRAINT "range_stream_events_kind_check"
    CHECK
    ((kind = ANY (ARRAY['session_start'::text, 'session_end'::text, 'iteration_start'::text, 'iteration_end'::text, 'assistant_message'::text, 'tool_call'::text,
    'tool_result'::text, 'status'::text, 'http_exchange'::text])));

REVOKE ALL ON FUNCTION "private"."range_valid_http_exchange"(jsonb) FROM PUBLIC;
