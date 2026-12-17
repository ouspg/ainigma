-- Start with a published filesystem subset. Publish one Git-backed subset,
-- then move the same builder to a different version of a selected task.
savepoint historical_releases;
select t.tables_sealed('only the registration functions can read builder source bindings',
  'private.range_historical_registrations', 'private.range_current_inventories',
  'private.range_builder_git_sources');
select t.executable_only_by('{ainigma_artifact_builder}', 'only builders can discover and attest Git history',
  'private.range_builder_history(uuid,uuid)', 'private.register_range_historical_release(uuid,uuid,text,jsonb)');
select t.remember(name, gen_random_uuid()::text)
from unnest(array['old-process', 'current-process', 'next-process']) as name;
select t.remember('old-inventory', (jsonb_set(inventory, '{tasks,1}',
    inventory#>'{tasks,1}' || jsonb_build_object('version', '1.0.1', 'digest', repeat('a',64)))
    || jsonb_build_object('source_revision', repeat('d',40)))::text)
from (select t.ref('selection-inventory')::jsonb as inventory) fixture;
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('old-process'))$$);
select t.remember('old-manifest', t.value('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('old-process'), t.ref('old-inventory')::jsonb)$$));
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('old-process'))$$);
select t.remember('old-release', t.value('ainigma_range_api', $$select private.range_publish_selection(
  t.ref('staff-session'), t.ref('selection-body')::jsonb || jsonb_build_object('manifest_digest', t.ref('old-manifest')))
  ->>'release_id'$$));
select t.remember('old-digest', r.digest),
  t.remember('old-start', jsonb_build_object('release_id', r.release_id, 'task_id', r.task_id,
    'agent_id', k.agent_id, 'request_id', gen_random_uuid())::text)
from private.range_releases r cross join private.range_keys k
where r.release_id = t.id('old-release') and k.key_id = t.id('owner-key-id');
select t.remember('old-tasks', jsonb_build_object('alpha-answer', repeat('f',64), 'zulu-answer', repeat('a',64))::text);
select t.returns('ainigma_artifact_builder', $$select * from private.range_builder_history(t.id('old-process'), null)$$,
  '[]', 'a compatible current inventory needs no history and a filesystem subset has no Git revision');

select t.remember('current-inventory', (jsonb_set(inventory, '{tasks,1}',
    inventory#>'{tasks,1}' || jsonb_build_object('version', '1.0.2', 'digest', repeat('c',64)))
    || jsonb_build_object('source_revision', repeat('a',64)))::text)
from (select t.ref('old-inventory')::jsonb as inventory) fixture;
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('current-process'))$$);
select t.remember('current-manifest', t.value('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('current-process'), t.ref('current-inventory')::jsonb)$$));
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('current-process'))$$);
select t.remember('current-release', t.value('ainigma_range_api', $$select private.range_publish(
  t.ref('staff-session'), jsonb_build_object('manifest_digest', t.ref('current-manifest')))->>'release_id'$$));
select t.returns('ainigma_artifact_builder',
  $$select * from private.range_builder_history(t.id('current-process'), null)$$,
  jsonb_build_object('release_id', t.id('old-release'), 'track_key', t.ref('track'),
    'source_revision', repeat('d',40), 'manifest_digest', t.ref('old-digest'), 'task_digests', t.ref('old-tasks')::jsonb),
  'history returns only the missing published selection and its pinned Git inputs');
select t.returns('ainigma_artifact_builder',
  $$select * from private.range_builder_history(t.id('current-process'), t.id('old-release'))$$,
  '[]', 'the history cursor is exclusive');
select t.denied('ainigma_artifact_builder', $$select * from private.range_builder_history(t.id('old-process'), null)$$,
  'PT409', 'worker_process_fenced', 'a superseded process cannot discover history');
select t.denied('ainigma_artifact_builder', $$select private.register_range_historical_release(
  t.id('old-process'), t.id('old-release'), repeat('d',40), t.ref('old-tasks')::jsonb)$$,
  'PT409', 'worker_process_fenced', 'a superseded process cannot register history');
select t.denied('ainigma_artifact_builder', $$select private.register_range_historical_release(
  null, t.id('old-release'), repeat('d',40), t.ref('old-tasks')::jsonb)$$,
  'PT400', 'worker_process_generation_required', 'a null process cannot bypass fencing');
select t.denied('ainigma_artifact_builder', $$select private.register_range_historical_release(
  t.id('current-process'), t.id('selection-release'), repeat('d',40), t.ref('old-tasks')::jsonb)$$,
  'PT404', 'release_not_found', 'a filesystem fingerprint cannot authorize a Git registration');
select t.denied('ainigma_artifact_builder', format($$select private.register_range_historical_release(
  t.id('current-process'), t.id('old-release'), %L, %L::jsonb)$$, invalid.revision, digests),
  'PT409', 'release_source_mismatch', description)
from (select t.ref('old-tasks')::jsonb as tasks, repeat('d',40) as revision) fixture
cross join lateral (values
  (repeat('e',40), tasks, 'identical digests cannot override the published Git commit'),
  (revision, tasks - 'alpha-answer', 'a partial selection cannot serve a release'),
  (revision, tasks || jsonb_build_object('test-answer', repeat('b',64)), 'unselected task inputs are rejected'),
  (revision, tasks || jsonb_build_object('zulu-answer', repeat('c',64)), 'a different task version cannot substitute its digest'),
  (revision, null, 'a null task map cannot bypass digest validation')
) invalid(revision, digests, description);
select t.denied('ainigma_range_api', $$select private.range_operator_start(
  t.ref('staff-session'), t.ref('old-start')::jsonb)$$, 'PT409', 'builder_registration_required',
  'admission stays closed until a builder verifies every historical source');

savepoint revoke_history;
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(
  t.id('builder'), 'instance', '{}', '{"source_track":"another-track"}')$$);
select t.returns('ainigma_artifact_builder',
  $$select * from private.range_builder_history(t.id('current-process'), null)$$,
  '[]', 'changing maintenance scope withdraws historical discovery');
select t.denied('ainigma_artifact_builder', $$select private.register_range_historical_release(
  t.id('current-process'), t.id('old-release'), repeat('d',40), t.ref('old-tasks')::jsonb)$$,
  'PT404', 'release_not_found', 'knowing the released digests does not override track scope');
rollback to savepoint revoke_history;

select t.is('ainigma_artifact_builder', $$select private.register_range_historical_release(
  t.id('current-process'), t.id('old-release'), repeat('d',40), t.ref('old-tasks')::jsonb)$$,
  t.ref('old-digest'), 'an exact retry returns the immutable selected manifest ' || n)
from generate_series(1,2) n;
select t.row_count('private.range_audit', jsonb_build_object('action', 'register_historical_release',
  'actor_id', t.id('builder'), 'resource_id', t.id('old-release')), 1,
  'a retry preserves a single historical registration audit event');
select t.returns('ainigma_artifact_builder',
  $$select * from private.range_builder_history(t.id('current-process'), null)$$,
  '[]', 'verified history drops out of the missing source list');
select t.is('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('current-process'), t.ref('current-inventory')::jsonb)$$, t.ref('current-manifest'),
  'history leaves current inventory retries unchanged');
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('current-process'), t.ref('old-inventory')::jsonb)$$, 'PT409', 'builder_already_registered',
  'holding a historical release cannot replace the current inventory');
select t.is_json('ainigma_range_api', $$select jsonb_agg(m->>'manifest_digest') from jsonb_array_elements(
  private.range_challenges(t.ref('staff-session'), '{}')->'manifests') m$$,
  jsonb_build_array(t.ref('current-manifest')), 'only the current inventory is available to publish');
select extensions.ok(private.range_release_registered(t.id('current-release'))
  and private.worker_release_source(t.id('builder'), t.id('old-release')) = t.ref('old-digest'),
  'one active process can serve the current inventory and the published historical subset');
select t.lives('ainigma_range_api', $$select private.range_operator_start(
  t.ref('staff-session'), t.ref('old-start')::jsonb)$$, 'an operator can now run the historical release');
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('next-process'))$$);
select t.row_count('private.range_historical_registrations', jsonb_build_object('worker_host_id', t.id('builder')),
  0, 'process replacement drops historical registrations with their lease bindings');
select t.is('ainigma_artifact_builder', $$select count(*) from private.range_builder_history(t.id('next-process'), null)$$,
  2, 'a replacement must recover both SHA-1 and SHA-256 Git commits, even before catalog registration');

savepoint history_first;
select t.is('ainigma_artifact_builder', $$select private.register_range_historical_release(
  t.id('next-process'), release_id, source_revision, task_digests)
  from private.range_builder_history(t.id('next-process'), null) where release_id = t.id('current-release')$$,
  t.ref('current-manifest'), 'a builder may load a release before registering a current inventory');
select extensions.ok(not private.range_release_registered(t.id('current-release')),
  'historical registration alone does not establish worker readiness');
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('next-process'))$$);
select t.is_json('ainigma_range_api', $$select private.range_challenges(t.ref('staff-session'), '{}')$$,
  '{"manifests":[]}', 'an exact historical registration also stays outside the catalog');
select t.is('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('next-process'), t.ref('current-inventory')::jsonb)$$, t.ref('current-manifest'),
  'the same digest can become current after full inventory validation');
select extensions.ok(private.range_manifest_registered(t.ref('current-manifest'), t.ref('track')),
  'a promoted inventory is publishable');
rollback to savepoint history_first;

-- Seven new selections plus the two earlier Git releases cross a page boundary.
select t.remember('page-inventory', jsonb_set(t.ref('old-inventory')::jsonb, '{tasks}',
  jsonb_agg(t.ref('old-inventory')::jsonb#>'{tasks,1}' ||
    jsonb_build_object('key', 'page-' || n, 'digest', repeat(n::text,64))))::text)
from generate_series(1,7) n;
select t.remember('page-manifest', t.value('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('next-process'), t.ref('page-inventory')::jsonb)$$));
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('next-process'))$$);
select t.act('ainigma_range_api', format($$select private.range_publish_selection(t.ref('staff-session'),
  jsonb_build_object('manifest_digest', t.ref('page-manifest'), 'task_keys', jsonb_build_array(%L)))$$, 'page-' || n))
from generate_series(1,7) n;
select t.remember('page-process', gen_random_uuid()::text);
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('page-process'))$$);
select t.remember('history-page', t.value('ainigma_artifact_builder', $$select jsonb_agg(release_id)
  from private.range_builder_history(t.id('page-process'), null)$$));
select extensions.ok(jsonb_array_length(page) = 8 and
    page = (select jsonb_agg(value order by value::uuid) from jsonb_array_elements_text(page)),
  'history returns a bounded page in release ID order')
from (select t.ref('history-page')::jsonb as page) fixture;
select t.is('ainigma_artifact_builder', $$select count(*) from private.range_builder_history(
  t.id('page-process'), (t.ref('history-page')::jsonb->>7)::uuid)$$, 1,
  'the next page returns the remaining published source');
rollback to savepoint historical_releases;
