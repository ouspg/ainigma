-- Use the queued plan and the already issued key from the lifecycle fixture.
savepoint agent_runners;
select t.remember('runner', jsonb_build_object(
  'configuration', t.ref('matrix')::jsonb#>'{configurations,0}',
  'max_parallel_challenges', 2, 'max_parallel_repetitions', 1)::text);
select t.remember('runner-agent', jsonb_build_object('agent_id', t.ref('matrix')::jsonb->'agent_id')::text);
select t.remember('save-runner', (t.ref('runner-agent')::jsonb
  || jsonb_build_object('runner', t.ref('runner')::jsonb))::text);
select t.remember('legacy-agent', (t.ref('runner-agent')::jsonb || '{"name":"owner","enabled":true}')::text);

select t.denied('ainigma_range_api', $$select * from private.range_agent_runners$$,
  '42501', null, 'the API has no direct access to private runner settings');
select t.denied('ainigma_range_api', $$select private.range_save_agent_runner(t.ref('owner-key'),
  t.ref('save-runner')::jsonb)$$, 'PT401', 'session_required', 'an agent key cannot save settings');
select t.denied('ainigma_range_api', $$select private.range_save_agent_runner(t.ref('owner-session'),
  t.ref('save-runner')::jsonb)$$, 'PT404', 'agent_not_found', 'an operator cannot edit another track');
select t.denied('ainigma_range_api', $$select private.range_save_agent_runner(t.ref('staff-session'),
  t.ref('save-runner')::jsonb || jsonb_build_object('expected_revision', gen_random_uuid()))$$,
  'PT409', 'runner_revision_conflict', 'an edit cannot recreate missing settings');
select t.is_json('ainigma_range_api', $$select private.range_agent_detail(t.ref('staff-session'),
  t.ref('runner-agent')::jsonb)->'agent'$$, t.ref('legacy-agent')::jsonb,
  'legacy agents retain their identity without fabricated settings');

select t.denied('ainigma_range_api', format($$select private.range_save_agent_runner(t.ref('staff-session'),
  jsonb_set(t.ref('save-runner')::jsonb, '{runner}', t.ref('runner')::jsonb || %L::jsonb))$$, patch),
  'PT400', 'invalid_agent_runner', 'reject invalid runner settings ' || patch)
from unnest(array['{"configuration":null}', '{"release_id":"test"}', '{"task_ids":[]}',
  '{"max_parallel_challenges":0}', '{"max_parallel_repetitions":5}', '{"max_parallel_repetitions":1.5}']) patch;
select t.denied('ainigma_range_api', format($$select private.range_save_agent_runner(t.ref('staff-session'),
  jsonb_set(t.ref('save-runner')::jsonb, '{runner,configuration}',
    (t.ref('runner')::jsonb->'configuration') || %L::jsonb))$$, patch),
  'PT400', 'invalid_agent_runner', 'reject invalid saved configuration ' || patch)
from unnest(array['{"timeout_seconds":3601}', '{"repetitions":21}', '{"iteration_limit":1000001}',
  '{"credential":"secret"}', '{"tools":["shell","shell"]}', '{"tools":[["http"]]}']) patch;
select t.denied('ainigma_range_api', $$select private.range_agent(t.ref('staff-session'),
  '{"name":"New agent","runner":{}}')$$, 'PT400', 'invalid_agent_runner',
  'registration rejects invalid runner settings atomically');
select t.row_count('private.range_agents', '{"name":"New agent"}', 0,
  'failed registration does not reserve the agent name');
select t.remember('new-agent', t.value('ainigma_range_api', $$select private.range_agent(t.ref('staff-session'),
  jsonb_build_object('name', 'New agent', 'runner', t.ref('runner')::jsonb))$$));
select t.is_json('ainigma_range_api', $$select private.range_agent_detail(t.ref('staff-session'),
  t.ref('new-agent')::jsonb)#>'{agent,runner}'$$, t.ref('runner')::jsonb,
  'registration commits the agent and runner together');

select t.remember('saved', t.value('ainigma_range_api', $$select private.range_save_agent_runner(
  t.ref('staff-session'), t.ref('save-runner')::jsonb)$$));
select t.is_json('ainigma_range_api', $$select private.range_save_agent_runner(
  t.ref('staff-session'), t.ref('save-runner')::jsonb)$$, t.ref('saved')::jsonb,
  'a retried first save returns the original revision');
select t.is_json('ainigma_range_api', $$select item from jsonb_array_elements(
  private.range_list_agents(t.ref('staff-session'), '{}')->'agents') item where item->>'name' = 'owner'$$,
  t.ref('saved')::jsonb, 'the directory returns the same saved settings and revision');
select t.is_json('ainigma_range_api', $$select item from jsonb_array_elements(
  private.range_list_agents(t.ref('emptyParticipant-session'), '{}')->'agents') item where item->>'name' = 'owner'$$,
  t.ref('legacy-agent')::jsonb, 'another operator sees only the shared identity in the directory');
select t.is_json('ainigma_range_api', $$select private.range_agent_detail(t.ref('emptyParticipant-session'),
  t.ref('runner-agent')::jsonb)->'agent'$$, t.ref('legacy-agent')::jsonb,
  'the detail endpoint hides another operator’s settings and revision');
select t.act('ainigma_range_api', $$select private.range_save_agent_runner(t.ref('emptyParticipant-session'),
  t.ref('save-runner')::jsonb)$$);

select t.remember('edit-runner', (jsonb_set(t.ref('save-runner')::jsonb, '{runner,configuration,timeout_seconds}', '90')
  || jsonb_build_object('expected_revision', t.ref('saved')::jsonb->'runner_revision'))::text);
select t.denied('ainigma_range_api', $$select private.range_save_agent_runner(t.ref('staff-session'),
  t.ref('edit-runner')::jsonb - 'expected_revision')$$, 'PT409', 'runner_revision_conflict',
  'a first save cannot overwrite an existing runner');
select t.remember('edited', t.value('ainigma_range_api', $$select private.range_save_agent_runner(
  t.ref('staff-session'), t.ref('edit-runner')::jsonb)$$));
select extensions.ok(t.ref('edited')::jsonb->>'runner_revision' <> t.ref('saved')::jsonb->>'runner_revision'
  and t.ref('edited')::jsonb->'runner' = t.ref('edit-runner')::jsonb->'runner',
  'editing the runner changes its settings and revision together');
select t.is_json('ainigma_range_api', $$select private.range_save_agent_runner(
  t.ref('staff-session'), t.ref('edit-runner')::jsonb)$$, t.ref('edited')::jsonb,
  'a lost edit response can be recovered with the previous revision');
select t.denied('ainigma_range_api', $$select private.range_save_agent_runner(t.ref('staff-session'),
  jsonb_set(t.ref('edit-runner')::jsonb, '{runner,max_parallel_challenges}', '1'))$$,
  'PT409', 'runner_revision_conflict', 'a stale tab cannot overwrite a newer edit');
select t.row_count('private.range_audit', jsonb_build_object('action', 'save_agent_runner',
  'actor_id', t.user_id('staff'), 'resource_id', t.ref('matrix')::jsonb->'agent_id'), 2,
  'only effective writes are audited');
select t.is_json('ainigma_range_api', $$select private.range_agent_detail(t.ref('emptyParticipant-session'),
  t.ref('runner-agent')::jsonb)#>'{agent,runner}'$$, t.ref('runner')::jsonb,
  'editing a runner preserves other operators’ settings');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_get(t.ref('staff-session'),
  t.ref('plan-id')::jsonb)->'configurations'$$, t.ref('matrix')::jsonb->'configurations',
  'a queued plan retains the configurations it was given');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_list(t.ref('staff-session'),
  '{}')#>'{evaluations,0,configurations}'$$,
  '[{"model":"Meta/Llama-3.1","harness":"fixture"},{"model":"model-2","harness":"other"}]',
  'history lists only the frozen model and harness labels, in plan order');
select t.is('ainigma_range_api', $$select private.range_agent_detail(t.ref('staff-session'),
  t.ref('runner-agent')::jsonb)#>>'{keys,0,key_id}'$$, t.ref('owner-key-id'),
  'saving a runner preserves the existing agent key');
select t.act('ainigma_range_api', $$select private.range_disable_agent(
  t.ref('staff-session'), t.ref('runner-agent')::jsonb)$$);
select t.denied('ainigma_range_api', $$select private.range_save_agent_runner(t.ref('staff-session'),
  t.ref('edit-runner')::jsonb)$$, 'PT409', 'agent_disabled', 'a disabled agent rejects even identical saves');
rollback to savepoint agent_runners;
