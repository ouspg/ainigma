SET local check_function_bodies = off;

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
  if v_before is not null then
    with page as (
      select e.sequence, e.payload from private.range_activity_events e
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
    select e.sequence, e.payload from private.range_activity_events e
    where e.run_id = v_run and e.sequence > v_after
    order by e.sequence limit 100
  )
  select coalesce(jsonb_agg(p.payload order by p.sequence), '[]'::jsonb), max(p.sequence)
  into v_page, v_after from page p;
  return jsonb_build_object('events', v_page, 'next_after', v_after);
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
  delete from private.range_requests q where q.run_id = any(v_runs);
  delete from private.range_snapshots s where s.run_id = any(v_runs);
  delete from private.range_activity_events a where a.run_id = any(v_runs);
  delete from private.range_stream_events e where e.run_id = any(v_runs);
  delete from private.range_operator_starts o where o.run_id = any(v_runs);
  delete from private.range_evaluation_trials t where t.evaluation_id = v_id;
  delete from private.range_runs r where r.run_id = any(v_runs);
  delete from private.range_evaluations e where e.evaluation_id = v_id;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('evaluation_delete', v_operator.user_id, v_id);
  return jsonb_build_object('evaluation_id', v_id);
end
$function$;

ALTER FUNCTION "private"."range_evaluation_delete"(text, jsonb) OWNER TO "ainigma_function_owner";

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
  if v_before is not null then
    -- Return the newest page older than the cursor, still chronological.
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

REVOKE ALL ON FUNCTION "private"."range_evaluation_delete"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_delete"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON TABLE "private"."range_activity_events" FROM "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_activity_events" TO "ainigma_function_owner";

REVOKE ALL ON TABLE "private"."range_evaluation_trials" FROM "ainigma_function_owner";

REVOKE ALL ("claim_id") ON TABLE "private"."range_evaluation_trials" FROM "ainigma_function_owner";

GRANT UPDATE ("claim_id") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

REVOKE ALL ("claim_key_id") ON TABLE "private"."range_evaluation_trials" FROM "ainigma_function_owner";

GRANT UPDATE ("claim_key_id") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

REVOKE ALL ("inference_requested_at") ON TABLE "private"."range_evaluation_trials" FROM "ainigma_function_owner";

GRANT UPDATE ("inference_requested_at") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

REVOKE ALL ("inference_requests") ON TABLE "private"."range_evaluation_trials" FROM "ainigma_function_owner";

GRANT UPDATE ("inference_requests") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

REVOKE ALL ("run_id") ON TABLE "private"."range_evaluation_trials" FROM "ainigma_function_owner";

GRANT UPDATE ("run_id") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

REVOKE ALL ON TABLE "private"."range_evaluations" FROM "ainigma_function_owner";

REVOKE ALL ("cancelled_at") ON TABLE "private"."range_evaluations" FROM "ainigma_function_owner";

GRANT UPDATE ("cancelled_at") ON TABLE "private"."range_evaluations" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_evaluations" TO "ainigma_function_owner";

REVOKE ALL ON TABLE "private"."range_operator_starts" FROM "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_operator_starts" TO "ainigma_function_owner";

REVOKE ALL ON TABLE "private"."range_requests" FROM "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_requests" TO "ainigma_function_owner";

REVOKE ALL ON TABLE "private"."range_runs" FROM "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."range_runs" TO "ainigma_function_owner";

REVOKE ALL ON TABLE "private"."range_snapshots" FROM "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_snapshots" TO "ainigma_function_owner";

REVOKE ALL ON TABLE "private"."range_stream_events" FROM "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_stream_events" TO "ainigma_function_owner";
