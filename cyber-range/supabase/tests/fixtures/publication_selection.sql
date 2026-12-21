-- Publish only the two tasks without service from a mixed inventory.
savepoint publication_selection;
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('replacement-process'))$$);
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('replacement-process'))$$);
select t.remember('selection-inventory', jsonb_set(inventory, '{tasks}',
  (inventory->'tasks') || jsonb_build_array(
    task || jsonb_build_object('key', 'zulu-answer', 'digest', repeat('e', 64)),
    task || jsonb_build_object('key', 'alpha-answer', 'digest', repeat('f', 64))))::text)
from (select t.ref('inventory')::jsonb as inventory,
  (t.ref('inventory')::jsonb#>'{tasks,0}') - 'alias' - 'service' as task) fixture;
select t.remember('selection-manifest', t.value('ainigma_artifact_builder',
  $$select private.register_range_inventory(t.id('replacement-process'), t.ref('selection-inventory')::jsonb)$$));
select t.remember('selection-body', jsonb_build_object('manifest_digest', t.ref('selection-manifest'),
  'task_keys', '["zulu-answer","alpha-answer"]'::jsonb)::text);
select t.only($$select private.range_publish_selection(t.ref('staff-session'), t.ref('selection-body')::jsonb)$$,
  array['ainigma_range_api'], 'only the API login can submit an operator selection');
select t.executable_only_by('{}', 'the API cannot supply operators or record manifests directly',
  'private.range_publish_manifest(private.range_operators,text,jsonb)',
  'private.range_record_manifest(text,text,integer,jsonb,integer)');
select t.denied('ainigma_range_api', $$select private.range_publish_selection(
  t.ref('owner-key'), t.ref('selection-body')::jsonb)$$,
  'PT401', 'session_required', 'a key cannot authorize publication');
select t.denied('ainigma_range_api', $$select private.range_publish_selection(
  t.ref('owner-session'), t.ref('selection-body')::jsonb)$$,
  'PT404', 'manifest_not_found', 'an operator cannot select tasks from another track');
select t.denied('ainigma_range_api', format(
  $$select private.range_publish_selection(t.ref('staff-session'), %L::jsonb)$$, candidate),
  'PT400', 'invalid_task_selection', description)
from (select t.ref('selection-body')::jsonb as body) fixture
cross join lateral (values
  (body - 'task_keys', 'selection requires task keys'),
  (body || '{"task_keys":"alpha-answer"}', 'selection requires an array'),
  (body || '{"task_keys":[]}', 'selection cannot be empty'),
  (body || '{"task_keys":["alpha-answer",42]}', 'selection keys must be strings'),
  (body || '{"task_keys":["alpha-answer","alpha-answer"]}', 'selection rejects duplicate keys'),
  (body || '{"task_keys":["alpha-answer","missing"]}', 'every key must belong to this inventory'),
  (body || '{"task_keys":["fixture-answer"]}', 'an alias cannot replace a task key'),
  (body || '{"version":"2.0.0"}', 'selection cannot supply its own version'),
  (body || '{"manifest_digest":"invalid"}', 'selection requires a canonical inventory digest'),
  (body || jsonb_build_object('task_keys', array_fill('test-answer'::text, array[65])),
    'selection accepts at most 64 tasks')
) bad(candidate, description);
select t.denied('ainigma_range_api', $$select private.range_publish(
  t.ref('staff-session'), t.ref('selection-body')::jsonb)$$, 'PT400', 'invalid_manifest',
  'the whole-manifest endpoint cannot silently discard a selection');

select t.remember('selection-published', t.value('ainigma_range_api', $$select private.range_publish_selection(
  t.ref('staff-session'), t.ref('selection-body')::jsonb)$$));
select t.remember('selection-release', t.ref('selection-published')::jsonb->>'release_id');
select extensions.ok((select
    r.digest <> src.digest and m.source_revision = src.source_revision
    and m.task = jsonb_build_array(src.task->2, src.task->1)
    and m.image_digest = private.range_source_digest(m.task)
    and m.duration_seconds = src.duration_seconds and m.policy = private.range_layer_policy(137)
    and r.task_id::text = t.ref('selection-published')::jsonb#>>'{tasks,0,task_id}'
  from private.range_releases r join private.range_manifests m using (digest)
  join private.range_manifests src on src.digest = t.ref('selection-manifest')
  where r.release_id = t.id('selection-release')),
  'a canonical subset pins the exact selected contracts, source and applicable limits');
select extensions.is((select array_agg(task_key::text order by task_key)
  from private.track_release_tasks where track_release_id = t.id('selection-release')),
  array['alpha-answer','zulu-answer'], 'only selected tasks enter the release mapping');
select t.is_json('ainigma_range_api', $$select private.range_publish_selection(t.ref('staff-session'),
  t.ref('selection-body')::jsonb || '{"task_keys":["alpha-answer","zulu-answer"]}')$$,
  t.ref('selection-published')::jsonb, 'reordering a selection preserves every published identity');
select t.row_count('private.range_audit', jsonb_build_object('action', 'publish',
  'resource_id', t.id('selection-release')), 1, 'selection retries preserve a single audit event');
select t.is('ainigma_range_api', $$select private.range_publish_selection(
  t.ref('emptyParticipant-session'), t.ref('selection-body')::jsonb)->>'release_id'$$,
  t.ref('selection-release'), 'equal operators reuse a shared publication');
select extensions.ok((select jsonb_array_length(page->'manifests') = 1
    and page#>>'{manifests,0,manifest_digest}' = t.ref('selection-manifest')
    and jsonb_array_length(page#>'{manifests,0,tasks}') = 3
  from (select private.range_challenges(t.ref('staff-session'), '{}') as page) fixture),
  'a derived release never appears as another registered inventory');
select t.is_json('ainigma_range_api', $$select private.range_publish_selection(t.ref('staff-session'),
  t.ref('selection-body')::jsonb || '{"task_keys":["test-answer"]}')$$,
  t.ref('published')::jsonb, 'selection reuses an existing release of the same version and content');

savepoint runner_approval;
select t.remember('limited-process', gen_random_uuid()::text);
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('limited-process'))$$);
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('limited-process'))$$);
select t.remember('limited-inventory', jsonb_set(t.ref('selection-inventory')::jsonb,
  '{tasks,1,runner_limits}', '{"memory_mib":1024}')::text);
select t.remember('limited-manifest', t.value('ainigma_artifact_builder',
  $$select private.register_range_inventory(t.id('limited-process'), t.ref('limited-inventory')::jsonb)$$));
select t.remember('limited-body', (t.ref('selection-body')::jsonb ||
  jsonb_build_object('manifest_digest', t.ref('limited-manifest')))::text);
select t.remember('limited-release', t.value('ainigma_range_api', $$select private.range_publish_selection(
  t.ref('staff-session'), t.ref('limited-body')::jsonb)->>'release_id'$$));
select extensions.ok((select original.release_id <> limited.release_id and original.digest <> limited.digest
    and old_manifest.image_digest = new_manifest.image_digest and original_task.task_version_id = limited_task.task_version_id
    and not (old_manifest.task->1 ? 'runner_limits') and new_manifest.task#>'{1,runner_limits}' = '{"memory_mib":1024}'::jsonb
  from private.range_releases original
  join private.range_manifests old_manifest on old_manifest.digest = original.digest
  join private.track_release_tasks original_task on original_task.track_release_id = original.release_id
  join private.range_releases limited on limited.release_id = t.id('limited-release')
  join private.range_manifests new_manifest on new_manifest.digest = limited.digest
  join private.track_release_tasks limited_task on limited_task.track_release_id = limited.release_id
    and limited_task.task_key = original_task.task_key
  where original.release_id = t.id('selection-release') and original_task.task_key = 'zulu-answer'),
  'runner limits change the selected approval while reusing the exact image and task version');
select extensions.ok(not private.range_release_registered(t.id('selection-release')),
  'an inventory with altered limits cannot attest to the original selection');
select t.is_json('ainigma_range_api', $$select private.range_release_history(t.ref('staff-session'),
  jsonb_build_object('release_id', t.id('limited-release')))#>'{releases,0,tasks,1,runner_limits}'$$,
  '{"memory_mib":1024}', 'a partial selection retains the limit on the correct task after sorting');
select t.is('ainigma_range_api', $$select private.range_release_history(t.ref('staff-session'),
  jsonb_build_object('release_id', t.id('selection-release')))#>'{releases,0,tasks,1}' ? 'runner_limits'$$,
  false, 'the previous approval still inherits every runner setting');
select t.remember('revision-process', gen_random_uuid()::text);
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('revision-process'))$$);
select t.remember('revision-manifest', t.value('ainigma_artifact_builder',
  $$select private.register_range_inventory(t.id('revision-process'),
    t.ref('limited-inventory')::jsonb || jsonb_build_object('source_revision',repeat('c',40)))$$));
select t.is('ainigma_range_api', $$select private.range_publish_selection(t.ref('staff-session'),
  t.ref('selection-body')::jsonb || jsonb_build_object('manifest_digest', t.ref('revision-manifest')))->>'release_id'$$,
  t.ref('limited-release'), 'a source revision replay reuses the approval with matching runner limits');
select t.remember('conflicting-process', gen_random_uuid()::text);
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('conflicting-process'))$$);
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(t.id('conflicting-process'),
  t.ref('selection-inventory')::jsonb || jsonb_build_object('source_revision',repeat('c',40)))$$,
  'PT409', 'release_source_mismatch', 'a replacement builder cannot drop runner limits from the same Git revision');
rollback to savepoint runner_approval;

savepoint selection_full;
select t.remember('selected-all', t.value('ainigma_range_api', $$select private.range_publish_selection(
  t.ref('staff-session'), t.ref('selection-body')::jsonb || '{"task_keys":["alpha-answer","test-answer","zulu-answer"]}')$$));
select t.is_json('ainigma_range_api', $$select private.range_publish(t.ref('staff-session'),
  jsonb_build_object('manifest_digest', t.ref('selection-manifest')))$$, t.ref('selected-all')::jsonb,
  'selecting all tasks preserves the whole-inventory publication and original order');
rollback to savepoint selection_full;

savepoint selection_fenced;
select t.remember('selection-next-process', gen_random_uuid()::text);
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('selection-next-process'))$$);
select t.denied('ainigma_range_api', $$select private.range_publish_selection(t.ref('staff-session'),
  t.ref('selection-body')::jsonb || '{"task_keys":["alpha-answer"]}')$$,
  'PT409', 'builder_registration_required', 'a stale inventory cannot create a new release');
select t.is_json('ainigma_range_api', $$select private.range_publish_selection(
  t.ref('staff-session'), t.ref('selection-body')::jsonb)$$, t.ref('selection-published')::jsonb,
  'an exact publication retry survives inventory withdrawal');
select t.remember('conflicting-selection', t.value('ainigma_artifact_builder',
  $$select private.register_range_inventory(t.id('selection-next-process'),
    jsonb_set(t.ref('selection-inventory')::jsonb, '{tasks,1,digest}', to_jsonb(repeat('a',64))))$$));
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('selection-next-process'))$$);
select t.denied('ainigma_range_api', $$select private.range_publish_selection(t.ref('staff-session'),
  t.ref('selection-body')::jsonb || jsonb_build_object('manifest_digest', t.ref('conflicting-selection')))$$,
  'PT409', 'release_settings_or_content_conflict', 'a new inventory cannot redefine a selected exact version');
rollback to savepoint selection_fenced;

\ir historical_releases.sql
\ir release_sources.sql
rollback to savepoint publication_selection;
