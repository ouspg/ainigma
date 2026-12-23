-- Share the Auth, builder, worker and ingress fixtures from range_lifecycle.
create function t.lease_request() returns jsonb language sql volatile set search_path = ''
begin atomic
  select jsonb_build_object('agent_key', 'ra_' || encode(extensions.gen_random_bytes(32), 'hex'));
end;
grant execute on function t.lease_request() to ainigma_range_api;
savepoint evaluation_plans;
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('replacement-process'))$$);
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('replacement-process'))$$);
-- The old plan below must lack a compatible source. Adding a sibling alone
-- would leave the original release buildable from this inventory.
select t.remember('task-limits', '{"runner_limits":{"pids":64,"cpu_percent":150},"sandbox_limits":{"memory_mib":768}}');
select t.remember('matrix-manifest', t.value('ainigma_artifact_builder',
  $$select private.register_range_inventory(t.id('replacement-process'),
    jsonb_set(t.ref('inventory')::jsonb, '{tasks}', jsonb_build_array(
      task || jsonb_build_object('version', '1.0.1', 'digest', repeat('c', 64)),
      (task - 'alias') || t.ref('task-limits')::jsonb ||
        jsonb_build_object('key', 'other-answer', 'points', 55, 'digest', repeat('e', 64)))))
    from (select t.ref('inventory')::jsonb#>'{tasks,0}' as task) fixture$$));
select t.remember('matrix-release', t.value('ainigma_range_api', $$select private.range_publish(
  t.ref('staff-session'), jsonb_build_object('manifest_digest', t.ref('matrix-manifest')))$$));
select t.is('ainigma_range_api', $$select private.range_challenges(t.ref('staff-session'), '{}')
  #>'{manifests,0,tasks,1}' @> t.ref('task-limits')::jsonb$$, true,
  'catalog discovery reports both task limits');
select t.is('ainigma_range_api', $$select private.range_release_history(t.ref('staff-session'),
  jsonb_build_object('release_id', t.ref('matrix-release')::jsonb->'release_id'))
  #>'{releases,0,tasks,1}' @> t.ref('task-limits')::jsonb$$, true,
  'the published history reports the selected task limits');
select extensions.is((select sandbox_limits from private.track_release_tasks
  where track_release_id = (t.ref('matrix-release')::jsonb->>'release_id')::uuid and task_key = 'other-answer'),
  t.ref('task-limits')::jsonb->'sandbox_limits', 'the approval pins the sandbox settings in core');
select t.remember('matrix', jsonb_build_object(
  'agent_id', k.agent_id, 'release_id', release->'release_id', 'request_id', gen_random_uuid(),
  'task_ids', jsonb_build_array(release#>'{tasks,1,task_id}', release#>'{tasks,0,task_id}'),
  'configurations', '[
    {"provider":"compatible-fixture","model":"Meta/Llama-3.1","harness":"fixture","effort":"high","tool_calling":"openai_chat","tools":["http","shell"],"show_time_remaining":false,"show_stage_count":true,"repetitions":2,"timeout_seconds":45},
    {"provider":"external","model":"model-2","harness":"other","repetitions":1,"timeout_seconds":120}
  ]'::jsonb)::text)
from private.range_keys k cross join (select t.ref('matrix-release')::jsonb as release) fixture
where k.key_id = t.id('owner-key-id');
select t.remember('matrix-standings', jsonb_build_object(
  'release_id', t.ref('matrix')::jsonb->'release_id')::text);

savepoint priced_trial;
select t.remember('priced-request', (t.ref('matrix')::jsonb || jsonb_build_object(
  'request_id', gen_random_uuid(), 'task_ids', jsonb_build_array(t.ref('matrix')::jsonb#>'{task_ids,0}'),
  'configurations', '[{"provider":"chatgpt","model":"priced","harness":"fixture","effort":"high","repetitions":1,"timeout_seconds":45}]'::jsonb,
  'rate_card', '{"revision":"first","sources":[{"provider":"chatgpt","tariff":"standard","models":[
    {"model":"priced","input":"2","cacheRead":"0.5","cacheWrite":"3","output":"10"},{"model":"other","input":"7"}]}]}'::jsonb))::text);
select t.remember('priced-plan', t.value('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('staff-session'), t.ref('priced-request')::jsonb)$$));
select t.is_json('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  jsonb_set(t.ref('priced-request')::jsonb, '{rate_card,revision}', '"replacement"'))$$,
  t.ref('priced-plan')::jsonb, 'a price catalog update does not change request identity');
select t.is_json('ainigma_range_api', $$select jsonb_build_array(trial->'status', trial#>'{pricing,card,revision}',
  trial#>'{pricing,coverage}', trial#>'{pricing,input_tokens}', trial#>'{pricing,output_tokens}')
  from (select private.range_evaluation_get(t.ref('staff-session'), t.ref('priced-plan')::jsonb)#>'{trials,0}' as trial) result$$,
  '["queued","first","incomplete",null,null]', 'a queued trial exposes pinned rates without inventing token counts');
select t.remember('priced-run', t.value('ainigma_range_api', $$select private.range_evaluation_claim(
  t.ref('owner-key'), jsonb_build_object('request_id',gen_random_uuid()))#>>'{trial,run_id}'$$));
select t.is_json('ainigma_range_api', $$select jsonb_build_array(report->'status', report#>'{pricing,card,revision}',
  report#>'{pricing,coverage}', report#>'{pricing,input_tokens}', report#>'{pricing,output_tokens}')
  from (select private.range_run(t.ref('staff-session'), jsonb_build_object('run_id',t.id('priced-run'))) report) result$$,
  '["running","first","incomplete",null,null]', 'a running trial retains its rates before the first sample');
savepoint two_creators;
select t.remember('peer-agent', t.value('ainigma_range_api', $$select private.range_agent(
  t.ref('emptyParticipant-session'), '{"name":"owner"}')$$));
select t.remember('peer-plan', t.value('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('emptyParticipant-session'), t.ref('priced-request')::jsonb || t.ref('peer-agent')::jsonb)$$));
select t.remember('peer-lease', t.value('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())->'lease'$$));
select t.is('ainigma_range_api', $$select private.range_evaluation_plan_owner(t.ref('peer-lease')::jsonb->>'agent_key',
  (t.ref('peer-lease')::jsonb#>>'{trial,run_id}')::uuid,'priced','high')$$,
  t.user_id('emptyParticipant'), 'a free slot takes the second operator’s plan with their own credentials');
select t.is('ainigma_range_api', $$select private.range_run(t.ref('staff-session'),
  jsonb_build_object('run_id',t.id('priced-run')))->>'status'$$, 'running',
  'filling the free slot does not interrupt the first operator');
select t.denied('ainigma_range_api', $$select private.range_evaluation_plan_owner(t.ref('peer-lease')::jsonb->>'agent_key',
  t.id('priced-run'),'priced','high')$$,'PT404','run_not_found','a second live runner cannot use the first operator’s credentials');
rollback to savepoint two_creators;
select t.is('ainigma_range_api', $$select private.range_evaluation_plan_owner(t.ref('owner-key'),
  t.id('priced-run'), 'priced', 'high')$$, t.user_id('staff'), 'runner credentials belong to the evaluation creator');
select t.denied('ainigma_range_api', format($$select private.range_evaluation_plan_owner(t.ref(%L),
  t.id('priced-run'), %L, %L)$$, key, model, effort), 'PT404', 'run_not_found',
  'credential lookup must match the key, model and effort')
from (values ('peer-key','priced','high'), ('owner-key','other','high'), ('owner-key','priced',null)) x(key,model,effort);
select t.act('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'), jsonb_build_object(
  'run_id',t.id('priced-run'), 'snapshot',jsonb_build_object('sequence',1,'captured_at',clock_timestamp(),
    'input_tokens',10,'output_tokens',5,'cache_read_tokens',2,'cache_write_tokens',1)))$$);
select t.is_json('ainigma_range_api', $$select jsonb_build_array(trial->'status', trial#>'{pricing,card,revision}',
  trial#>'{pricing,coverage}', trial#>'{pricing,input_tokens}', trial#>'{pricing,output_tokens}')
  from (select private.range_evaluation_get(t.ref('staff-session'), t.ref('priced-plan')::jsonb)#>'{trials,0}' as trial) result$$,
  '["running","first","incomplete",10,5]', 'the evaluation reports cumulative tokens before closure');
select t.act('ainigma_range_api', $$select private.range_close(t.ref('owner-key'), jsonb_build_object(
  'run_id',t.id('priced-run'),'request_id',gen_random_uuid(),'outcome','completed','reason','refuse_task',
  'snapshot',jsonb_build_object('sequence',2,'captured_at',clock_timestamp(),'input_tokens',22,
    'output_tokens',12,'cache_read_tokens',2,'cache_write_tokens',1,'reasoning_tokens',0)))$$);
select t.denied('ainigma_range_api', $$select private.range_evaluation_plan_owner(t.ref('owner-key'),
  t.id('priced-run'), 'priced', 'high')$$, 'PT404', 'run_not_found','a closed run cannot resolve credentials');
select t.remember('price', t.value('ainigma_range_api', $$select private.range_run(t.ref('emptyParticipant-session'),
  jsonb_build_object('run_id',t.id('priced-run')))->'pricing'$$));
select extensions.is(t.ref('price')::jsonb, '{"provider":"chatgpt","model":"priced","tariff":"standard",
  "coverage":"final_direct","input_tokens":22,"output_tokens":12,"cache_read_tokens":2,"cache_write_tokens":1,
  "reasoning_tokens":0,"card":{"revision":"first","sources":[{"provider":"chatgpt","tariff":"standard",
  "models":[{"model":"priced","input":"2","cacheRead":"0.5","cacheWrite":"3","output":"10"}]}]}}'::jsonb,
  'the shared run preserves original matched rates and final token counts');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_get(t.ref('emptyParticipant-session'),
  t.ref('priced-plan')::jsonb)#>'{trials,0,pricing}'$$, t.ref('price')::jsonb, 'the shared evaluation uses the same price evidence');
select t.is_json('ainigma_range_api', $$select private.range_standings(t.ref('staff-session'),
  t.ref('matrix-standings')::jsonb)#>'{runs,0,pricing}'$$, t.ref('price')::jsonb, 'the scoreboard uses the same price evidence');
select t.is_json('ainigma_range_api', $$select jsonb_build_array(entry->'configuration', entry->'reason')
  from (select private.range_standings(t.ref('emptyParticipant-session'),
    t.ref('matrix-standings')::jsonb)#>'{runs,0}' as entry) board$$,
  '[{"model":"priced","harness":"fixture","effort":"high"},"refuse_task"]',
  'a peer sees the selected thinking level and explicit refusal on the scoreboard');
select t.is('ainigma_range_api', $$select (report->>'agent_id' <> t.ref('matrix')::jsonb->>'agent_id'
  and report->>'agent_id' = board#>>'{runs,0,agent_id}' and (report->>'agent_private')::boolean
  and report->>'instance_id' is null)
  from (select private.range_run(t.ref('emptyParticipant-session'),jsonb_build_object('run_id',t.id('priced-run'))) report,
    private.range_standings(t.ref('emptyParticipant-session'),t.ref('matrix-standings')::jsonb) board) reports$$,
  true, 'peer benchmark grouping reveals no private agent or target ID');
select t.act('ainigma_range_api', $$select private.range_delete_run(t.ref('staff-session'),
  jsonb_build_object('run_id',t.id('priced-run')))$$);
select t.is_json('ainigma_range_api', $$select private.range_evaluation_get(t.ref('staff-session'),
  t.ref('priced-plan')::jsonb)#>'{trials,0,deleted}'$$, 'true', 'a deleted trial is distinct from never-started work');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_get(t.ref('staff-session'),
  t.ref('priced-plan')::jsonb)#>'{trials,0,pricing}'$$, 'null', 'deleted evidence does not look like a queued trial');
select t.is_json('ainigma_range_api', $$select private.range_standings(t.ref('emptyParticipant-session'),
  t.ref('matrix-standings')::jsonb)->'runs'$$, '[]', 'deleted results disappear from the shared scoreboard');
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())$$,
  '{"lease":null}', 'deletion never reschedules the trial');
rollback to savepoint priced_trial;

savepoint deepseek_pricing;
select t.is('ainigma_range_api', format($$select private.range_compatible_save(t.user_id('staff'),
  jsonb_build_object('profile', profile, 'name', 'DeepSeek', 'base_url', base_url, 'models', '["deepseek-flash"]'::jsonb),
  jsonb_build_object('base_url', base_url, 'api_key', null)::text, null)
  from (values (%L, %L)) as endpoint(profile, base_url)$$, profile, base_url),
  true, 'save DeepSeek pricing fixture ' || profile)
from (values ('official-deepseek', 'https://api.deepseek.com'),
  ('deepseek', 'https://api.deepseek.com.example.test')) as endpoint(profile, base_url);
select t.remember('deepseek-plan', t.value('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('staff-session'), t.ref('matrix')::jsonb || jsonb_build_object(
    'request_id', gen_random_uuid(), 'task_ids', jsonb_build_array(t.ref('matrix')::jsonb#>'{task_ids,0}'),
    'configurations', '[
      {"provider":"compatible-official-deepseek","model":"deepseek-flash","harness":"fixture","repetitions":1,"timeout_seconds":45},
      {"provider":"compatible-deepseek","model":"deepseek-flash","harness":"fixture","repetitions":1,"timeout_seconds":45}]'::jsonb,
    'rate_card', '{"revision":"deepseek-rates","providers":{"https://api.deepseek.com":"deepseek"},"sources":[
      {"provider":"deepseek","tariff":"base","models":[
        {"model":"deepseek-flash","input":"0.15","output":"0.6","cacheRead":"0.003","cacheWrite":"0.15"}]}]}'::jsonb))$$));
select t.is_json('ainigma_range_api', $$select private.range_evaluation_get(t.ref('staff-session'),
  t.ref('deepseek-plan')::jsonb)#>'{trials,1,pricing}'$$, 'null', 'a queued model without a matching endpoint stays unpriced');
select t.act('ainigma_range_api', $$select private.range_close(t.ref('owner-key'), jsonb_build_object(
  'run_id', private.range_evaluation_claim(t.ref('owner-key'),
    jsonb_build_object('request_id', gen_random_uuid()))#>'{trial,run_id}',
  'request_id', gen_random_uuid(), 'outcome', 'completed',
  'snapshot', jsonb_build_object('sequence', 1, 'captured_at', clock_timestamp(), 'input_tokens', 22)))$$)
from generate_series(1, 2);
select t.is_json('ainigma_range_api', $$select private.range_evaluation_get(t.ref('staff-session'),
  t.ref('deepseek-plan')::jsonb)#>'{trials,0,pricing,card}'$$,
  '{"revision":"deepseek-rates","sources":[{"provider":"deepseek","tariff":"base","models":[
    {"model":"deepseek-flash","input":"0.15","output":"0.6","cacheRead":"0.003","cacheWrite":"0.15"}]}]}'::jsonb,
  'the official DeepSeek endpoint freezes the model rates');
select t.is_json('ainigma_range_api', $$select jsonb_build_array(trial->'status', trial->'pricing')
  from (select private.range_evaluation_get(t.ref('staff-session'), t.ref('deepseek-plan')::jsonb)#>'{trials,1}' as trial) result$$,
  '["completed",null]', 'a lookalike endpoint using the same model remains unpriced');
rollback to savepoint deepseek_pricing;

select t.denied('ainigma_range_api', $$select * from private.range_evaluation_trials$$,
  '42501', null, 'the API cannot read the queue directly');
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('owner-key'), t.ref('matrix')::jsonb)$$, 'PT401', 'session_required', 'an agent cannot queue plans');
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('emptyParticipant-session'), t.ref('matrix')::jsonb)$$,
  'PT404', 'agent_not_found', 'a peer cannot queue a plan for another operator’s agent');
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
  '{"credential":"not-a-credential"}', '{"effort":null}', '{"tool_calling":"unknown"}',
  '{"tool_calling":null}', '{"tools":[]}', '{"tools":["http","http"]}',
  '{"tools":["browser"]}', '{"tools":"http"}', '{"tools":null}',
  '{"show_time_remaining":"false"}', '{"show_time_remaining":null}',
  '{"show_stage_count":1}', '{"show_stage_count":null}']) patch;
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  jsonb_set(t.ref('matrix')::jsonb, '{configurations}', (select jsonb_agg(
    (t.ref('matrix')::jsonb#>'{configurations,0}') || jsonb_build_object('model', i::text, 'repetitions', 20))
    from generate_series(1,3) i)))$$, 'PT400', 'invalid_evaluation', 'the product is bounded to 100 trials');

select t.denied('ainigma_range_api', $$select private.range_evaluation_replay(t.ref('staff-session'),
  t.ref('matrix')::jsonb)$$, 'PT404', 'evaluation_not_found', 'replay cannot create an unseen plan');

select t.denied('ainigma_range_api', format($$select private.range_evaluation_create(
  t.ref('staff-session'), t.ref('matrix')::jsonb || jsonb_build_object(%L, %L::jsonb))$$,
  field, value), 'PT400', 'invalid_evaluation', 'reject ' || field || ' = ' || value)
from unnest(array['max_parallel_challenges', 'max_parallel_repetitions']) field
cross join unnest(array['0','-1','1.5','"2"','null',
  ((private.range_evaluation_policy()->>'max_active_runs')::integer + 1)::text]) value;

-- A plan with repeated tasks must skip busy challenges, even across runner replicas.
savepoint parallel;
select t.remember('parallel-plan', t.value('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('staff-session'), t.ref('matrix')::jsonb || '{"max_parallel_challenges":2}')$$));
select t.is('ainigma_range_api', $$select bool_and(case when trial->>'task_key' = 'other-answer'
    then trial @> t.ref('task-limits')::jsonb else not (trial ?| array['runner_limits','sandbox_limits']) end)
  from jsonb_array_elements(private.range_evaluation_get(t.ref('staff-session'),
    t.ref('parallel-plan')::jsonb)->'trials') trial$$, true,
  'every queued trial gets only the settings on its own approved task');
select t.is('ainigma_range_api', $$select private.range_evaluation_get(t.ref('staff-session'),
  t.ref('parallel-plan')::jsonb)->>'max_parallel_challenges'$$, '2', 'the plan keeps its chosen limit');
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('staff-session'), t.ref('matrix')::jsonb)$$, 'PT409', 'request_conflict',
  'a creation retry cannot change parallelism');
select t.remember('parallel-a', t.value('ainigma_range_api',
  $$select private.range_runner_lease(t.lease_request())->'lease'$$));
select t.remember('parallel-b', t.value('ainigma_range_api',
  $$select private.range_runner_lease(t.lease_request())->'lease'$$));
select extensions.ok(t.ref('parallel-a')::jsonb#>'{trial,runner_limits}' = t.ref('task-limits')::jsonb->'runner_limits'
    and not (t.ref('parallel-a')::jsonb->'trial' ? 'sandbox_limits')
    and not (t.ref('parallel-b')::jsonb->'trial' ?| array['runner_limits','sandbox_limits']),
  'a leased runner inherits undeclared limits and never receives sandbox settings');
select extensions.ok(
  t.ref('parallel-a')::jsonb#>'{trial,task_id}' = t.ref('matrix')::jsonb#>'{task_ids,0}'
  and t.ref('parallel-b')::jsonb#>'{trial,task_id}' = t.ref('matrix')::jsonb#>'{task_ids,1}'
  and t.ref('parallel-a')::jsonb->>'agent_key' <> t.ref('parallel-b')::jsonb->>'agent_key',
  'two leases on one agent run distinct challenges with independent credentials');
select t.denied('ainigma_range_api', $$select private.range_run(t.ref('parallel-a')::jsonb->>'agent_key',
  jsonb_build_object('run_id', t.ref('parallel-b')::jsonb#>'{trial,run_id}'))$$,
  'PT404', 'run_not_found', 'a runner cannot read the other trial');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  jsonb_build_object('request_id', gen_random_uuid()))$$, '{"trial":null}',
  'the standalone agent respects the same plan limit as the service');
select t.remember('sibling', t.value('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('staff-session'), t.ref('matrix')::jsonb || jsonb_build_object('request_id', gen_random_uuid()))$$));
select t.remember('sibling-run', t.value('ainigma_range_api', $$select private.range_evaluation_claim(
  t.ref('owner-key'), jsonb_build_object('request_id', gen_random_uuid()))#>>'{trial,run_id}'$$));
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())$$,
  '{"lease":null}', 'another evaluation runs concurrently but is itself sequential by default');
savepoint shared_capacity;
select t.act('ainigma_range_api', $$select private.range_start(t.ref('owner-key'),
  jsonb_build_object('request_id',gen_random_uuid(),'release_id', t.ref('matrix')::jsonb->'release_id',
    'task_id', t.ref('matrix')::jsonb#>'{task_ids,0}'))$$)
from generate_series(1, (private.range_evaluation_policy()->>'max_active_runs')::integer - 3);
select t.act('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('staff-session'), t.ref('matrix')::jsonb || jsonb_build_object('request_id', gen_random_uuid()))$$);
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())$$,
  '{"lease":null}', 'an ordinary run consumes the last slot across all plans and runner hosts');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  jsonb_build_object('request_id', gen_random_uuid()))$$, '{"trial":null}',
  'standalone claims share the agent capacity limit');
rollback to savepoint shared_capacity;
select t.act('ainigma_range_api', $$select private.range_evaluation_cancel(t.ref('staff-session'),
  t.ref('parallel-plan')::jsonb)$$);
select extensions.is((select count(*) from private.range_runs r join private.range_evaluation_trials t using (run_id)
  where t.evaluation_id = (t.ref('parallel-plan')::jsonb->>'evaluation_id')::uuid and r.status = 'cancelled'),
  2::bigint, 'cancellation closes every live trial in the plan');
select extensions.is((select status::text from private.range_runs where run_id = t.id('sibling-run')),
  'running', 'cancelling a plan leaves the sibling evaluation running');
select t.is_json('ainigma_range_api', $$select private.range_runner_heartbeat(jsonb_build_object(
  'lease_id', t.ref('parallel-a')::jsonb->'lease_id'))$$,
  '{"valid":false,"expires_at":null}', 'cancelled trials cannot renew their lease');
rollback to savepoint parallel;

savepoint mixed_parallelism;
select t.remember('mixed-request', (t.ref('matrix')::jsonb || jsonb_build_object(
  'max_parallel_challenges', cap, 'max_parallel_repetitions', cap))::text)
from (select private.range_evaluation_policy()->'max_active_runs' as cap) policy;
select t.remember('mixed-plan', t.value('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('staff-session'), t.ref('mixed-request')::jsonb)$$));
select t.is_json('ainigma_range_api', $$select jsonb_build_array(plan->'max_parallel_challenges',
  plan->'max_parallel_repetitions') from (select private.range_evaluation_get(
    t.ref('staff-session'), t.ref('mixed-plan')::jsonb) as plan) result$$,
  jsonb_build_array(cap, cap), 'both limits accept and retain the policy maximum')
from (select private.range_evaluation_policy()->'max_active_runs' as cap) policy;
select t.is_json('ainigma_range_api', $$select private.range_evaluation_replay(t.ref('staff-session'),
  t.ref('mixed-request')::jsonb)$$, t.ref('mixed-plan')::jsonb, 'replay keeps the chosen limits');
select t.denied('ainigma_range_api', $$select private.range_evaluation_replay(t.ref('staff-session'),
  t.ref('mixed-request')::jsonb - 'max_parallel_repetitions')$$, 'PT409', 'request_conflict',
  'replay rejects changing the repetition limit');
select t.is('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())#>>'{lease,trial,task_id}'$$,
  t.ref('matrix')::jsonb#>>'{task_ids,0}', 'the first lease starts the first challenge');
select t.is('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  jsonb_build_object('request_id', gen_random_uuid()))#>>'{trial,task_id}'$$,
  t.ref('matrix')::jsonb#>>'{task_ids,1}', 'a distinct challenge starts ahead of a repeat');
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())#>'{lease,trial,configuration}'$$,
  t.ref('matrix')::jsonb#>'{configurations,0}', 'a repetition of a running configuration can overlap');
savepoint ordinary_slot;
select t.act('ainigma_range_api', $$select private.range_start(t.ref('owner-key'),
  jsonb_build_object('request_id',gen_random_uuid(),'release_id', t.ref('matrix')::jsonb->'release_id',
    'task_id', t.ref('matrix')::jsonb#>'{task_ids,0}'))$$)
from generate_series(1, (private.range_evaluation_policy()->>'max_active_runs')::integer - 3);
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())$$,
  '{"lease":null}', 'repetitions share the agent slots used by distinct challenges and ordinary runs');
rollback to savepoint ordinary_slot;
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())#>'{lease,trial,configuration}'$$,
  t.ref('matrix')::jsonb#>'{configurations,0}', 'a repeat can use an available agent slot');
rollback to savepoint mixed_parallelism;

savepoint repetition_limit;
select t.act('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  jsonb_set(t.ref('matrix')::jsonb, '{configurations,0,repetitions}', '3') || jsonb_build_object(
    'task_ids', jsonb_build_array(t.ref('matrix')::jsonb#>'{task_ids,0}'), 'max_parallel_repetitions', 2))$$);
select t.remember('repeat-' || i, t.value('ainigma_range_api', $$select private.range_evaluation_claim(
  t.ref('owner-key'), jsonb_build_object('request_id', gen_random_uuid()))#>>'{trial,run_id}'$$))
from generate_series(1, 2) i;
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())$$,
  '{"lease":null}', 'a third repetition waits when the repetition limit is two');
select t.act('ainigma_range_api', $$select private.range_close(t.ref('owner-key'),
  jsonb_build_object('run_id', t.id('repeat-1'), 'request_id', gen_random_uuid(), 'outcome', 'cancelled'))$$);
select t.remember('repeat-3', t.value('ainigma_range_api', $$select private.range_evaluation_claim(
  t.ref('owner-key'), jsonb_build_object('request_id', gen_random_uuid()))->'trial'$$));
select extensions.is(t.ref('repeat-3')::jsonb->'configuration', (t.ref('matrix')::jsonb#>'{configurations,0}')
  || '{"repetitions":3}'::jsonb, 'closing one repetition starts another while its sibling is still live');
select t.act('ainigma_range_api', $$select private.range_close(t.ref('owner-key'),
  jsonb_build_object('run_id', t.id('repeat-2'), 'request_id', gen_random_uuid(), 'outcome', 'cancelled'))$$);
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())$$,
  '{"lease":null}', 'a different configuration of the challenge waits for the last live repetition');
select t.act('ainigma_range_api', $$select private.range_close(t.ref('owner-key'), jsonb_build_object(
  'run_id', t.ref('repeat-3')::jsonb->'run_id', 'request_id', gen_random_uuid(), 'outcome', 'cancelled'))$$);
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())#>'{lease,trial,configuration}'$$,
  t.ref('matrix')::jsonb#>'{configurations,1}', 'the next configuration starts once the challenge is idle');
rollback to savepoint repetition_limit;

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
-- No fixed window of unavailable work may hide a runnable plan.
select t.act('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  t.ref('matrix')::jsonb || jsonb_build_object('request_id', gen_random_uuid(), 'release_id', t.id('release'),
    'task_ids', jsonb_build_array(t.ref('published')::jsonb->'task_id')))$$)
from generate_series(1, 8);
select t.act('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  t.ref('matrix')::jsonb)$$);
select t.is('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  jsonb_build_object('request_id',gen_random_uuid()))#>>'{trial,release_id}'$$,
  t.ref('matrix')::jsonb->>'release_id', 'claims look past multiple unavailable plans');
select t.is('ainigma_range_api', $$select private.range_evaluation_get(t.ref('staff-session'),
  t.ref('old-plan')::jsonb)->>'status'$$, 'queued', 'skipped work stays queued without consuming any deadline');
rollback to savepoint stale_release;

select t.remember('plan-id', t.value('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('staff-session'), t.ref('matrix')::jsonb)$$));
\ir agent_runners.sql
select t.is_json('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  t.ref('matrix')::jsonb)$$, t.ref('plan-id')::jsonb, 'an identical queue retry returns the original plan');
select t.denied('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  jsonb_set(t.ref('matrix')::jsonb, '{configurations,1,timeout_seconds}', '1'))$$,
  'PT409', 'request_conflict', 'a queue retry cannot change a timeout');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_create(t.ref('staff-session'),
  t.ref('matrix')::jsonb || '{"max_parallel_challenges":1,"max_parallel_repetitions":1}')$$, t.ref('plan-id')::jsonb,
  'explicit defaults replay a request with omitted limits');
select t.denied('ainigma_range_api', $$select private.range_evaluation_replay(t.ref('staff-session'),
  t.ref('matrix')::jsonb || '{"max_parallel_repetitions":1.0}')$$, 'PT409', 'request_conflict',
  'only a valid integer default is equivalent to an omitted limit');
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
select t.is('ainigma_range_api', $$select private.range_evaluation_list(
  t.ref('emptyParticipant-session'), '{}')#>>'{evaluations,0,operator_id}'$$, t.user_id('staff')::text,
  'same-track history attributes plans to the creator');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_list(t.ref('emptyParticipant-session'),
  jsonb_build_object('operator_id',t.user_id('emptyParticipant')))->'evaluations'$$, '[]'::jsonb,'Mine filters before pagination');
select t.denied('ainigma_range_api', $$select private.range_evaluation_list(t.ref('emptyParticipant-session'),
  jsonb_build_object('after', t.ref('plan-id')::jsonb->'evaluation_id','operator_id',t.user_id('emptyParticipant')))$$,
  'PT404','evaluation_not_found','a cursor is scoped to its operator filter');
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
select t.is('ainigma_range_api', $$select private.range_evaluation_get(t.ref('emptyParticipant-session'),
  t.ref('plan-id')::jsonb)#>>'{configurations,0,provider}'$$, 'private', 'private connection aliases stay hidden');
select t.denied('ainigma_range_api', $$select private.range_evaluation_delete(t.ref('emptyParticipant-session'),
  t.ref('plan-id')::jsonb)$$, 'PT404','evaluation_not_found','a peer cannot delete a plan');
select t.denied('ainigma_range_api', $$select private.range_evaluation_cancel(
  t.ref('emptyParticipant-session'), t.ref('plan-id')::jsonb)$$,
  'PT404', 'evaluation_not_found', 'other operators cannot cancel a plan by ID');
select extensions.ok((select plan->>'status' = 'queued' and jsonb_array_length(plan->'trials') = 6
  and plan @> '{"max_parallel_challenges":1,"max_parallel_repetitions":1}'::jsonb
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
select extensions.is(t.ref('claimed')::jsonb#>'{trial,runner_limits}', t.ref('task-limits')::jsonb->'runner_limits',
  'a standalone claim receives the runner limits pinned to this release');
select extensions.ok((select deadline_at - started_at = interval '45 seconds'
  and task_id = (t.ref('matrix')::jsonb#>>'{task_ids,0}')::uuid
  and t.ref('claimed')::jsonb#>'{trial,configuration}' = t.ref('matrix')::jsonb#>'{configurations,0}'
  from private.range_runs where run_id = t.id('trial-run')), 'claim binds exactly one task, configuration and deadline');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  t.ref('claim')::jsonb)$$, t.ref('claimed')::jsonb, 'a lost claim response is recoverable without a second run');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('owner-key'),
  jsonb_build_object('request_id',gen_random_uuid()))$$, '{"trial":null}', 'a plan defaults to one live trial');
select t.remember('inference', jsonb_build_object('run_id',t.id('trial-run'))::text);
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
select t.denied('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('other-key'),
  t.ref('inference')::jsonb)$$, 'PT404', 'run_not_found', 'another key for the same agent cannot spend the inference grant');
savepoint ordinary;
select t.remember('ordinary', t.value('ainigma_range_api', $$select private.range_start(t.ref('owner-key'),
  jsonb_build_object('request_id',gen_random_uuid(),'release_id', t.ref('matrix')::jsonb->'release_id',
    'task_id', t.ref('matrix')::jsonb#>'{task_ids,0}'))->>'run_id'$$));
select t.is('ainigma_range_api', $$select private.range_run(t.ref('other-key'),
  jsonb_build_object('run_id',t.id('ordinary')))->>'status'$$, 'running',
  'ordinary runs remain available to another active key for the same agent');
select t.is_json('ainigma_range_api', $$select value->'configuration'
  from jsonb_array_elements(private.range_standings(t.ref('staff-session'),
    t.ref('matrix-standings')::jsonb)->'provisional')
  where value->>'run_id' = t.ref('trial-run')$$,
  '{"model":"Meta/Llama-3.1","harness":"fixture","effort":"high"}',
  'a provisional trial exposes only its bound model, harness and thinking level');
select t.is('ainigma_range_api', $$select value ? 'configuration'
  from jsonb_array_elements(private.range_standings(t.ref('staff-session'),
    t.ref('matrix-standings')::jsonb)->'provisional')
  where value->>'run_id' = t.ref('ordinary')$$, false,
  'an ordinary run of the same agent and task has no evaluation configuration');
rollback to savepoint ordinary;
select t.denied('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('peer-key'),
  t.ref('inference')::jsonb)$$, 'PT404', 'run_not_found', 'a different agent cannot spend the inference grant');
select t.denied('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('owner-key'),
  t.ref('inference')::jsonb || jsonb_build_object('owner_id',t.user_id('owner')))$$,
  'PT400', 'invalid_run', 'the API cannot supply an inferred owner');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('owner-key'),
  t.ref('inference')::jsonb)$$, t.ref('claimed')::jsonb || jsonb_build_object('owner_id', t.user_id('staff')), 'the host receives the bound inference configuration');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('owner-key'),
  t.ref('inference')::jsonb)$$, t.ref('claimed')::jsonb || jsonb_build_object('owner_id', t.user_id('staff')), 'a live trial may repeat backend-mediated inference')
from generate_series(2,130) request;
select extensions.is((select inference_requests from private.range_evaluation_trials
  where run_id = t.id('trial-run')), 130, 'a live trial has no fixed inference request cap');
select t.row_count('private.range_audit', jsonb_build_object('action', 'evaluation_inference',
  'actor_id', t.id('owner-key-id'), 'resource_id', t.id('trial-run')), 130,
  'each reserved inference leaves one audit event without a fixed cap');
select t.denied('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('owner-key'),
  jsonb_build_object('run_id', gen_random_uuid()))$$,
  'PT404', 'run_not_found', 'an unknown run cannot reserve an inference');
select t.remember('finish-trial', jsonb_build_object(
  'run_id', t.id('trial-run'), 'request_id', gen_random_uuid(), 'outcome', 'completed',
  'snapshot', jsonb_build_object('sequence', 1, 'captured_at', clock_timestamp(), 'input_tokens', 22))::text);
select t.act('ainigma_range_api', $$select private.range_close(t.ref('owner-key'), t.ref('finish-trial')::jsonb)$$);
select t.denied('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('owner-key'),
  t.ref('inference')::jsonb)$$, 'PT404', 'run_not_found', 'a closed trial cannot reserve another inference');
select extensions.is((select inference_requests from private.range_evaluation_trials
  where run_id = t.id('trial-run')), 130, 'a closed trial leaves its request counter unchanged');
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
select t.remember('repeat-cancel', jsonb_build_object('run_id', t.id('repeated-run'),
  'request_id', gen_random_uuid(), 'outcome', 'cancelled', 'reason', 'Target failed')::text);
select t.is_json('ainigma_range_api', $$select private.range_close(t.ref('owner-key'), t.ref('repeat-cancel')::jsonb)$$,
  '{"status":"cancelled"}', 'a runner cancellation reason is accepted');
select t.is('ainigma_range_api', $$select private.range_run(t.ref('owner-key'),
  jsonb_build_object('run_id', t.id('repeated-run')))->>'reason'$$, 'Target failed',
  'the close reason is returned for the trial and run');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_cancel(
  t.ref('staff-session'), t.ref('plan-id')::jsonb)$$, t.ref('plan-id')::jsonb, 'cancel the plan');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_cancel(
  t.ref('staff-session'), t.ref('plan-id')::jsonb)$$, t.ref('plan-id')::jsonb, 'plan cancellation is idempotent');
select extensions.ok((select plan->>'status' = 'cancelled'
  and plan#>>'{trials,0,status}' = 'completed' and plan#>>'{trials,0,run_id}' = t.ref('trial-run')
  and plan#>'{trials,0,points}' = report->'points' and plan#>'{trials,0,elapsed_ms}' = report->'elapsed_ms'
  and plan#>>'{trials,1,status}' = 'cancelled' and plan#>>'{trials,1,run_id}' = t.ref('repeated-run')
  and plan#>>'{trials,1,reason}' = 'Target failed'
  and plan#>'{trials,2}' @> '{"status":"cancelled","run_id":null,"points":null,"elapsed_ms":null}'::jsonb
  and plan#>>'{trials,2,reason}' = 'Evaluation cancelled'
  from (select private.range_evaluation_get(t.ref('staff-session'), t.ref('plan-id')::jsonb) as plan,
    private.range_run(t.ref('owner-key'), jsonb_build_object('run_id',t.id('trial-run'))) as report) result),
  'cancellation preserves prior evidence, closes live work and prevents unstarted trials');
select t.denied('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('owner-key'),
  jsonb_build_object('run_id', t.id('repeated-run')))$$,
  'PT404', 'run_not_found', 'a cancelled plan cannot reserve another inference');
select extensions.ok((select inference_requests = 0 and inference_requested_at is null
    from private.range_evaluation_trials where run_id = t.id('repeated-run')),
  'a rejected inference on cancelled work consumes no grant');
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
select t.denied('ainigma_range_api', $$select private.range_evaluation_inference(t.ref('owner-key'),
  jsonb_build_object('run_id', t.ref('timed-trial')::jsonb->'run_id'))$$,
  'PT404', 'run_not_found', 'a different provider cannot use the compatible inference grant');
select extensions.ok((select inference_requests = 0 and inference_requested_at is null
    from private.range_evaluation_trials where run_id = (t.ref('timed-trial')::jsonb->>'run_id')::uuid),
  'a rejected provider leaves the trial inference counter untouched');
select pg_sleep_until((t.ref('timed-trial')::jsonb->>'deadline_at')::timestamptz);
select extensions.ok((select plan->>'status' = 'completed' and plan#>'{trials,0}'
    @> '{"status":"expired","points":0,"elapsed_ms":1000}'::jsonb
  from (select private.range_evaluation_get(t.ref('staff-session'), t.ref('timed-plan')::jsonb) as plan) result),
  'an expired unsolved trial has a zero award and exact bounded elapsed time');
select t.is_json('ainigma_range_api', $$select value->'configuration'
  from jsonb_array_elements(private.range_standings(t.ref('staff-session'),
    t.ref('matrix-standings')::jsonb)->'runs')
  where value->>'run_id' = t.ref('trial-run')$$,
  '{"model":"Meta/Llama-3.1","harness":"fixture","effort":"high"}',
  'a ranked trial retains its bound model, harness and thinking level');
select t.is_json('ainigma_range_api', $$select value->'configuration'
  from jsonb_array_elements(private.range_standings(t.ref('staff-session'),
    t.ref('matrix-standings')::jsonb)->'runs')
  where value->>'run_id' = t.ref('timed-trial')::jsonb->>'run_id'$$,
  '{"model":"model-2","harness":"other"}',
  'a trial with provider defaults has no invented thinking level');
select t.is_json('ainigma_range_api', $$select value->'configuration'
  from jsonb_array_elements(private.range_standings(t.ref('staff-session'),
    t.ref('matrix-standings')::jsonb)->'cancelled')
  where value->>'run_id' = t.ref('repeated-run')$$,
  '{"model":"Meta/Llama-3.1","harness":"fixture","effort":"high"}',
  'cancelled trials retain their configuration');
select t.is_json('ainigma_range_api', $$select value->'reason'
  from jsonb_array_elements(private.range_standings(t.ref('emptyParticipant-session'),
    t.ref('matrix-standings')::jsonb)->'cancelled')
  where value->>'run_id' = t.ref('repeated-run')$$,
  'null', 'the scoreboard keeps cancellation diagnostics private');
select t.act('ainigma_range_api', $$select private.range_evaluation_cancel(
  t.ref('staff-session'), t.ref('timed-plan')::jsonb)$$);
select t.is('ainigma_range_api', $$select private.range_evaluation_list(
  t.ref('staff-session'), '{}')#>>'{evaluations,0,status}'$$, 'completed',
  'late cancellation cannot replace a finished evaluation');

-- Deleting an evaluation removes its run-scoped records and diagnostic traces.
select t.remember('delete-plan', t.value('ainigma_range_api',
  $$select private.range_evaluation_create(t.ref('staff-session'), t.ref('matrix')::jsonb || jsonb_build_object(
    'request_id', gen_random_uuid(), 'task_ids', jsonb_build_array(t.ref('matrix')::jsonb#>'{task_ids,0}'),
    'configurations', jsonb_build_array((t.ref('matrix')::jsonb#>'{configurations,0}') || '{"repetitions":1}')))$$));
select t.remember('delete-trial', t.value('ainigma_range_api',
  $$select private.range_evaluation_claim(t.ref('owner-key'), jsonb_build_object('request_id', gen_random_uuid()))->'trial'$$));
savepoint shared_standings;
select private.add_offering_membership((t.ref('matrix-release')::jsonb->>'offering_id')::uuid,
  t.profile('emptyParticipant'), 'staff', t.profile('staff'), 'test shared standings access');
select t.is_json('ainigma_range_api', $$select jsonb_build_array(
    jsonb_array_length(board->'runs'), jsonb_array_length(board->'provisional'),
    jsonb_array_length(board->'cancelled'), jsonb_path_exists(board, '$.**.configuration'))
  from (select private.range_standings(t.ref('emptyParticipant-session'),
    t.ref('matrix-standings')::jsonb) as board) standings$$,
  '[2,1,1,true]', 'shared standings disclose trial model and harness across operators');
rollback to savepoint shared_standings;
select t.is_json('ainigma_range_api', $$select private.range_record_stream(t.ref('owner-key'),
  jsonb_build_object('run_id', t.ref('delete-trial')::jsonb->'run_id', 'events', jsonb_build_array(
    jsonb_build_object('schema_version', 1, 'sequence', 1, 'captured_at', '2026-01-01T00:00:00Z',
      'session_id', 'session-1', 'kind', 'system_message', 'text', 'delete this trace'))))$$,
  '{"accepted":1,"sequence":1}', 'deletion setup records a diagnostic stream event');
select t.is_json('ainigma_range_api', $$select private.range_record_activity(t.ref('owner-key'),
  jsonb_build_object('run_id', t.ref('delete-trial')::jsonb->'run_id', 'events', jsonb_build_array(
    jsonb_build_object('schema_version', 1, 'sequence', 1, 'captured_at', '2026-01-01T00:00:00Z',
      'session_id', 'session-1', 'event_id', 'delete-activity-1', 'kind', 'tool',
      'phase', 'start', 'attempt_id', 't1', 'tool_code', 'http'))))$$,
  '{"accepted":1,"sequence":1}', 'deletion setup records an activity event');
select t.denied('ainigma_range_api', $$select private.range_evaluation_delete(
  t.ref('staff-session'), t.ref('delete-plan')::jsonb)$$,
  'PT409', 'evaluation_active', 'a live evaluation must finish or be cancelled before deletion');
select t.act('ainigma_range_api', $$select private.range_close(t.ref('owner-key'),
  jsonb_build_object('run_id', t.ref('delete-trial')::jsonb->'run_id', 'request_id', gen_random_uuid(),
    'outcome', 'completed', 'snapshot', jsonb_build_object('sequence', 1,
      'captured_at', clock_timestamp(), 'input_tokens', 22)))$$);
select t.is_json('ainigma_range_api', $$select private.range_evaluation_delete(
  t.ref('staff-session'), t.ref('delete-plan')::jsonb)$$, t.ref('delete-plan')::jsonb,
  'an operator can delete a finished evaluation');
select extensions.ok((
  select not exists (select from private.range_evaluations
      where evaluation_id = (t.ref('delete-plan')::jsonb->>'evaluation_id')::uuid)
    and not exists (select from private.range_evaluation_trials
      where evaluation_id = (t.ref('delete-plan')::jsonb->>'evaluation_id')::uuid)
    and not exists (select from private.range_runs
      where run_id = (t.ref('delete-trial')::jsonb->>'run_id')::uuid)
    and not exists (select from private.range_snapshots
      where run_id = (t.ref('delete-trial')::jsonb->>'run_id')::uuid)
    and not exists (select from private.range_requests
      where run_id = (t.ref('delete-trial')::jsonb->>'run_id')::uuid)
    and not exists (select from private.range_stream_events
      where run_id = (t.ref('delete-trial')::jsonb->>'run_id')::uuid)
    and not exists (select from private.range_activity_events
      where run_id = (t.ref('delete-trial')::jsonb->>'run_id')::uuid)),
  'deletion removes the evaluation, trials, run evidence and all recorded telemetry');
select t.denied('ainigma_range_api', $$select private.range_evaluation_get(
  t.ref('staff-session'), t.ref('delete-plan')::jsonb)$$,
  'PT404', 'evaluation_not_found', 'a deleted evaluation is no longer readable');
rollback to savepoint evaluation_plans;
