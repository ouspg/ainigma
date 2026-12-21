-- Run inside the lifecycle transaction with a live scoped run and real RPCs.
savepoint http_exchange;
select t.remember('exchange', jsonb_build_object(
  'schema_version', 1, 'sequence', 1, 'captured_at', '2026-01-01T00:00:00Z',
  'session_id', 'session-1', 'kind', 'http_exchange',
  'http_exchange', jsonb_build_object(
    'attempt_id', 'http-1', 'url', 'https://target.test/api?token=[redacted]',
    'request_http_version', 'HTTP/1.1', 'response_http_version', 'HTTP/2',
    'upstream_connection_id', 1, 'upstream_connection_reused', false, 'upstream_tls_version', 'TLS 1.3',
    'dns_ms', 0, 'tcp_connect_ms', 2, 'tls_handshake_ms', 7, 'response_headers_ms', 9,
    'request_headers', '[{"name":"authorization","value":"[redacted]"}]'::jsonb,
    'response_headers', '[{"name":"content-type","value":"text/plain"}]'::jsonb,
    'request_body_unavailable', 'filtered', 'response_body', 'preview',
    'request_body_truncated', false, 'response_body_truncated', true,
    'response_headers_truncated', true
  ))::text);
select t.remember('exchange-batch', (t.ref('run-body')::jsonb ||
  jsonb_build_object('events', jsonb_build_array(t.ref('exchange')::jsonb)))::text);
select t.denied('ainigma_range_api', $$select private.range_record_stream(
  t.ref('peer-key'), t.ref('exchange-batch')::jsonb)$$,
  'PT404', 'run_not_found', 'another agent cannot write HTTP diagnostics');
select t.is_json('ainigma_range_api', $$select private.range_record_stream(
  t.ref('owner-key'), t.ref('exchange-batch')::jsonb)$$,
  '{"accepted":1,"sequence":1}', 'the run owner can append a sanitized HTTP exchange');
select t.is_json('ainigma_range_api', $$select private.range_record_stream(
  t.ref('owner-key'), t.ref('exchange-batch')::jsonb)$$,
  '{"accepted":0,"sequence":1}', 'an identical HTTP exchange replay is idempotent');
select t.denied('ainigma_range_api', $$select private.range_record_stream(t.ref('owner-key'),
  jsonb_set(t.ref('exchange-batch')::jsonb, '{events,0,http_exchange,response_body}', '"changed"'))$$,
  'PT409', 'stream_conflict', 'HTTP diagnostic contents are immutable on retry');
select t.denied('ainigma_range_api', $$select private.range_record_stream(t.ref('owner-key'),
  jsonb_set(t.ref('exchange-batch')::jsonb, '{events,0,http_exchange,response_headers_ms}', '10'))$$,
  'PT409', 'stream_conflict', 'HTTP timings are immutable on retry');
select t.denied('ainigma_range_api', $$select private.range_record_stream(t.ref('owner-key'),
  jsonb_set(t.ref('exchange-batch')::jsonb, '{events,0,http_exchange,request_headers,0,value}', '"raw"'))$$,
  'PT400', 'invalid_stream', 'an unredacted authorization header is rejected before recording');
select t.denied('ainigma_range_api', $$select private.range_stream(
  t.ref('owner-key'), t.ref('run-body')::jsonb)$$,
  'PT401', 'session_required', 'an agent cannot read even its own diagnostic stream');
select t.denied('ainigma_range_api', $$select private.range_stream(
  t.ref('owner-session'), t.ref('run-body')::jsonb)$$,
  'PT404', 'run_not_found', 'another track cannot discover the HTTP diagnostic stream');
select t.is('ainigma_range_api', $$select x->>'response_headers_ms' = '9' and x->>'url' = 'https://redacted.invalid/'
  and not x ? 'response_body' and x->'response_headers' = '[]'::jsonb
  from (select private.range_stream(t.ref('emptyParticipant-session'), t.ref('run-body')::jsonb)
    #>'{events,0,http_exchange}' x) report$$, true, 'peer trace carries timings without raw HTTP content');
select t.is_json('ainigma_range_api', $$select private.range_stream(
  t.ref('staff-session'), t.ref('run-body')::jsonb)#>'{events,0,http_exchange}'$$,
  t.ref('exchange')::jsonb->'http_exchange', 'authorized staff read the exact bounded previews');
select t.is_json('ainigma_range_api', $$select private.range_activity_events(
  t.ref('staff-session'), t.ref('run-body')::jsonb)$$,
  '{"events":[],"next_after":null}', 'HTTP previews remain separate from scoring evidence');
select extensions.ok(not private.range_valid_stream_event(
  jsonb_set(t.ref('exchange')::jsonb, '{kind}', '"status"')),
  'other stream events reject HTTP details');
select extensions.ok(private.range_valid_stream_event(event), label)
from (values
  (jsonb_build_object('schema_version',1,'sequence',2,'captured_at','2026-01-01T00:00:00Z',
    'session_id','session-1','kind','system_message','text','visible guidance'),
    'system guidance is valid visible conversation'),
  (jsonb_build_object('schema_version',1,'sequence',3,'captured_at','2026-01-01T00:00:00Z',
    'session_id','session-1','kind','user_message','iteration',0,'text','task brief'),
    'user prompts may be attached to an iteration'),
  (jsonb_build_object('schema_version',1,'sequence',4,'captured_at','2026-01-01T00:00:00Z',
    'session_id','session-1','kind','tool_call','tool_call_id','call-1','tool_name','submit_answers',
    'tool_code','other','text','{"answers":{"flag":"[redacted]"}}'),
    'tool calls retain sanitized arguments and a tool name'),
  (jsonb_build_object('schema_version',1,'sequence',5,'captured_at','2026-01-01T00:00:00Z',
    'session_id','session-1','kind','tool_result','tool_call_id','call-1','tool_name','http',
    'tool_code','http','outcome','success','text','HTTP 200'),
    'tool results retain sanitized output'),
  (jsonb_build_object('schema_version',1,'sequence',6,'captured_at','2026-01-01T00:00:00Z',
    'session_id','session-1','kind','assistant_thought','iteration',0,'text','visible reasoning'),
    'assistant thinking traces are valid visible conversation'),
  (jsonb_build_object('schema_version',1,'sequence',7,'captured_at','2026-01-01T00:00:00Z',
    'session_id','session-1','kind','iteration_end','iteration',2,'outcome','error',
    'text','Model inference failed: provider unavailable'),
    'iteration failures may carry a terminal reason')
) as valid(event, label);
select extensions.ok(not private.range_valid_stream_event(event), label)
from (values
  (jsonb_build_object('schema_version',1,'sequence',2,'captured_at','2026-01-01T00:00:00Z',
    'session_id','session-1','kind','system_message'),
    'system messages require text'),
  (jsonb_build_object('schema_version',1,'sequence',3,'captured_at','2026-01-01T00:00:00Z',
    'session_id','session-1','kind','user_message','text','task brief','tool_name','http'),
    'user messages reject tool metadata'),
  (jsonb_build_object('schema_version',1,'sequence',4,'captured_at','2026-01-01T00:00:00Z',
    'session_id','session-1','kind','tool_call','tool_call_id','call-1','tool_name','Bad Name',
    'tool_code','http'),
    'tool names are bounded identifiers')
) as invalid(event, label);
select extensions.ok(private.range_valid_http_exchange(
  (t.ref('exchange')::jsonb->'http_exchange') - array['request_http_version','response_http_version',
    'upstream_connection_id','upstream_connection_reused','upstream_tls_version',
    'dns_ms','tcp_connect_ms','tls_handshake_ms','response_headers_ms']),
  'legacy previews remain valid without protocol and timing observations');
select extensions.ok(private.range_valid_http_exchange(
  (t.ref('exchange')::jsonb->'http_exchange') - array['dns_ms','tcp_connect_ms','tls_handshake_ms']
    || '{"upstream_connection_reused":true,"response_headers_ms":0,"upstream_tls_version":"TLS 1.2"}'::jsonb),
  'a reused connection reports no setup time and can return headers within a millisecond');
select extensions.ok(not private.range_valid_http_exchange(
  t.ref('exchange')::jsonb->'http_exchange' || patch), label)
from (values
  ('{"request_http_version":"HTTP/2.0"}'::jsonb, 'noncanonical request versions are rejected'),
  ('{"response_http_version":"unknown"}'::jsonb, 'unsupported response versions are rejected'),
  ('{"upstream_tls_version":"TLS 1.0"}'::jsonb, 'unsupported TLS versions are rejected'),
  ('{"upstream_connection_id":0}'::jsonb, 'connection numbers start at one'),
  ('{"upstream_connection_id":9007199254740992}'::jsonb, 'connection numbers must be safe integers'),
  ('{"upstream_connection_reused":true}'::jsonb, 'a reused connection cannot include setup timings'),
  ('{"upstream_connection_reused":"false"}'::jsonb, 'reuse must be boolean'),
  ('{"response_headers_ms":8}'::jsonb, 'connection setup cannot exceed the time to headers'),
  ('{"response_headers_ms":9007199254740992}'::jsonb, 'elapsed times must be safe integers'),
  ('{"response_headers_ms":null}'::jsonb, 'unknown times must be omitted'),
  ('{"dns_ms":-1}'::jsonb, 'DNS cannot have a negative duration'),
  ('{"tcp_connect_ms":0.1}'::jsonb, 'TCP time uses whole milliseconds'),
  ('{"tls_handshake_ms":"7"}'::jsonb, 'TLS time must be numeric'),
  ('{"request_body":"should be absent"}'::jsonb, 'an unavailable body cannot also contain text'),
  ('{"request_body_truncated":true}'::jsonb, 'an absent preview cannot be truncated'),
  ('{"response_body_unavailable":"unknown"}'::jsonb, 'unknown availability codes are rejected'),
  ('{"request_headers":[{"name":"x-ainigma-ticket","value":"[redacted]"}]}'::jsonb, 'the ingress ticket header is omitted entirely'),
  ('{"response_headers":[{"name":"set-cookie","value":"raw"}]}'::jsonb, 'raw cookies cannot appear in a response'),
  ('{"url":"https://user:password@target.test/"}'::jsonb, 'HTTP diagnostics reject credentials in URLs'),
  ('{"url":"https://target.test/#secret"}'::jsonb, 'HTTP diagnostics reject URL fragments'),
  ('{"unexpected":true}'::jsonb, 'the HTTP diagnostic record is closed to extra fields'),
  (jsonb_build_object('response_body', repeat('á', 4097)), 'body limits count UTF-8 bytes'),
  (jsonb_build_object('response_headers', (select jsonb_agg(jsonb_build_object(
    'name', 'vary', 'value', 'validate')) from generate_series(1,33))), 'header counts are bounded')
) as invalid(patch, label);

-- Escaped text can exceed the response limit well before 100 events. Supply
-- contiguous valid previews to exercise both sides of the byte cursor.
insert into private.range_stream_events(run_id, sequence, captured_at, session_id, kind, http_exchange)
select t.id('run'), n, now(), 'session-1', 'http_exchange',
  ((t.ref('exchange')::jsonb->'http_exchange') - 'request_body_unavailable') ||
  jsonb_build_object('attempt_id', 'http-' || n,
    'request_body', repeat(E'\n', 8192), 'response_body', repeat(E'\n', 8192))
from generate_series(2, 100) n;
select t.remember('exchange-page', t.value('ainigma_range_api',
  $$select private.range_stream(t.ref('staff-session'), t.ref('run-body')::jsonb)$$));
select extensions.ok(octet_length(t.ref('exchange-page')) < 2 * 1024 * 1024
  and (t.ref('exchange-page')::jsonb->>'next_after')::int between 2 and 99,
  'the operator page respects the response byte budget and returns a real cursor');
select t.is('ainigma_range_api', $$select private.range_stream(t.ref('staff-session'),
  t.ref('run-body')::jsonb || jsonb_build_object('after', t.ref('exchange-page')::jsonb->'next_after'))
  #>>'{events,0,sequence}'$$, ((t.ref('exchange-page')::jsonb->>'next_after')::int + 1)::text,
  'the next diagnostic page resumes at the first event excluded by the byte limit');
select t.remember('older-exchange-page', t.value('ainigma_range_api',
  $$select private.range_stream(t.ref('staff-session'),
    t.ref('run-body')::jsonb || jsonb_build_object('before', 101))$$));
select extensions.ok(
  jsonb_array_length(t.ref('older-exchange-page')::jsonb->'events') between 1 and 100
  and (t.ref('older-exchange-page')::jsonb->>'next_before')::int between 2 and 100
  and (select min((event->>'sequence')::int)
    from jsonb_array_elements(t.ref('older-exchange-page')::jsonb->'events') event)
    = (t.ref('older-exchange-page')::jsonb->>'next_before')::int,
  'backward diagnostic pagination returns the newest events before the cursor with next_before');
select t.is('ainigma_range_api', $$select private.range_stream(t.ref('staff-session'),
  t.ref('run-body')::jsonb || jsonb_build_object('before',
    t.ref('older-exchange-page')::jsonb->'next_before')) #>>'{events,0,sequence}'$$,
  '1', 'a backward diagnostic page reaches the oldest remaining event');
select t.denied('ainigma_range_api', $$select private.range_stream(t.ref('staff-session'),
  t.ref('run-body')::jsonb || '{"after":1,"before":100}'::jsonb)$$,
  'PT400', 'invalid_stream_query', 'diagnostic pagination accepts only one cursor direction');
rollback to savepoint http_exchange;
