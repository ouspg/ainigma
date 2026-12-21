-- Disposable web preview data. Auth operators are enrolled before this script.
begin;
select set_config('ainigma.preview_digest', :'digest', true);
select set_config('ainigma.preview_rates', :'card', true);

do $preview$
declare
  operator private.range_operators;
  release private.range_releases;
  v_release_id uuid;
  v_agent_id uuid;
  v_evaluation_id uuid;
  run private.range_runs;
  model text;
  plan jsonb;
  usage jsonb;
  activity jsonb;
  ordinal integer := 0;
  rates jsonb := current_setting('ainigma.preview_rates')::jsonb;
begin
  if (select count(*) from private.range_operators where track_key = 'local-range' and enabled) <> 2 then
    raise exception 'expected two disposable preview operators';
  end if;

  select * into operator from private.range_operators
  where track_key = 'local-range' and enabled order by user_id limit 1;
  v_release_id := (private.range_publish_manifest(operator, current_setting('ainigma.preview_digest'), null)
    ->> 'release_id')::uuid;
  select r.* into strict release from private.range_releases r where r.release_id = v_release_id;

  for operator in select * from private.range_operators where track_key = 'local-range' and enabled order by user_id
  loop
    ordinal := ordinal + 1;
    model := case ordinal when 1 then 'gpt-6.3-astra' else 'gpt-6.2-sol' end;
    -- Each operator can edit the same profile ID independently. The
    -- reserved domain cannot route to a provider, even if chat is opened.
    if not private.range_compatible_save(operator.user_id,
      jsonb_build_object('profile','preview','name','Preview connection ' || ordinal,
        'base_url','https://preview.invalid/v1','models',jsonb_build_array('preview/model-' || ordinal)),
      jsonb_build_object('base_url','https://preview.invalid/v1','api_key',gen_random_uuid())::text, null)
    then raise exception 'could not seed private preview profile'; end if;

    insert into private.range_agents (name, track_key)
    values ('Preview agent ' || ordinal, operator.track_key)
    returning range_agents.agent_id into v_agent_id;
    insert into private.range_audit (action, actor_id, resource_id)
    values ('agent', operator.user_id, v_agent_id);

    plan := jsonb_build_object(
      'request_id', gen_random_uuid(), 'agent_id', v_agent_id, 'release_id', v_release_id,
      'task_ids', jsonb_build_array(release.task_id), 'configurations', jsonb_build_array(jsonb_build_object(
        'provider', 'chatgpt', 'model', model, 'harness', 'ainigma-acp-v2', 'tool_calling', 'openai_chat',
        'repetitions', 1, 'timeout_seconds', 120
      ))
    );
    insert into private.range_evaluations (
      user_id, entitlement_version, request_id, fingerprint, agent_id, release_id, configurations, pricing
    ) values (
      operator.user_id, operator.entitlement_version, (plan->>'request_id')::uuid,
      private.range_evaluation_fingerprint(plan), v_agent_id, v_release_id, plan->'configurations',
      jsonb_build_array(private.range_price_terms(operator.user_id, rates, plan#>'{configurations,0}'))
    ) returning range_evaluations.evaluation_id into v_evaluation_id;

    run.started_at := clock_timestamp() - ordinal * interval '5 seconds';
    run.deadline_at := run.started_at + interval '120 seconds';
    run.profile_id := private.enroll_managed_participant(release.offering_id, run.deadline_at);
    insert into private.range_runs (release_id, task_id, agent_id, profile_id, started_at, deadline_at)
    values (v_release_id, release.task_id, v_agent_id, run.profile_id, run.started_at, run.deadline_at)
    returning * into run;
    insert into private.range_evaluation_trials (evaluation_id, agent_id, configuration_index, task_id, repetition, claim_id, run_id)
    values (v_evaluation_id, v_agent_id, 0, release.task_id, 1, gen_random_uuid(), run.run_id);

    usage := jsonb_build_object('input_tokens', ordinal * 120000, 'output_tokens', 8000, 'cache_read_tokens', 60000,
      'cache_write_tokens', 8000, 'reasoning_tokens', 1200, 'tool_calls', 1);
    perform private.range_record_snapshot(run.run_id, usage || jsonb_build_object('sequence', 1, 'captured_at', clock_timestamp()), true);
    activity := usage || jsonb_build_object(
      'schema_version', 1, 'sequence', 1, 'captured_at', run.started_at + interval '0.6 seconds', 'session_id', 'preview-session',
      'event_id', 'preview-inference', 'attempt_id', 'preview-attempt', 'kind', 'inference',
      'phase', 'end', 'outcome', 'success', 'duration_ms', 600, 'provider', 'chatgpt', 'model', model
    );
    if not private.range_valid_activity_event(activity) then
      raise exception 'invalid preview telemetry fixture';
    end if;
    insert into private.range_activity_events (run_id, sequence, captured_at, session_id, event_id, kind, phase, payload)
    values (run.run_id, 1, (activity->>'captured_at')::timestamptz, 'preview-session', 'preview-inference',
      'inference', 'end', activity);
    activity := jsonb_build_object(
      'schema_version', 1, 'sequence', 2, 'captured_at', run.started_at + interval '2 seconds',
      'session_id', 'preview-session', 'event_id', 'preview-request', 'attempt_id', 'preview-http',
      'kind', 'http', 'phase', 'end', 'method', 'GET', 'destination_class', 'target',
      'status', 200, 'outcome', 'success', 'duration_ms', 24
    );
    if not private.range_valid_activity_event(activity) then
      raise exception 'invalid preview HTTP fixture';
    end if;
    insert into private.range_activity_events (run_id, sequence, captured_at, session_id, event_id, kind, phase, payload)
    values (run.run_id, 2, (activity->>'captured_at')::timestamptz, 'preview-session', 'preview-request',
      'http', 'end', activity);
    insert into private.range_stream_events (run_id, sequence, captured_at, session_id, kind, text)
    values
      (run.run_id, 1, run.started_at, 'preview-session', 'session_start', null),
      (run.run_id, 2, run.started_at + interval '1 second', 'preview-session', 'assistant_message', 'Synthetic operator-only trace.'),
      (run.run_id, 6, run.started_at + interval '3 seconds', 'preview-session', 'session_end', null);
    insert into private.range_stream_events
      (run_id, sequence, captured_at, session_id, kind, tool_call_id, tool_code, tool_name, outcome, text)
    values
      (run.run_id, 3, run.started_at + interval '1.9 seconds', 'preview-session',
        'tool_call', 'preview-call', 'http', 'http', null, 'GET /status'),
      (run.run_id, 5, run.started_at + interval '2.1 seconds', 'preview-session',
        'tool_result', 'preview-call', 'http', 'http', 'success', 'Service ready');
    insert into private.range_stream_events (run_id, sequence, captured_at, session_id, kind, http_exchange)
    values (run.run_id, 4, run.started_at + interval '2 seconds', 'preview-session', 'http_exchange',
      '{"attempt_id":"preview-http","url":"https://target.invalid/status","request_headers":[],
        "response_headers":[{"name":"content-type","value":"text/plain"}],"response_body":"Service ready",
        "request_body_truncated":false,"response_body_truncated":false,"response_headers_ms":20}'::jsonb);
    perform private.range_finish(run, 'completed', null);
  end loop;
end
$preview$;
commit;
