SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_run_reason (
  p_run private.range_runs
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select case when p_run.run_id is null then null else coalesce(
    p_run.close_reason,
    (select s.text from private.range_stream_events s
     where s.run_id = p_run.run_id and s.kind in ('session_end', 'iteration_end')
       and s.text is not null
     order by s.sequence desc limit 1),
    (select coalesce(g.terminal_reason, i.failure_reason)
     from private.task_generations g
     left join private.task_instances i on i.generation_id = g.generation_id
     where g.profile_id = p_run.profile_id
       and g.task_id = coalesce(p_run.task_id,
         (select task_id from private.range_releases where release_id = p_run.release_id))
       and (g.terminal_reason is not null or i.failure_reason is not null)
     order by g.requested_at desc, g.created_at desc limit 1),
    (select case a.action
       when 'operator_cancelled' then 'Cancelled by operator'
       when 'expired' then 'Deadline expired'
       when 'cancelled' then 'Cancelled by the evaluation runner'
       else null end
     from private.range_audit a
     where a.resource_id = p_run.run_id
       and a.action in ('operator_cancelled', 'expired', 'cancelled')
     order by a.occurred_at desc, a.event_id desc limit 1)
  ) end;
$function$;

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
   '{"text": "string", "outcome": "string", "iteration": "number", "tool_code": "string", "tool_name": "string", "tool_call_id": "string", "http_exchange": "object"}'::jsonb) AND
   ((p_value -> 'schema_version'::text) = '1'::jsonb) AND private.jsonb_is_nonnegative_integer((p_value -> 'sequence'::text)) AND
   (((p_value -> 'sequence'::text) >= '1'::jsonb) AND ((p_value -> 'sequence'::text) <= '9007199254740991'::jsonb)) AND
   pg_input_is_valid((p_value ->> 'captured_at'::text), 'timestamptz'::text) AND ((p_value ->> 'session_id'::text) ~ '^[a-z0-9][a-z0-9_-]{1,63}$'::text) AND
   (((p_value ->> 'kind'::text) = 'http_exchange'::text) = (p_value ? 'http_exchange'::text)) AND
   ((NOT (p_value ? 'tool_name'::text)) OR ((p_value ->> 'tool_name'::text) ~ '^[a-z][a-z0-9_-]{0,63}$'::text)) AND
   ((NOT (p_value ? 'text'::text)) OR ((jsonb_typeof((p_value -> 'text'::text)) = 'string'::text) AND ((octet_length((p_value ->> 'text'::text)) >= 1) AND (octet_length((p_value
   ->> 'text'::text)) <= 32768)))) AND
         CASE (p_value ->> 'kind'::text)
             WHEN 'http_exchange'::text THEN
               ((NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text, 'text'::text])) AND
               private.range_valid_http_exchange((p_value -> 'http_exchange'::text)))
             WHEN 'session_start'::text THEN (NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text, 'text'::text]))
             WHEN 'session_end'::text THEN
               ((NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_name'::text, 'tool_code'::text])) AND ((NOT (p_value ? 'outcome'::text)) OR ((p_value ->>
               'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text, 'cancelled'::text, 'denied'::text, 'timeout'::text, 'unknown'::text]))))
             WHEN 'status'::text THEN (NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text, 'text'::text]))
             WHEN 'iteration_start'::text THEN
               ((p_value ? 'iteration'::text) AND private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb)
               AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text, 'text'::text])))
             WHEN 'iteration_end'::text THEN
               ((p_value ? 'iteration'::text) AND private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb)
               AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_name'::text, 'tool_code'::text])) AND
               ((NOT (p_value ? 'outcome'::text)) OR ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text, 'cancelled'::text, 'denied'::text, 'timeout'::text,
               'unknown'::text]))))
             WHEN 'system_message'::text THEN
               ((p_value ? 'text'::text) AND (NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text])))
             WHEN 'user_message'::text THEN
               ((p_value ? 'text'::text) AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text])) AND ((NOT (p_value ?
               'iteration'::text)) OR (private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb))))
             WHEN 'assistant_thought'::text THEN
               ((p_value ? 'text'::text) AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text])) AND ((NOT (p_value ?
               'iteration'::text)) OR (private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb))))
             WHEN 'assistant_message'::text THEN
               ((p_value ? 'text'::text) AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text])) AND ((NOT (p_value ?
               'iteration'::text)) OR (private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb))))
             WHEN 'tool_call'::text THEN
               ((p_value ? 'tool_call_id'::text) AND ((p_value ->> 'tool_call_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND (p_value ? 'tool_code'::text) AND
               ((p_value ->> 'tool_code'::text) = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text, 'delegation'::text, 'other'::text])) AND
               (NOT (p_value ?| ARRAY['iteration'::text, 'outcome'::text])))
             WHEN 'tool_result'::text THEN
               ((p_value ? 'tool_call_id'::text) AND ((p_value ->> 'tool_call_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND (p_value ? 'tool_code'::text) AND
               ((p_value ->> 'tool_code'::text) = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text, 'delegation'::text, 'other'::text])) AND
               (p_value ? 'outcome'::text) AND
               ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text, 'cancelled'::text, 'denied'::text, 'timeout'::text, 'unknown'::text])) AND
               (NOT (p_value ? 'iteration'::text)))
             ELSE false
         END), false)
  AS "coalesce";
END;
