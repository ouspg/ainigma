SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_valid_activity_event (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   COALESCE((private.jsonb_matches_object_shape(p_value,
   '{"kind": "string", "phase": "string", "event_id": "string", "sequence": "number", "attempt_id": "string", "session_id": "string", "captured_at": "string", "schema_version": "number"}'::jsonb, '{"model": "string", "method": "string", "status": "number", "outcome": "string", "provider": "string", "tool_code": "string", "tool_calls": "number", "duration_ms": "number", "input_tokens": "number", "output_tokens": "number", "request_bytes": "number", "response_bytes": "number", "reasoning_tokens": "number", "cache_read_tokens": "number", "destination_class": "string", "parent_attempt_id": "string", "cache_write_tokens": "number"}'::jsonb) AND ((p_value -> 'schema_version'::text) = '1'::jsonb) AND private.jsonb_is_nonnegative_integer((p_value -> 'sequence'::text)) AND (((p_value -> 'sequence'::text) >= '1'::jsonb) AND ((p_value -> 'sequence'::text) <= '9007199254740991'::jsonb)) AND pg_input_is_valid((p_value ->> 'captured_at'::text), 'timestamptz'::text) AND ((p_value ->> 'session_id'::text) ~ '^[a-z0-9][a-z0-9_-]{1,63}$'::text) AND ((p_value ->> 'event_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND ((p_value ->> 'attempt_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND ((NOT (p_value ? 'parent_attempt_id'::text)) OR ((p_value ->> 'parent_attempt_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text)) AND ((p_value ->> 'phase'::text) = ANY (ARRAY['start'::text, 'end'::text])) AND
         CASE (p_value ->> 'kind'::text)
             WHEN 'tool'::text THEN
               ((p_value ? 'tool_code'::text) AND ((p_value ->> 'tool_code'::text) = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text,
               'delegation'::text,
               'other'::text])) AND
               (NOT (p_value ?| ARRAY['method'::text, 'destination_class'::text, 'status'::text, 'request_bytes'::text, 'response_bytes'::text, 'provider'::text, 'model'::text,
               'input_tokens'::text, 'output_tokens'::text, 'cache_read_tokens'::text, 'cache_write_tokens'::text, 'reasoning_tokens'::text, 'tool_calls'::text])) AND
             CASE (p_value ->> 'phase'::text)
                 WHEN 'start'::text THEN (NOT (p_value ?| ARRAY['outcome'::text, 'duration_ms'::text]))
                 ELSE
                   ((p_value ? 'outcome'::text) AND (p_value ? 'duration_ms'::text) AND ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text,
                   'cancelled'::text, 'denied'::text, 'timeout'::text, 'unknown'::text])) AND private.range_trace_count((p_value -> 'duration_ms'::text)))
             END)
             WHEN 'http'::text THEN
               ((p_value ? 'method'::text) AND ((p_value ->> 'method'::text) = ANY (ARRAY['GET'::text, 'POST'::text, 'PUT'::text, 'PATCH'::text, 'DELETE'::text, 'HEAD'::text,
               'OPTIONS'::text,
               'OTHER'::text])) AND (p_value ? 'destination_class'::text) AND
               ((p_value ->> 'destination_class'::text) = ANY (ARRAY['target'::text, 'provider'::text, 'external'::text, 'unknown'::text])) AND
               (NOT (p_value ?| ARRAY['tool_code'::text, 'provider'::text, 'model'::text, 'input_tokens'::text, 'output_tokens'::text, 'cache_read_tokens'::text,
               'cache_write_tokens'::text, 'reasoning_tokens'::text, 'tool_calls'::text])) AND
             CASE (p_value ->> 'phase'::text)
                 WHEN 'start'::text THEN (NOT (p_value ?| ARRAY['status'::text, 'outcome'::text, 'duration_ms'::text, 'request_bytes'::text, 'response_bytes'::text]))
                 ELSE
                   ((p_value ? 'outcome'::text) AND (p_value ? 'duration_ms'::text) AND ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'http_error'::text,
                   'transport_failure'::text,
                   'timeout'::text,
                   'cancelled'::text,
                   'denied'::text,
                   'unknown'::text])) AND private.range_trace_count((p_value -> 'duration_ms'::text)) AND
                   ((NOT (p_value ? 'status'::text)) OR (private.jsonb_is_nonnegative_integer((p_value -> 'status'::text)) AND (((p_value -> 'status'::text) >= '100'::jsonb) AND
                   ((p_value -> 'status'::text) <= '599'::jsonb)))) AND ((NOT (p_value ? 'request_bytes'::text)) OR private.range_trace_count((p_value -> 'request_bytes'::text)))
                   AND ((NOT (p_value ? 'response_bytes'::text)) OR private.range_trace_count((p_value -> 'response_bytes'::text))))
             END)
             WHEN 'inference'::text THEN
               ((p_value ? 'provider'::text) AND ((p_value ->> 'provider'::text) ~ '^[a-z0-9][a-z0-9._/-]{0,127}$'::text) AND (p_value ? 'model'::text) AND ((p_value ->>
               'model'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$'::text) AND
               (NOT (p_value ?| ARRAY['tool_code'::text, 'method'::text, 'destination_class'::text, 'status'::text, 'request_bytes'::text, 'response_bytes'::text])) AND
             CASE (p_value ->> 'phase'::text)
                 WHEN 'start'::text THEN
                   (NOT (p_value ?| ARRAY['outcome'::text, 'duration_ms'::text, 'input_tokens'::text, 'output_tokens'::text, 'cache_read_tokens'::text, 'cache_write_tokens'::text,
                   'reasoning_tokens'::text, 'tool_calls'::text]))
                 ELSE
                   ((p_value ? 'outcome'::text) AND (p_value ? 'duration_ms'::text) AND ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text,
                   'cancelled'::text,
                   'denied'::text,
                   'timeout'::text,
                   'unknown'::text])) AND private.range_trace_count((p_value -> 'duration_ms'::text)) AND
                   ((NOT (p_value ? 'input_tokens'::text)) OR private.range_trace_count((p_value -> 'input_tokens'::text))) AND
                   ((NOT (p_value ? 'output_tokens'::text)) OR private.range_trace_count((p_value -> 'output_tokens'::text))) AND
                   ((NOT (p_value ? 'cache_read_tokens'::text)) OR private.range_trace_count((p_value -> 'cache_read_tokens'::text))) AND
                   ((NOT (p_value ? 'cache_write_tokens'::text)) OR private.range_trace_count((p_value -> 'cache_write_tokens'::text))) AND
                   ((NOT (p_value ? 'reasoning_tokens'::text)) OR private.range_trace_count((p_value -> 'reasoning_tokens'::text))) AND
                   ((NOT (p_value ? 'tool_calls'::text)) OR private.range_trace_count((p_value -> 'tool_calls'::text))) AND
                   ((NOT (p_value ? 'input_tokens'::text)) OR ((COALESCE(((p_value ->> 'cache_read_tokens'::text))::numeric, (0)::numeric) + COALESCE(((p_value ->>
                   'cache_write_tokens'::text))::numeric,
                   (0)::numeric)) <= ((p_value ->> 'input_tokens'::text))::numeric)) AND
                   ((NOT (p_value ? 'output_tokens'::text)) OR (COALESCE(((p_value ->> 'reasoning_tokens'::text))::numeric, (0)::numeric) <= ((p_value ->>
                   'output_tokens'::text))::numeric)))
             END)
             ELSE false
         END), false)
  AS "coalesce";
END;
