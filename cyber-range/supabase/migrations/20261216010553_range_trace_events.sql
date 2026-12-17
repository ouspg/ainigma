SET local check_function_bodies = off;

CREATE TABLE "private"."range_activity_events" (
  "run_id"         uuid                     NOT NULL,
  "sequence"       bigint                   NOT NULL,
  "schema_version" integer                  NOT NULL DEFAULT 1,
  "captured_at"    timestamp with time zone NOT NULL,
  "received_at"    timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "session_id"     text                     NOT NULL,
  "event_id"       text                     NOT NULL,
  "kind"           text                     NOT NULL,
  "phase"          text                     NOT NULL,
  "payload"        jsonb                    NOT NULL,
  CONSTRAINT "range_activity_events_captured_at_check" CHECK (isfinite(captured_at)),
  CONSTRAINT "range_activity_events_kind_check" CHECK ((kind = ANY (ARRAY['tool'::text, 'http'::text, 'inference'::text]))),
  CONSTRAINT "range_activity_events_phase_check" CHECK ((phase = ANY (ARRAY['start'::text, 'end'::text]))),
  CONSTRAINT "range_activity_events_pkey" PRIMARY KEY (run_id, SEQUENCE),
  CONSTRAINT "range_activity_events_run_id_event_id_key" UNIQUE (run_id, event_id),
  CONSTRAINT "range_activity_events_schema_version_check" CHECK ((schema_version = 1)),
  CONSTRAINT "range_activity_events_sequence_check" CHECK (((sequence >= 1) AND (sequence <= '9007199254740991'::bigint)))
);

ALTER TABLE "private"."range_activity_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_activity_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_stream_events" (
  "run_id"         uuid                     NOT NULL,
  "sequence"       bigint                   NOT NULL,
  "schema_version" integer                  NOT NULL DEFAULT 1,
  "captured_at"    timestamp with time zone NOT NULL,
  "received_at"    timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "session_id"     text                     NOT NULL,
  "kind"           text                     NOT NULL,
  "iteration"      integer,
  "tool_call_id"   text,
  "tool_code"      text,
  "outcome"        text,
  "text"           text,
  CONSTRAINT "range_stream_events_captured_at_check" CHECK (isfinite(captured_at)),
  CONSTRAINT "range_stream_events_iteration_check" CHECK (((iteration >= 0) AND (iteration <= 2147483647))),
  CONSTRAINT "range_stream_events_kind_check"
    CHECK
    ((kind = ANY (ARRAY['session_start'::text, 'session_end'::text, 'iteration_start'::text, 'iteration_end'::text, 'assistant_message'::text, 'tool_call'::text,
    'tool_result'::text, 'status'::text]))),
  CONSTRAINT "range_stream_events_outcome_check"
    CHECK ((outcome = ANY (ARRAY['success'::text, 'error'::text, 'cancelled'::text, 'denied'::text, 'timeout'::text, 'unknown'::text]))),
  CONSTRAINT "range_stream_events_pkey" PRIMARY KEY (run_id, SEQUENCE),
  CONSTRAINT "range_stream_events_schema_version_check" CHECK ((schema_version = 1)),
  CONSTRAINT "range_stream_events_sequence_check" CHECK (((sequence >= 1) AND (sequence <= '9007199254740991'::bigint))),
  CONSTRAINT "range_stream_events_tool_code_check"
    CHECK ((tool_code = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text, 'delegation'::text, 'other'::text])))
);

ALTER TABLE "private"."range_stream_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_stream_events"
  FORCE ROW LEVEL SECURITY;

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
  v_after bigint;
  v_page jsonb;
begin
  if p_body ? 'after' and (
    jsonb_typeof(p_body->'after') <> 'number'
    or not private.range_trace_count(p_body->'after')) then
    raise sqlstate 'PT400' using message = 'invalid_activity_query';
  end if;
  v_after := coalesce((p_body->>'after')::bigint, 0);
  perform private.range_run_release(v_operator, p_body - 'after');
  with page as (
    select e.sequence, e.payload from private.range_activity_events e
    where e.run_id = (p_body->>'run_id')::uuid and e.sequence > v_after
    order by e.sequence limit 100
  )
  select coalesce(jsonb_agg(p.payload order by p.sequence), '[]'::jsonb), max(p.sequence)
  into v_page, v_after from page p;
  return jsonb_build_object('events', v_page, 'next_after', v_after);
end
$function$;

ALTER FUNCTION "private"."range_activity_events"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_record_activity (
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
  v_old private.range_activity_events;
  v_sequence bigint;
  v_max bigint;
  v_total bigint;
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
  select count(*), coalesce(max(sequence), 0) into v_total, v_max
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
    if v_total + v_count >= 4000 then
      raise sqlstate 'PT429' using message = 'activity_limit';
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

ALTER FUNCTION "private"."range_record_activity"(text, jsonb) OWNER TO "ainigma_function_owner";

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
          v_old.tool_call_id, v_old.tool_code, v_old.outcome, v_old.text)
        is distinct from
        (1, (v_event->>'captured_at')::timestamptz, v_event->>'session_id', v_event->>'kind',
         (v_event->>'iteration')::integer, v_event->>'tool_call_id', v_event->>'tool_code',
         v_event->>'outcome', v_event->>'text')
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
      session_id, kind, iteration, tool_call_id, tool_code, outcome, text)
    values (v_run.run_id, v_sequence, 1, (v_event->>'captured_at')::timestamptz,
      v_event->>'session_id', v_event->>'kind',
      (v_event->>'iteration')::integer, v_event->>'tool_call_id', v_event->>'tool_code',
      v_event->>'outcome', v_event->>'text');
    v_max := v_sequence;
    v_count := v_count + 1;
  end loop;
  return jsonb_build_object('accepted', v_count, 'sequence', v_max);
end
$function$;

ALTER FUNCTION "private"."range_record_stream"(text, jsonb) OWNER TO "ainigma_function_owner";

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
  with page as (
    select s.* from private.range_stream_events s
    where s.run_id = (p_body->>'run_id')::uuid and s.sequence > v_after
    order by s.sequence limit 100
  )
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
    'schema_version', p.schema_version,
    'sequence', p.sequence,
    'captured_at', p.captured_at,
    'session_id', p.session_id,
    'kind', p.kind,
    'iteration', p.iteration,
    'tool_call_id', p.tool_call_id,
    'tool_code', p.tool_code,
    'outcome', p.outcome,
    'text', p.text
  )) order by p.sequence), '[]'::jsonb), max(p.sequence)
  into v_page, v_after from page p;
  return jsonb_build_object('events', v_page, 'next_after', v_after);
end
$function$;

ALTER FUNCTION "private"."range_stream"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_trace_count (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (private.jsonb_is_nonnegative_integer(p_value) AND (p_value <= '9007199254740991'::jsonb));
END;

ALTER FUNCTION "private"."range_trace_count"(jsonb) OWNER TO "ainigma_function_owner";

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
   '{"kind": "string", "phase": "string", "event_id": "string", "sequence": "number", "attempt_id": "string", "session_id": "string", "captured_at": "string", "schema_version": "number"}'::jsonb, '{"model": "string", "method": "string", "status": "number", "outcome": "string", "provider": "string", "tool_code": "string", "duration_ms": "number", "request_bytes": "number", "response_bytes": "number", "destination_class": "string", "parent_attempt_id": "string"}'::jsonb) AND ((p_value -> 'schema_version'::text) = '1'::jsonb) AND private.jsonb_is_nonnegative_integer((p_value -> 'sequence'::text)) AND (((p_value -> 'sequence'::text) >= '1'::jsonb) AND ((p_value -> 'sequence'::text) <= '9007199254740991'::jsonb)) AND pg_input_is_valid((p_value ->> 'captured_at'::text), 'timestamptz'::text) AND ((p_value ->> 'session_id'::text) ~ '^[a-z0-9][a-z0-9_-]{1,63}$'::text) AND ((p_value ->> 'event_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND ((p_value ->> 'attempt_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND ((NOT (p_value ? 'parent_attempt_id'::text)) OR ((p_value ->> 'parent_attempt_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text)) AND ((p_value ->> 'phase'::text) = ANY (ARRAY['start'::text, 'end'::text])) AND
         CASE (p_value ->> 'kind'::text)
             WHEN 'tool'::text THEN
               ((p_value ? 'tool_code'::text) AND ((p_value ->> 'tool_code'::text) = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text,
               'delegation'::text,
               'other'::text])) AND
               (NOT (p_value ?| ARRAY['method'::text, 'destination_class'::text, 'status'::text, 'request_bytes'::text, 'response_bytes'::text, 'provider'::text, 'model'::text]))
               AND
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
               ((p_value ->> 'destination_class'::text) = ANY (ARRAY['target'::text, 'external'::text, 'unknown'::text])) AND
               (NOT (p_value ?| ARRAY['tool_code'::text, 'provider'::text, 'model'::text])) AND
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
                 WHEN 'start'::text THEN (NOT (p_value ?| ARRAY['outcome'::text, 'duration_ms'::text]))
                 ELSE
                   ((p_value ? 'outcome'::text) AND (p_value ? 'duration_ms'::text) AND ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text,
                   'cancelled'::text, 'denied'::text, 'timeout'::text, 'unknown'::text])) AND private.range_trace_count((p_value -> 'duration_ms'::text)))
             END)
             ELSE false
         END), false)
  AS "coalesce";
END;

ALTER FUNCTION "private"."range_valid_activity_event"(jsonb) OWNER TO "ainigma_function_owner";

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
   '{"text": "string", "outcome": "string", "iteration": "number", "tool_code": "string", "tool_call_id": "string"}'::jsonb) AND ((p_value -> 'schema_version'::text) = '1'::jsonb)
   AND private.jsonb_is_nonnegative_integer((p_value -> 'sequence'::text)) AND
   (((p_value -> 'sequence'::text) >= '1'::jsonb) AND ((p_value -> 'sequence'::text) <= '9007199254740991'::jsonb)) AND
   pg_input_is_valid((p_value ->> 'captured_at'::text), 'timestamptz'::text) AND ((p_value ->> 'session_id'::text) ~ '^[a-z0-9][a-z0-9_-]{1,63}$'::text) AND
         CASE (p_value ->> 'kind'::text)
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

ALTER FUNCTION "private"."range_valid_stream_event"(jsonb) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."range_activity_events"
  ADD CONSTRAINT "range_activity_events_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

ALTER TABLE "private"."range_stream_events"
  ADD CONSTRAINT "range_stream_events_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

CREATE INDEX range_activity_events_run_idx ON private.range_activity_events USING btree (run_id, SEQUENCE);

CREATE INDEX range_stream_events_run_idx ON private.range_stream_events USING btree (run_id, SEQUENCE);

CREATE POLICY "range_activity_events_function_access" ON "private"."range_activity_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_stream_events_function_access" ON "private"."range_stream_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."range_activity_events"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_activity_events"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_record_activity"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_record_activity"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_record_stream"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_record_stream"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_stream"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_stream"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_trace_count"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_activity_event"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_stream_event"(jsonb) FROM PUBLIC;

GRANT INSERT, SELECT ON TABLE "private"."range_activity_events" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_stream_events" TO "ainigma_function_owner";
