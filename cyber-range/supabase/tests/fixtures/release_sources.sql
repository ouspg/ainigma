-- A published subset has a different digest from the builder's inventory.
-- Only the catalog can attest the relationship between those two digests.
select t.tables_sealed('source links are internal', 'private.track_release_sources');
select t.executable_only_by('{}', 'worker and API logins cannot add or resolve arbitrary source links',
  'private.range_link_release_sources(uuid,text)', 'private.worker_release_source(uuid,uuid)');
select extensions.is(private.worker_release_source(t.id('builder'), t.id('selection-release')),
  t.ref('selection-manifest'), 'the selected release resolves to its registered source inventory');

-- A later registration changes only the omitted sibling. The exact approved
-- subset stays available, while the old release of the changed task does not.
select t.remember('updated-process', gen_random_uuid()::text);
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('updated-process'))$$);
select extensions.ok(not private.range_release_registered(t.id('selection-release')),
  'an immutable source link alone cannot authorize a replacement process');
select t.remember('updated-manifest', t.value('ainigma_artifact_builder',
  $$select private.register_range_inventory(t.id('updated-process'),
    jsonb_set(t.ref('selection-inventory')::jsonb, '{tasks,0,digest}', to_jsonb(repeat('c',64))))$$));
select extensions.ok(not private.range_release_registered(t.id('selection-release')),
  'registration of compatible sources still requires a heartbeat for admission');
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('updated-process'))$$);
select extensions.ok(private.range_release_registered(t.id('selection-release'))
  and not private.range_release_registered(t.id('release')),
  'a changed sibling affects only releases containing it');

-- Exercise the real lease contract without building or provisioning anything.
select t.remember('selection-profile', private.enroll_managed_participant(
  (t.ref('selection-published')::jsonb->>'offering_id')::uuid, clock_timestamp() + interval '10 minutes')::text);
select t.remember('selection-generation', private.request_managed_task_generation(
  t.id('selection-profile'), task.id, task.task_version_id, 'selection-source-test')::text)
from private.tasks task where task.id = (t.ref('selection-published')::jsonb->>'task_id')::uuid;
select t.remember('selection-operation', operation_id::text) from private.task_generation_operations
where generation_id = t.id('selection-generation') and operation_kind = 'build_task_artifact';
select t.remember('selection-lease', t.value('ainigma_artifact_builder',
  $$select lease_token from private.claim_task_artifact_build(t.id('selection-operation'), t.id('updated-process'))$$));
select t.is('ainigma_artifact_builder', $$select source_digest from private.get_task_work_input(
  t.id('selection-operation'), t.id('selection-lease'))$$, t.ref('updated-manifest'),
  'the lease carries the current attested digest for the exact published sources');
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(
  t.id('builder'), 'instance', '{}', '{"source_track":"another-track"}')$$);
select t.denied('ainigma_artifact_builder', $$select * from private.get_task_work_input(
  t.id('selection-operation'), t.id('selection-lease'))$$,
  'PT404', 'task_work_not_found', 'an existing link and lease cannot override revoked track authorization');
create function t.selection_available(p_inventory jsonb)
returns boolean language plpgsql set search_path = ''
as $function$
declare
  v_process uuid := gen_random_uuid();
begin
  perform t.act('ainigma_artifact_builder', format('select private.start_worker_process(%L)', v_process));
  perform t.act('ainigma_artifact_builder', format(
    'select private.register_range_inventory(%L, %L)', v_process, p_inventory));
  perform t.act('ainigma_artifact_builder', format('select private.heartbeat_worker_process(%L)', v_process));
  return private.range_release_registered(t.id('selection-release'));
end
$function$;
select extensions.ok(not t.selection_available(t.ref('selection-inventory')::jsonb || '{"track_key":"another-track"}'),
  'an identical inventory registered on a different track cannot serve the selection');
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(
  t.id('builder'), 'instance', '{}', jsonb_build_object('source_track', t.ref('track')))$$);
select extensions.ok(not private.range_release_registered(t.id('selection-release')),
  'reassigning the host cannot turn a foreign inventory into a source for this track');

select extensions.ok(not t.selection_available(candidate), description)
from (select t.ref('selection-inventory')::jsonb as inventory) fixture
cross join lateral (values
  (inventory #- '{tasks,1}', 'missing selected sources cannot be replaced by a partial inventory'),
  (jsonb_set(inventory, '{tasks,1,digest}', to_jsonb(repeat('a',64))), 'same-version source changes fail closed'),
  (jsonb_set(inventory, '{tasks,1,version}', '"1.0.1"'), 'unchanged source cannot substitute a different version'),
  (jsonb_set(inventory, '{tasks,1,service}', t.ref('task-service')::jsonb), 'new contract fields are significant'),
  (jsonb_set(inventory, '{tasks,1,sandbox_limits}', '{"cpus":2}'), 'sandbox limits are part of the task version'),
  (jsonb_set(inventory, '{tasks,1,stages}', jsonb_build_array(
    inventory#>'{tasks,1,stages,1}', inventory#>'{tasks,1,stages,0}')), 'stage order is part of the selected contract'),
  (jsonb_set(inventory, '{ingress,ticket_ttl_seconds}', '138'), 'an altered release policy does not qualify'),
  (inventory || '{"duration_seconds":3599}', 'an altered release duration does not qualify')
) invalid(candidate, description);
select extensions.ok(t.selection_available(t.ref('selection-inventory')::jsonb),
  'restoring the exact historical inventory restores the original release');
