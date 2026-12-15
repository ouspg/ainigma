-- Share the Auth, builder, worker and ingress fixtures from range_lifecycle.
savepoint evaluation_plans;
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('replacement-process'))$$);
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('replacement-process'))$$);
select t.remember('matrix-manifest', t.value('ainigma_artifact_builder',
  $$select private.register_range_inventory(t.id('replacement-process'),
    jsonb_set(t.ref('inventory')::jsonb, '{tasks,1}', ((t.ref('inventory')::jsonb#>'{tasks,0}') - 'alias')
      || jsonb_build_object('key', 'other-answer', 'points', 55, 'digest', repeat('e', 64))))$$));
select t.remember('matrix-release', t.value('ainigma_range_api', $$select private.range_publish(
  t.ref('staff-session'), jsonb_build_object('manifest_digest', t.ref('matrix-manifest')))$$));
select t.remember('matrix', jsonb_build_object(
  'agent_id', k.agent_id, 'release_id', release->'release_id', 'request_id', gen_random_uuid(),
  'task_ids', jsonb_build_array(release#>'{tasks,1,task_id}', release#>'{tasks,0,task_id}'),
  'configurations', '[
    {"provider":"compatible-fixture","model":"Meta/Llama-3.1","harness":"fixture","effort":"high","repetitions":2,"timeout_seconds":45},
    {"provider":"external","model":"model-2","harness":"other","repetitions":1,"timeout_seconds":120}
  ]'::jsonb)::text)
from private.range_keys k cross join (select t.ref('matrix-release')::jsonb as release) fixture
where k.key_id = t.id('owner-key-id');

select t.denied('ainigma_range_api', $$select * from private.range_evaluation_trials$$,
  '42501', null, 'the API cannot read the queue directly');
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('owner-key'), t.ref('matrix')::jsonb)$$, 'PT401', 'session_required', 'an agent cannot queue plans');
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('emptyParticipant-session'), t.ref('matrix')::jsonb)$$,
  'PT403', 'staff_required', 'track access alone cannot queue a plan');
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  jsonb_set(t.ref('matrix')::jsonb, '{task_ids,1}', t.ref('published')::jsonb->'task_id'))$$,
  'PT404', 'task_not_found', 'an earlier release of the same task cannot enter a plan');
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  jsonb_set(t.ref('matrix')::jsonb, '{task_ids,1}', t.ref('matrix')::jsonb#>'{task_ids,0}'))$$,
  'PT400', 'invalid_evaluation', 'the same task cannot enter a plan twice');
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  jsonb_set(t.ref('matrix')::jsonb, '{configurations,1}', t.ref('matrix')::jsonb#>'{configurations,0}'))$$,
  'PT400', 'invalid_configuration', 'duplicate configurations are rejected');
select t.denied('ainigma_range_api', format($$select private.range_evaluation_create(t.ref('staff-session'),
  jsonb_set(t.ref('matrix')::jsonb, '{configurations,0}', (t.ref('matrix')::jsonb#>'{configurations,0}') || %L::jsonb))$$,
  patch), 'PT400', 'invalid_configuration', 'reject invalid configuration ' || patch)
from unnest(array['{"timeout_seconds":0}', '{"timeout_seconds":3601}', '{"timeout_seconds":0.5}',
  '{"repetitions":21}', '{"repetitions":0}', '{"model":"bad model"}', '{"provider":"service://host"}',
  '{"credential":"not-a-credential"}', '{"effort":null}']) patch;
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  jsonb_set(t.ref('matrix')::jsonb, '{configurations}', (select jsonb_agg(
    (t.ref('matrix')::jsonb#>'{configurations,0}') || jsonb_build_object('model', i::text, 'repetitions', 20))
    from generate_series(1,3) i)))$$, 'PT400', 'invalid_evaluation', 'the product is bounded to 100 trials');

select t.denied('ainigma_range_api', $$select private.range_evaluation_replay(t.ref('staff-session'),
  t.ref('matrix')::jsonb)$$, 'PT404', 'evaluation_not_found', 'replay cannot create an unseen plan');

savepoint stale_release;
select t.remember('old-plan', t.value('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('staff-session'), t.ref('matrix')::jsonb || jsonb_build_object(
    'request_id', gen_random_uuid(), 'release_id', t.id('release'),
    'task_ids', jsonb_build_array(t.ref('published')::jsonb->'task_id'),
    'configurations', (select jsonb_agg((t.ref('matrix')::jsonb#>'{configurations,0}') ||
      jsonb_build_object('model', i::text, 'repetitions', 20)) from generate_series(1,5) i)))$$));
select t.denied('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  jsonb_build_object('request_id',gen_random_uuid()))$$, 'PT409', 'builder_registration_required',
  'an unavailable release still reports its retryable admission error when alone');
select t.act('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  t.ref('matrix')::jsonb)$$);
select t.is('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  jsonb_build_object('request_id',gen_random_uuid()))#>>'{trial,release_id}'$$,
  t.ref('matrix')::jsonb->>'release_id', 'claims can look past a full unavailable 100-trial plan');
select t.is('ainigma_range_api', $$select private.range_evaluation_get(t.ref('staff-session'),
  t.ref('old-plan')::jsonb)->>'status'$$, 'queued', 'skipped work stays queued without consuming any deadline');
rollback to savepoint stale_release;

select t.remember('plan-id', t.value('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('staff-session'), t.ref('matrix')::jsonb)$$));
select t.is_json('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  t.ref('matrix')::jsonb)$$, t.ref('plan-id')::jsonb, 'an identical queue retry returns the original plan');
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  jsonb_set(t.ref('matrix')::jsonb, '{configurations,1,timeout_seconds}', '1'))$$,
  'PT409', 'request_conflict', 'a queue retry cannot change a timeout');
savepoint disabled;
select t.act('ainigma_range_api', $$select private.range_disable_agent(t.ref('staff-session'),
  jsonb_build_object('agent_id',t.ref('matrix')::jsonb->'agent_id'))$$);
select t.is_json('ainigma_range_api', $$select private.range_evaluation_replay(t.ref('staff-session'),
  t.ref('matrix')::jsonb)$$, t.ref('plan-id')::jsonb, 'lost creation responses survive agent disablement');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  t.ref('matrix')::jsonb)$$, t.ref('plan-id')::jsonb, 'creation checks for exact retries before new admission');
select t.denied('ainigma_range_api', $$select private.range_evaluation_replay(t.ref('staff-session'),
  t.ref('matrix')::jsonb || jsonb_build_object('agent_id',gen_random_uuid()))$$,
  'PT409', 'request_conflict', 'replay compares all input against the original plan');
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  t.ref('matrix')::jsonb || jsonb_build_object('request_id',gen_random_uuid()))$$,
  'PT404', 'agent_not_found', 'the disabled agent still cannot receive new work');
rollback to savepoint disabled;
select t.denied('ainigma_range_api', $$select private.range_evaluation_replay(t.ref('emptyParticipant-session'),
  t.ref('matrix')::jsonb)$$, 'PT404', 'evaluation_not_found', 'replay belongs to the creating operator');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_list(
  t.ref('emptyParticipant-session'), '{}')$$, '{"evaluations":[],"next_after":null}', 'other operators cannot list the plan');
select t.denied('ainigma_range_api', $$select private.range_evaluation_list(t.ref('emptyParticipant-session'),
  jsonb_build_object('after', t.ref('plan-id')::jsonb->'evaluation_id'))$$,
  'PT404', 'evaluation_not_found', 'a cursor cannot reveal another operator’s plan');
savepoint paging;
select t.act('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  t.ref('matrix')::jsonb || jsonb_build_object('request_id',gen_random_uuid()))$$) from generate_series(1,30);
select t.remember('page', t.value('ainigma_range_api',
  $$select private.range_evaluation_list(t.ref('staff-session'), '{"after":null}')$$));
select extensions.ok(jsonb_array_length(t.ref('page')::jsonb->'evaluations') = 30
  and t.ref('page')::jsonb->'next_after' = t.ref('page')::jsonb#>'{evaluations,29,evaluation_id}',
  'the next cursor names the last visible plan on a full page');
select extensions.ok((select page->'next_after' = 'null'::jsonb and jsonb_array_length(page->'evaluations') = 1
  and page#>'{evaluations,0,evaluation_id}' = t.ref('plan-id')::jsonb->'evaluation_id'
  from (select private.range_evaluation_list(t.ref('staff-session'),
    jsonb_build_object('after', t.ref('page')::jsonb->'next_after')) as page) result),
  'an older evaluation remains reachable without repeating the cursor');
rollback to savepoint paging;
select t.denied('ainigma_range_api', $$select private.range_evaluation_get(
  t.ref('emptyParticipant-session'), t.ref('plan-id')::jsonb)$$,
  'PT404', 'evaluation_not_found', 'other operators cannot read a plan by ID');
select t.denied('ainigma_range_api', $$select private.range_evaluation_cancel(
  t.ref('emptyParticipant-session'), t.ref('plan-id')::jsonb)$$,
  'PT404', 'evaluation_not_found', 'other operators cannot cancel a plan by ID');
select extensions.ok((select plan->>'status' = 'queued' and jsonb_array_length(plan->'trials') = 6
  and plan->'configurations' = t.ref('matrix')::jsonb->'configurations'
  and plan#>'{trials,0}' @> '{"configuration_index":0,"task_key":"other-answer","repetition":1,"max_points":55,
    "status":"queued","run_id":null,"elapsed_ms":null,"points":null}'::jsonb
  and plan#>'{trials,3}' @> '{"configuration_index":0,"task_key":"test-answer","repetition":2}'::jsonb
  and plan#>'{trials,4}' @> '{"configuration_index":1,"task_key":"other-answer","repetition":1}'::jsonb
  from (select private.range_evaluation_get(t.ref('staff-session'), t.ref('plan-id')::jsonb) as plan) result),
  'the ordered matrix is durable before enrollment and has no invented runtime or score');

select t.remember('claim', jsonb_build_object('request_id', gen_random_uuid())::text);
select t.denied('ainigma_range_api', $$select private.range_evaluation_claim(
  t.ref('staff-session'), t.ref('claim')::jsonb)$$, 'PT401', 'agent_key_required', 'operators cannot claim');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(
  t.ref('peer-key'), t.ref('claim')::jsonb)$$, '{"trial":null}', 'a different agent sees no work');
savepoint revoked;
update private.range_operators set enabled = false where user_id = t.user_id('staff');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(
  t.ref('owner-key'), t.ref('claim')::jsonb)$$, '{"trial":null}', 'a revoked operator cannot delegate new work');
rollback to savepoint revoked;
update private.worker_hosts set last_seen_at = now() - interval '1 minute' where worker_host_id = t.id('worker');
select t.denied('ainigma_range_api', $$select private.range_evaluation_claim(
  t.ref('owner-key'), t.ref('claim')::jsonb)$$, 'PT503', 'range_workers_unavailable',
  'an unavailable worker cannot consume a trial or start its clock');
rollback to savepoint revoked;

select t.remember('claimed', t.value('ainigma_range_api',
  $$select private.range_evaluation_claim(t.ref('owner-key'), t.ref('claim')::jsonb)$$));
select t.remember('trial-run', t.ref('claimed')::jsonb#>>'{trial,run_id}');
select extensions.ok((select deadline_at - started_at = interval '45 seconds'
  and task_id = (t.ref('matrix')::jsonb#>>'{task_ids,0}')::uuid
  and t.ref('claimed')::jsonb#>'{trial,configuration}' = t.ref('matrix')::jsonb#>'{configurations,0}'
  from private.range_runs where run_id = t.id('trial-run')), 'claim binds exactly one task, configuration and deadline');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  t.ref('claim')::jsonb)$$, t.ref('claimed')::jsonb, 'a lost claim response is recoverable without a second run');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  jsonb_build_object('request_id',gen_random_uuid()))$$, '{"trial":null}', 'only one evaluation trial can be live');
select t.remember('inference', jsonb_build_object('run_id',t.id('trial-run'),'owner_id', t.user_id('staff'))::text);
select t.remember('other-key', t.value('ainigma_range_api',
  $$select private.range_issue_key(t.ref('staff-session'),
    jsonb_build_object('agent_id',t.ref('matrix')::jsonb->'agent_id'))->>'key'$$));
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('other-key'),
  t.ref('claim')::jsonb)$$, '{"trial":null}', 'a second key for the agent cannot replay its trial claim');
select t.denied('ainigma_range_api', $$select private.range_run(t.ref('other-key'),
  jsonb_build_object('run_id',t.id('trial-run')))$$, 'PT404', 'run_not_found',
  'another key for the agent cannot inspect a bound trial');
select t.denied('ainigma_range_api', $$select private.range_close(t.ref('other-key'),
  jsonb_build_object('run_id',t.id('trial-run'),'request_id',gen_random_uuid(),'outcome','cancelled'))$$,
  'PT404', 'run_not_found', 'another key for the agent cannot close a bound trial');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('other-key'),
  t.ref('inference')::jsonb)$$, '{"trial":null}', 'another key for the same agent cannot spend the inference grant');
savepoint ordinary;
select t.remember('ordinary', t.value('ainigma_range_api', $$select private.range_start(t.ref('owner-key'),
  jsonb_build_object('request_id',gen_random_uuid(),'release_id', t.ref('matrix')::jsonb->'release_id',
    'task_id', t.ref('matrix')::jsonb#>'{task_ids,0}'))->>'run_id'$$));
select t.is('ainigma_range_api', $$select private.range_run(t.ref('other-key'),
  jsonb_build_object('run_id',t.id('ordinary')))->>'status'$$, 'running',
  'ordinary runs remain available to another active key for the same agent');
rollback to savepoint ordinary;
select t.is_json('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('peer-key'),
  t.ref('inference')::jsonb)$$, '{"trial":null}', 'a different agent cannot spend the inference grant');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('owner-key'),
  t.ref('inference')::jsonb || jsonb_build_object('owner_id',t.user_id('owner')))$$,
  '{"trial":null}', 'the inference host must be bound to the exact plan owner');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('owner-key'),
  t.ref('inference')::jsonb)$$, t.ref('claimed')::jsonb, 'the host receives the bound inference configuration');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('owner-key'),
  t.ref('inference')::jsonb)$$, '{"trial":null}', 'an inference grant cannot be spent twice');
select t.remember('finish-trial', jsonb_build_object(
  'run_id', t.id('trial-run'), 'request_id', gen_random_uuid(), 'outcome', 'completed',
  'snapshot', jsonb_build_object('sequence', 1, 'captured_at', clock_timestamp(), 'input_tokens', 22))::text);
select t.act('ainigma_range_api', $$select private.range_close(t.ref('owner-key'), t.ref('finish-trial')::jsonb)$$);
select t.denied('ainigma_range_api', $$select private.range_close(t.ref('other-key'), t.ref('finish-trial')::jsonb)$$,
  'PT404', 'run_not_found', 'even an exact mutation replay requires the assigned key');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  t.ref('claim')::jsonb)$$, '{"trial":null}', 'stale retries cannot consume another repetition');
select t.remember('repeated-run', t.value('ainigma_range_api',
  $$select private.range_evaluation_claim(t.ref('owner-key'), jsonb_build_object('request_id',gen_random_uuid()))
  #>>'{trial,run_id}'$$));
select extensions.isnt(t.id('trial-run'), t.id('repeated-run'), 'repetitions get distinct runs');
select extensions.ok(private.range_evaluation_list(t.ref('staff-session'), '{}')#>'{evaluations,0}'
  @> '{"status":"running","trial_count":6,"finished_count":1}'::jsonb,
  'progress counts terminal runs across all configurations');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_cancel(
  t.ref('staff-session'), t.ref('plan-id')::jsonb)$$, t.ref('plan-id')::jsonb, 'cancel the plan');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_cancel(
  t.ref('staff-session'), t.ref('plan-id')::jsonb)$$, t.ref('plan-id')::jsonb, 'plan cancellation is idempotent');
select extensions.ok((select plan->>'status' = 'cancelled'
  and plan#>>'{trials,0,status}' = 'completed' and plan#>>'{trials,0,run_id}' = t.ref('trial-run')
  and plan#>'{trials,0,points}' = report->'points' and plan#>'{trials,0,elapsed_ms}' = report->'elapsed_ms'
  and plan#>>'{trials,1,status}' = 'cancelled' and plan#>>'{trials,1,run_id}' = t.ref('repeated-run')
  and plan#>'{trials,2}' @> '{"status":"cancelled","run_id":null,"points":null,"elapsed_ms":null}'::jsonb
  from (select private.range_evaluation_get(t.ref('staff-session'), t.ref('plan-id')::jsonb) as plan,
    private.range_run(t.ref('owner-key'), jsonb_build_object('run_id',t.id('trial-run'))) as report) result),
  'cancellation preserves prior evidence, closes live work and prevents unstarted trials');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  jsonb_build_object('request_id',gen_random_uuid()))$$, '{"trial":null}', 'cancelled plans stay out of the queue');

-- A real, short deadline exercises expiry before the maintenance pass.
select t.remember('timed-plan', t.value('ainigma_range_api',
  $$select private.range_evaluation_create(t.ref('staff-session'), t.ref('matrix')::jsonb || jsonb_build_object(
    'request_id', gen_random_uuid(), 'task_ids', jsonb_build_array(t.ref('matrix')::jsonb#>'{task_ids,1}'),
    'configurations', jsonb_build_array((t.ref('matrix')::jsonb#>'{configurations,1}') || '{"timeout_seconds":1}')))$$));
select t.remember('timed-trial', t.value('ainigma_range_api',
  $$select private.range_evaluation_claim(t.ref('owner-key'), jsonb_build_object('request_id', gen_random_uuid()))
    ->'trial'$$));
select t.is_json('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('owner-key'),
  jsonb_build_object('run_id', t.ref('timed-trial')::jsonb->'run_id', 'owner_id', t.user_id('staff')))$$,
  '{"trial":null}', 'a different provider cannot use the compatible inference grant');
select pg_sleep_until((t.ref('timed-trial')::jsonb->>'deadline_at')::timestamptz);
select extensions.ok((select plan->>'status' = 'completed' and plan#>'{trials,0}'
    @> '{"status":"expired","points":0,"elapsed_ms":1000}'::jsonb
  from (select private.range_evaluation_get(t.ref('staff-session'), t.ref('timed-plan')::jsonb) as plan) result),
  'an expired unsolved trial has a zero award and exact bounded elapsed time');
select t.act('ainigma_range_api', $$select private.range_evaluation_cancel(
  t.ref('staff-session'), t.ref('timed-plan')::jsonb)$$);
select t.is('ainigma_range_api', $$select private.range_evaluation_list(
  t.ref('staff-session'), '{}')#>>'{evaluations,0,status}'$$, 'completed',
  'late cancellation cannot replace a finished evaluation');
rollback to savepoint evaluation_plans;
