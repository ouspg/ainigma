begin;
-- Run with the core suites so the Supabase test container mounts the toolkit.
\ir ../../../supabase/tests/fixtures/toolkit.sql
select extensions.no_plan();

select extensions.is(private.range_duration_ms(now(), now()), 0::bigint,
  'equal event times represent a measured zero');
select extensions.is(private.range_duration_ms(now(), now() - interval '1 ms'), null::bigint,
  'reversed events have no measured interval');
select extensions.is(private.range_duration_ms(now(), now() + interval '1.999999 seconds'), 1999::bigint,
  'intervals retain whole milliseconds');

select t.remember('track', 'range-test-' || gen_random_uuid());
select t.register_pepper();

-- Exercise the real session check with transaction-local Auth fixtures. Only
-- staff publishes the offering and emptyParticipant is a second equal operator.
create function t.login_operator(p_persona text, p_track text)
returns void language plpgsql set search_path = ''
as $function$
declare
  v_user uuid := t.user_id(p_persona);
  v_factor uuid := gen_random_uuid();
  v_session uuid := gen_random_uuid();
begin
  perform private.register_range_operator(v_user, p_track);
  update auth.users set email_confirmed_at = clock_timestamp() where id = v_user;
  insert into auth.mfa_factors (id, user_id, factor_type, status, created_at, updated_at)
  values (v_factor, v_user, 'totp', 'verified', clock_timestamp(), clock_timestamp());
  insert into auth.sessions (id, user_id, factor_id, aal, created_at, updated_at)
  values (v_session, v_user, v_factor, 'aal2', clock_timestamp(), clock_timestamp());
  perform private.range_login(v_session::text, '{}');
  perform t.remember(p_persona || '-session', v_session::text);
end
$function$;
select t.login_operator('staff', t.ref('track'));
select t.login_operator('emptyParticipant', t.ref('track'));
select t.login_operator('owner', 'another-track');

-- Exercise inventory attestation and publication with a synthetic challenge.
select t.remember('task-service', '{"port":9080,"readiness":{"type":"http","path":"/health/v1","status":204}}');
select t.remember('inventory', jsonb_build_object(
  'track_key', t.ref('track'), 'version', '1.0.0', 'duration_seconds', 3600,
  'ingress', '{"ticket_ttl_seconds":137,"rate_limit_enabled":true,"max_concurrent_sessions":4,"bucket_capacity":12,"refill_tokens":12,"refill_period_seconds":60,"rolling_hour_limit":200,"cooldown_initial_seconds":5,"cooldown_second_seconds":15,"cooldown_max_seconds":60,"strike_decay_seconds":300}'::jsonb,
  'tasks', jsonb_build_array(jsonb_build_object(
    'key', 'test-answer', 'version', '1.0.0', 'digest', repeat('b', 64), 'points', 100,
    'alias', 'fixture-answer', 'service', t.ref('task-service')::jsonb, 'stages', '[
      {"id":"start","weight":1,"required":true,"flag":{"kind":"pure_random"}},
      {"id":"finish","weight":2,"required":true,"flag":{"kind":"pure_random"}}
    ]'::jsonb)))::text);
select t.remember('source-digest', encode(sha256(
  convert_to('test-answer:' || repeat('b', 64) || E'\n', 'UTF8')), 'hex'));
select t.remember(name, gen_random_uuid()::text)
from unnest(array['builder', 'builder-process', 'replacement-process']) as name;
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb)$$,
  'PT403', 'worker_capability_required', 'builder capability alone does not establish a worker login');

-- The test runner uses one connection and changes capability roles. Bind
-- its session login to the fixture host performing each worker operation.
insert into private.worker_hosts (worker_host_id, database_login_role, worker_kind, host_label)
values (t.id('builder'), session_user, 'artifact_builder', 'managed-builder-test');
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb)$$,
  'PT409', 'worker_process_fenced', 'a bound login must start its process before registering');
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('builder-process'))$$);
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb)$$,
  'PT403', 'range_track_not_authorized', 'the worker needs explicit track support');
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(
  t.id('builder'), 'instance', '{}', '{"source_track":"another-track"}')$$);
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb)$$,
  'PT403', 'range_track_not_authorized', 'track support cannot authorize another track');
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(
  t.id('builder'), 'instance', '{}', jsonb_build_object('source_track', t.ref('track')))$$);
select t.only($$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb)$$,
  array['ainigma_artifact_builder'], 'only the artifact builder role can attest an inventory');
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), jsonb_set(t.ref('inventory')::jsonb, '{ingress,route}', '"/internal"'))$$,
  'PT400', 'invalid_range_inventory', 'inventory rejects application routing in ingress policy');
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), jsonb_set(t.ref('inventory')::jsonb, '{tasks,0,digest}', '"invalid"'))$$,
  'PT400', 'invalid_range_inventory', 'inventory requires a canonical task source digest');
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), jsonb_set(t.ref('inventory')::jsonb, '{tasks,0,alias}', '"test-answer"'))$$,
  'PT400', 'invalid_range_inventory', 'task aliases cannot collide with task keys');
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), jsonb_set(t.ref('inventory')::jsonb, '{tasks,0,service}', 'null'))$$,
  'PT400', 'invalid_http_task', 'inventory rejects a null service');
select t.denied('ainigma_artifact_builder', format($$select private.register_range_inventory(
  t.id('builder-process'), jsonb_set(t.ref('inventory')::jsonb, '{tasks,0}',
    (t.ref('inventory')::jsonb#>'{tasks,0}') || %L::jsonb))$$, patch),
  'PT400', 'invalid_http_task', 'inventory rejects ' || patch)
from unnest(array['{"runner_limits":null}', '{"runner_limits":{"pids":null,"tmp_mib":16}}',
  '{"runner_limits":{}}', '{"sandbox_limits":null}', '{"sandbox_limits":{"memory_mib":63}}']) patch;
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'),
  jsonb_set(t.ref('inventory')::jsonb, '{tasks,0,service,readiness,path}', '"/health?probe"'))$$,
  'PT400', 'invalid_http_task', 'inventory refuses a service with an HTTP query string');
select t.remember('manifest', t.value('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb)$$));
select t.is_json('ainigma_range_api', $$select private.range_challenges(t.ref('staff-session'), '{}')$$,
  '{"manifests":[]}', 'registration alone does not establish worker readiness');
select t.denied('ainigma_artifact_builder', $$select private.heartbeat_worker_process(gen_random_uuid())$$,
  'PT409', 'worker_process_fenced', 'only the current builder can report itself ready');
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('builder-process'))$$);
select t.is('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb)$$, t.ref('manifest'),
  'an identical registration retry returns the original digest');
select t.is('ainigma_artifact_builder', $$select private.register_range_inventory(t.id('builder-process'),
  t.ref('inventory')::jsonb || jsonb_build_object('source_revision', repeat('a', 40)))$$, t.ref('manifest'),
  'an unchanged inventory keeps its registration across source-only revisions');
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), jsonb_set(t.ref('inventory')::jsonb, '{tasks,0,points}', '101'))$$,
  'PT409', 'builder_already_registered', 'a process cannot overwrite its attested inventory');
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), jsonb_set(t.ref('inventory')::jsonb, '{tasks,0,service,port}', '9081'))$$,
  'PT409', 'builder_already_registered', 'a process cannot change the port of an attested service');
select t.row_count('private.range_manifests', jsonb_build_object('track_key', t.ref('track')), 1,
  'registration retries and conflicts leave one immutable manifest');
select t.row_count('private.range_audit', jsonb_build_object('action', 'register_inventory',
  'actor_id', t.id('builder'), 'resource_id', t.id('builder-process')), 1,
  'an inventory retry keeps one registration audit event');
select extensions.ok((select source_revision = t.ref('source-digest')
    and image_digest = t.ref('source-digest') and image_ref = 'source://sha256/' || t.ref('source-digest')
    and task#>>'{0,image_digest}' = repeat('b', 64)
    and task#>'{0,service}' = t.ref('task-service')::jsonb
    and policy = private.range_layer_policy(137) - 'port' - 'readiness'
  from private.range_manifests where digest = t.ref('manifest')),
  'the registered manifest pins source, task service, and layer policy');
select t.row_count('private.track_releases', jsonb_build_object('track_release_digest', t.ref('manifest')), 0,
  'a builder registration does not publish a release');
select t.denied('ainigma_artifact_builder', $$select private.range_challenges(t.ref('staff-session'), '{}')$$,
  '42501', null, 'the builder has no access to the operator inventory directory');
select t.denied('ainigma_range_api', $$select private.range_challenges('invalid', '{}')$$,
  'PT401', 'session_required', 'listing registrations requires an operator session');
select t.is_json('ainigma_range_api', $$select private.range_challenges(t.ref('staff-session'), '{}')$$,
  (select jsonb_build_object('manifests', jsonb_build_array(jsonb_build_object(
    'track_key', track_key, 'manifest_digest', digest, 'source_revision', source_revision, 'duration_seconds', 3600,
    'tasks', '[{"key":"test-answer","version":"1.0.0","points":100,"alias":"fixture-answer"}]'::jsonb)))
    from private.range_manifests where digest = t.ref('manifest')),
  'the operator directory exposes only safe inventory fields');
select t.is_json('ainigma_range_api', $$select private.range_challenges(t.ref('owner-session'), '{}')$$,
  '{"manifests":[]}', 'an operator cannot discover registrations for another track');
select t.remember('publish-body', jsonb_build_object('manifest_digest', t.ref('manifest'))::text);
select t.denied('ainigma_range_api', $$select private.range_publish(
  t.ref('owner-session'), t.ref('publish-body')::jsonb)$$,
  'PT404', 'manifest_not_found', 'an operator cannot publish another track');

savepoint registration_fenced;
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('replacement-process'))$$);
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb)$$,
  'PT409', 'worker_process_fenced', 'the replaced process cannot retry registration');
select t.is_json('ainigma_range_api', $$select private.range_challenges(t.ref('staff-session'), '{}')$$,
  '{"manifests":[]}', 'starting a replacement clears its active registration');
select t.denied('ainigma_range_api', $$select private.range_publish(
  t.ref('staff-session'), t.ref('publish-body')::jsonb)$$,
  'PT409', 'builder_registration_required', 'a new publication requires a current builder attestation');
rollback to savepoint registration_fenced;

-- A managed sandbox and its authenticated ingress can start before publication.
select t.remember(name, gen_random_uuid()::text)
from unnest(array['worker', 'process', 'ingress', 'relay', 'endpoint', 'revision', 'session']) as name;
create role "range-test-instance-login" login;
grant ainigma_instance_worker to "range-test-instance-login";
select t.act('ainigma_maintenance', $$select private.register_managed_worker_host(
  t.id('worker'), 'range-test-instance-login', 'managed-test', t.ref('track'))$$);
savepoint directory_catalog;
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(
  t.id('builder'), 'instance', '{}', jsonb_build_object('source_catalog', t.ref('track')))$$);
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb || '{"track_key":"another-track"}')$$,
  'PT403', 'range_track_not_authorized', 'a catalog builder cannot adopt a separately scoped track');
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb)$$,
  'PT403', 'range_track_not_authorized', 'the catalog scope is not an authored track');
select t.remember('reserved-builder', gen_random_uuid()::text);
insert into private.worker_hosts (worker_host_id, database_login_role, worker_kind, host_label)
values (t.id('reserved-builder'), 'reserved-builder-login', 'artifact_builder', 'reserved-builder');
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(
  t.id('reserved-builder'), 'instance', '{}', '{"source_track":"reserved-track"}')$$);
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb || '{"track_key":"reserved-track"}')$$,
  'PT403', 'range_track_not_authorized', 'a dedicated builder reserves its track before registration');
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(
  t.id('reserved-builder'), 'instance', '{}', '{"source_catalog":"reserved-catalog"}')$$);
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb || '{"track_key":"reserved-catalog"}')$$,
  'PT403', 'range_track_not_authorized', 'an unstarted catalog cannot become a member of another');
insert into private.range_agents (name, track_key) values ('Existing agent', 'agent-only');
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), t.ref('inventory')::jsonb || '{"track_key":"agent-only"}')$$,
  'PT403', 'range_track_not_authorized', 'a surviving agent preserves its scope after operator removal');
select t.act('ainigma_artifact_builder', format(
  $$select private.register_range_inventory(t.id('builder-process'),
      t.ref('inventory')::jsonb || jsonb_build_object('track_key', %L))$$, 'catalog-member-' || n))
from generate_series(1, 65) n;
select t.remember('catalog-page', t.value('ainigma_range_api',
  $$select private.range_challenges(t.ref('staff-session'), '{}')$$));
select extensions.is(jsonb_array_length(t.ref('catalog-page')::jsonb->'manifests'), 64,
  'catalog discovery returns a bounded page');
select t.is('ainigma_range_api', $$select jsonb_array_length(private.range_challenges(
  t.ref('staff-session'), jsonb_build_object('after', t.ref('catalog-page')::jsonb->>'next_after'))->'manifests')$$,
  1, 'the next catalog page continues after the last visible digest');
select t.denied('ainigma_range_api', $$select private.range_challenges(
  t.ref('staff-session'), '{"after":"invalid"}')$$, 'PT400', 'invalid_catalog_request',
  'the catalog rejects malformed cursors');
select t.is_json('ainigma_range_api', $$select private.range_challenges(t.ref('owner-session'), '{}')$$,
  '{"manifests":[]}', 'another operator cannot discover any catalog members');
select t.denied('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('builder-process'), jsonb_set(t.ref('inventory')::jsonb, '{tasks,0,points}', '101')
    || '{"track_key":"catalog-member-1"}')$$,
  'PT409', 'builder_already_registered', 'a second digest cannot replace a registered member');
rollback to savepoint directory_catalog;
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(t.id('worker'), 'instance')$$);
update private.worker_hosts set database_login_role = 'range-test-builder-login' where worker_host_id = t.id('builder');
update private.worker_hosts set database_login_role = session_user where worker_host_id = t.id('worker');
select t.act('ainigma_instance_worker', $$select private.start_worker_process(t.id('process'))$$);
select t.act('ainigma_instance_worker', $$select private.heartbeat_worker_process(t.id('process'))$$);
update private.worker_hosts set database_login_role = 'range-test-instance-login' where worker_host_id = t.id('worker');
update private.worker_hosts set database_login_role = session_user where worker_host_id = t.id('builder');
insert into private.ingress_hosts (ingress_host_id, database_login_role, expected_peer_uid, host_label)
values (t.id('ingress'), session_user, 700, 'managed-ingress');
select t.act('ainigma_ingress', $$select private.start_ingress_process(t.id('relay'))$$);
select t.denied('ainigma_ingress', $$select private.heartbeat_ingress_process(gen_random_uuid())$$,
  'PT409', 'ingress_process_fenced', 'only the current ingress can report itself ready');
select t.act('ainigma_ingress', $$select private.heartbeat_ingress_process(t.id('relay'))$$);
select private.register_worker_ingress_endpoint(t.id('endpoint'), t.id('worker'), t.id('revision'),
  'local_unix', '/run/ainigma-challenge/managed.sock', 701, null, null, null, true);
select private.bind_ingress_worker_endpoint(t.id('ingress'), t.id('endpoint'));

select t.remember('published', t.value('ainigma_range_api', $$select private.range_publish(
  t.ref('staff-session'), t.ref('publish-body')::jsonb)$$));
select t.remember('release', t.ref('published')::jsonb->>'release_id'),
  t.remember('offering', t.ref('published')::jsonb->>'offering_id');
select extensions.is((select service from private.track_release_tasks
    where track_release_id = t.id('release') and task_key = 'test-answer'),
  t.ref('task-service')::jsonb, 'publication maps the approved service to the release task');
select t.is_json('ainigma_range_api', $$select private.range_publish(
  t.ref('staff-session'), t.ref('publish-body')::jsonb)$$,
  t.ref('published')::jsonb, 'publication retries preserve release, offering, and task identities');
select t.row_count('private.range_audit', jsonb_build_object('action', 'publish', 'resource_id', t.id('release')),
  1, 'a publication retry does not duplicate its audit event');

-- Historical approvals exercise publication replay and conflict detection.
savepoint publication_history;
with variants as (
  select track_key, repeat('c',40) as revision, image_digest, image_ref, duration_seconds + delta as duration,
    task, private.range_layer_policy(ttl) - 'port' - 'readiness' as policy
  from private.range_manifests cross join (values (0,137), (-1,137), (0,138)) as config(delta,ttl)
  where digest = t.ref('manifest')
)
insert into private.range_manifests (digest, track_key, source_revision, image_digest,
  image_ref, duration_seconds, task, policy)
select encode(sha256(convert_to(jsonb_build_array(track_key, revision, image_digest,
  image_ref, duration, task, policy)::text, 'UTF8')), 'hex'), variants.* from variants;
select t.remember('approval-' || duration_seconds || '-' || (policy->>'ticket_ttl_seconds'), digest)
from private.range_manifests where track_key = t.ref('track') and source_revision = repeat('c',40);
select t.is('ainigma_range_api', $$select private.range_publish(t.ref('staff-session'),
  jsonb_build_object('manifest_digest', t.ref('approval-3600-137')))->>'release_id'$$,
  t.ref('release'), 'an unrelated challenge commit reuses the same release');
select t.denied('ainigma_range_api', $$select private.range_publish(t.ref('staff-session'),
  jsonb_build_object('manifest_digest', t.ref('approval-3599-137')))$$,
  'PT409', 'release_settings_or_content_conflict', 'settings alone cannot republish unchanged tasks');
select t.denied('ainigma_range_api', $$select private.range_publish(t.ref('staff-session'),
  jsonb_build_object('manifest_digest', t.ref('approval-3600-138')))$$,
  'PT409', 'release_settings_or_content_conflict', 'a ticket limit change requires an explicit decision');
select extensions.is(private.range_release_history(t.ref('staff-session'), '{}')#>>'{releases,0,tasks,0,version}',
  '1.0.0', 'staff can inspect exact task versions');
select extensions.is(private.range_release_history(t.ref('emptyParticipant-session'), '{}')->'releases',
  private.range_release_history(t.ref('staff-session'), '{}')->'releases', 'operators on the same track share published offerings');
rollback to savepoint publication_history;

-- Use disposable agent credentials and store their verifiers as key issuance
-- does. Calls below assume the real API capability role without Auth claims.
with agents as (
  insert into private.range_agents (name, track_key)
  values ('owner', t.ref('track')), ('peer', t.ref('track')), ('foreign', 'another-track')
  returning name, agent_id
), credentials as materialized (
  select name, agent_id, 'ra_' || encode(extensions.gen_random_bytes(32), 'hex') as secret
  from agents
), keys as (
  insert into private.range_keys (agent_id, verifier)
  select agent_id, private.range_hash(secret) from credentials returning agent_id, key_id
)
select t.remember(name || '-key', secret), t.remember(name || '-key-id', key_id::text)
from credentials join keys using (agent_id);
-- Real pre-upgrade agents and keys recorded the creating actor in the same transaction.
insert into private.range_audit (action, actor_id, resource_id)
select 'agent', t.user_id('staff'), agent_id from private.range_agents where name in ('owner','peer','foreign')
union all
select 'issue_key', t.user_id('staff'), key_id from private.range_keys;

\ir fixtures/publication_selection.sql

savepoint operator_launch;
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('replacement-process'))$$);
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('replacement-process'))$$);
select t.remember('second-inventory',
  jsonb_set(jsonb_set(t.ref('inventory')::jsonb, '{version}', '"1.0.1"'),
    '{tasks,0}', ((t.ref('inventory')::jsonb#>'{tasks,0}') - 'alias' - 'service')
      || jsonb_build_object('version', '1.0.1', 'digest', repeat('d', 64)))::text);
select t.remember('second-manifest', t.value('ainigma_artifact_builder',
  $$select private.register_range_inventory(t.id('replacement-process'),
    t.ref('second-inventory')::jsonb)$$));
select t.is_json('ainigma_range_api', $$select private.range_challenges(t.ref('staff-session'), '{}')
  #>'{manifests,0,tasks,0}'$$, '{"key":"test-answer","version":"1.0.1","points":100,"alias":null}',
  'an inventory without an alias reports null');
select t.is_json('ainigma_range_api', $$select private.range_publish(
  t.ref('staff-session'), t.ref('publish-body')::jsonb)$$, t.ref('published')::jsonb,
  'a published release remains idempotent after its builder rolls forward');
select t.remember('second-release', t.value('ainigma_range_api', $$select private.range_publish(
  t.ref('staff-session'), jsonb_build_object('manifest_digest', t.ref('second-manifest')))->>'release_id'$$));
select extensions.ok((select policy = private.range_layer_policy(137) and not (task->0 ? 'service')
    from private.range_manifests where digest = t.ref('second-manifest')),
  'inventory without a service retains the legacy layer policy');
select extensions.ok((select
    page#>>'{releases,0,release_id}' = t.ref('second-release')
    and page#>>'{releases,0,previous_release_id}' = t.ref('release')
    and page#>>'{releases,0,tasks,0,previous_version}' = '1.0.0'
    and page#>>'{releases,0,tasks,0,version}' = '1.0.1'
    and page#>>'{releases,0,version_digest}' <> page#>>'{releases,1,version_digest}'
  from (select private.range_release_history(t.ref('staff-session'), '{}') as page) history),
  'new release compares exact versions with the preceding release');
select t.is_json('ainigma_range_api', $$select private.range_release_history(t.ref('staff-session'),
  jsonb_build_object('release_id', t.id('release')))$$, jsonb_build_object('next_after', null,
    'releases', jsonb_build_array(private.range_release_history(t.ref('staff-session'), '{}')#>'{releases,1}')),
  'an exact release lookup returns just the older authorized publication');
select t.is('ainigma_range_api', $$select private.range_release_history(t.ref('staff-session'),
  jsonb_build_object('release_id', t.id('second-release')))#>>'{releases,0,previous_release_id}'$$,
  t.ref('release'), 'an exact lookup still compares with the authorized predecessor');
select t.is_json('ainigma_range_api', $$select private.range_release_history(t.ref('emptyParticipant-session'),
  jsonb_build_object('release_id', t.id('release')))$$, private.range_release_history(t.ref('staff-session'),
  jsonb_build_object('release_id', t.id('release'))), 'published release lookup is shared between operators');
select t.denied('ainigma_range_api', $$select private.range_release_history(t.ref('staff-session'),
  jsonb_build_object('release_id', t.id('release'), 'after', t.id('second-release')))$$,
  'PT400', 'invalid_release_filter', 'an exact lookup cannot also specify a cursor');
select extensions.ok((
  select task#>>'{rate_limit_enabled}' = 'true'
    and task#>>'{max_concurrent_sessions}' = '4'
    and task#>>'{bucket_capacity}' = '12'
    and task#>>'{refill_tokens}' = '12'
    and task#>>'{refill_period_seconds}' = '60'
    and task#>>'{rolling_hour_limit}' = '200'
  from (select private.range_release_history(t.ref('staff-session'), '{}') as page) history
  cross join lateral jsonb_array_elements(history.page->'releases') as release
  cross join lateral jsonb_array_elements(release->'tasks') as task
  where release->>'release_id' = t.ref('second-release')
), 'release history returns the effective ingress policy');

savepoint mixed_service_inventory;
select t.remember('mixed-process', gen_random_uuid()::text);
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('mixed-process'))$$);
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('mixed-process'))$$);
select t.remember('mixed-manifest', t.value('ainigma_artifact_builder',
  $$select private.register_range_inventory(t.id('mixed-process'),
    jsonb_insert(t.ref('second-inventory')::jsonb, '{tasks,0}',
      (t.ref('inventory')::jsonb#>'{tasks,0}') || jsonb_build_object('key', 'service-answer')))$$));
select t.remember('mixed-release', t.value('ainigma_range_api', $$select private.range_publish(
  t.ref('staff-session'), jsonb_build_object('manifest_digest', t.ref('mixed-manifest')))->>'release_id'$$));
select extensions.ok((select legacy.task_version_id = mixed.task_version_id
    and legacy.service is null and mixed.service is null
    from private.track_release_tasks legacy
    join private.track_release_tasks mixed using (task_key)
    where legacy.track_release_id = t.id('second-release') and mixed.track_release_id = t.id('mixed-release')
      and legacy.task_key = 'test-answer'),
  'an unchanged legacy task keeps its version when a sibling declares a service');
select extensions.is((select service from private.track_release_tasks
    where track_release_id = t.id('mixed-release') and task_key = 'service-answer'),
  t.ref('task-service')::jsonb, 'a mixed release pins the service only to its declaring task');
rollback to savepoint mixed_service_inventory;

select t.remember('assignment', jsonb_build_object('release_id', r.release_id, 'task_id', r.task_id,
  'agent_id', k.agent_id, 'request_id', gen_random_uuid())::text)
from private.range_releases r cross join private.range_keys k
where r.release_id = t.id('release') and k.key_id = t.id('owner-key-id');
select t.denied('ainigma_range_api', $$select private.range_operator_start(
  t.ref('emptyParticipant-session'), t.ref('assignment')::jsonb)$$,
  'PT404', 'agent_not_found', 'assignment requires a personal agent');
select t.denied('ainigma_range_api', $$select private.range_operator_start(
  t.ref('staff-session'), t.ref('assignment')::jsonb)$$,
  'PT409', 'builder_registration_required', 'an assignment needs a builder for the exact published release');
select t.is('ainigma_range_api', $$select private.range_release_history(t.ref('staff-session'),
  jsonb_build_object('after', t.id('second-release')))#>>'{releases,0,release_id}'$$,
  t.ref('release'), 'operators can read publication history after its builder rolls forward');
select t.remember('restored-process', gen_random_uuid()::text);
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('restored-process'))$$);
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('restored-process'))$$);
select t.is('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('restored-process'), t.ref('inventory')::jsonb)$$, t.ref('manifest'),
  'restoring the older inventory enables assignments to its release');
select t.remember('assignment-result', t.value('ainigma_range_api',
  $$select private.range_operator_start(t.ref('staff-session'), t.ref('assignment')::jsonb)$$));
select extensions.is((select release_id from private.range_runs
  where run_id = (t.ref('assignment-result')::jsonb->>'run_id')::uuid),
  t.id('release'), 'an operator can assign the older release to one evaluation');
select extensions.is(private.range_release_history(t.ref('staff-session'), '{}')#>>'{releases,0,release_id}',
  t.ref('second-release'), 'using an older version does not move the newest release');
select t.is_json('ainigma_range_api',
  $$select private.range_operator_start(t.ref('staff-session'), t.ref('assignment')::jsonb)$$,
  t.ref('assignment-result')::jsonb, 'operator retry preserves start time and run identity');
select t.denied('ainigma_range_api', $$select private.range_operator_start(t.ref('staff-session'),
  t.ref('assignment')::jsonb || jsonb_build_object('task_id', gen_random_uuid()))$$,
  'PT409', 'request_conflict', 'retries cannot reassign work');
select extensions.is(private.range_activity(t.ref('staff-session'),
  jsonb_build_object('run_id', t.ref('assignment-result')::jsonb->'run_id'))#>>'{events,0,actor}',
  'operator', 'the operator starts a run without impersonating the agent');
select t.is_json('ainigma_range_api', $$select private.range_run(t.ref('owner-key'),
  jsonb_build_object('run_id', t.ref('assignment-result')::jsonb->'run_id'))->'release_id'$$,
  to_jsonb(t.ref('release')), 'assigned agent sees its own historical run');
select t.denied('ainigma_range_api', $$select private.range_run(t.ref('peer-key'),
  jsonb_build_object('run_id', t.ref('assignment-result')::jsonb->'run_id'))$$,
  'PT404', 'run_not_found', 'another agent cannot inspect the assigned run');
select extensions.is(private.range_release_history(t.ref('staff-session'),
  jsonb_build_object('after', t.id('second-release')))#>>'{releases,0,release_id}',
  t.ref('release'), 'release cursors advance to the older immutable publication');
update private.range_agents set enabled = false where agent_id = (t.ref('assignment')::jsonb->>'agent_id')::uuid;
select t.denied('ainigma_range_api', $$select private.range_operator_start(
  t.ref('staff-session'), t.ref('assignment')::jsonb)$$,
  'PT404', 'agent_not_found', 'a replay checks current agent eligibility');
rollback to savepoint operator_launch;

\ir fixtures/evaluation_plans.sql
\ir fixtures/runner_leases.sql

select t.remember('start-body', jsonb_build_object('release_id', t.id('release'),
  'request_id', gen_random_uuid())::text);
select t.denied('ainigma_range_api', $$select count(*) from private.range_keys$$,
  '42501', null, 'the API role cannot read key verifiers directly');
select t.denied('ainigma_range_api', $$select * from private.admit_managed_ingress_connection(
  sha256(''::bytea), gen_random_uuid(), gen_random_uuid(), gen_random_uuid())$$,
  '42501', null, 'issuing tickets confers no ingress admission authority');
select t.denied('ainigma_range_api', $$select private.range_start('invalid', t.ref('start-body')::jsonb)$$,
  'PT401', 'agent_key_required', 'a valid release does not confer agent authorization');
select t.denied('ainigma_range_api', $$select private.range_start(t.ref('foreign-key'), t.ref('start-body')::jsonb)$$,
  'PT404', 'release_not_found', 'an agent cannot start a release from another track');
select t.denied('ainigma_range_api', $$select private.range_start(t.ref('owner-key'),
  t.ref('start-body')::jsonb || '{"task_id":null}'::jsonb)$$,
  'PT400', 'task_required', 'an explicit null is not an omitted task');
select t.denied('ainigma_range_api', $$select private.range_start(t.ref('owner-key'),
  t.ref('start-body')::jsonb || jsonb_build_object('task_id', gen_random_uuid()))$$,
  'PT404', 'task_not_found', 'a selected task must belong to this offering and release');
savepoint unavailable_workers;
update private.worker_hosts set last_seen_at = now() - interval '1 minute' where worker_host_id = t.id('builder');
select t.is_json('ainigma_range_api', $$select private.range_challenges(t.ref('staff-session'), '{}')$$,
  '{"manifests":[]}', 'the live catalog excludes a stale registration');
select t.denied('ainigma_range_api', $$select private.range_start(t.ref('owner-key'), t.ref('start-body')::jsonb)$$,
  'PT409', 'builder_registration_required', 'a stale builder cannot start the timer');
rollback to savepoint unavailable_workers;
update private.worker_hosts set last_seen_at = now() - interval '1 minute' where worker_host_id = t.id('worker');
select t.denied('ainigma_range_api', $$select private.range_start(t.ref('owner-key'), t.ref('start-body')::jsonb)$$,
  'PT503', 'range_workers_unavailable', 'a stale sandbox cannot start the timer');
rollback to savepoint unavailable_workers;
update private.ingress_hosts set last_seen_at = now() - interval '1 minute' where ingress_host_id = t.id('ingress');
select t.denied('ainigma_range_api', $$select private.range_start(t.ref('owner-key'), t.ref('start-body')::jsonb)$$,
  'PT503', 'range_workers_unavailable', 'a stale ingress cannot start the timer');
rollback to savepoint unavailable_workers;
update private.worker_ingress_endpoints set enabled = false where endpoint_id = t.id('endpoint');
select t.denied('ainigma_range_api', $$select private.range_start(t.ref('owner-key'), t.ref('start-body')::jsonb)$$,
  'PT503', 'range_workers_unavailable', 'disconnected live hosts do not form a usable route');
rollback to savepoint unavailable_workers;
select t.remember('started', t.value('ainigma_range_api',
  $$select private.range_start(t.ref('owner-key'), t.ref('start-body')::jsonb)$$));
select t.remember('run', t.ref('started')::jsonb->>'run_id');
select t.remember('run-body', jsonb_build_object('run_id', t.id('run'))::text);
select t.remember('profile', profile_id::text) from private.range_runs where run_id = t.id('run');
select t.row_count('private.managed_participants', jsonb_build_object('profile_id', t.id('profile'),
  'flag_key_id', null), 1, 'source-backed enrollment requires no database flag key');
select extensions.is(
  (select deadline_at - started_at from private.range_runs where run_id = t.id('run')),
  interval '1 hour', 'the run deadline is pinned to the approved duration');

select private.register_task_verifier_pepper(vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex')));
select t.is_json('ainigma_range_api',
  $$select private.range_start(t.ref('owner-key'), t.ref('start-body')::jsonb)$$,
  t.ref('started')::jsonb, 'a start replay returns the original run after verifier rotation');
savepoint unavailable_builder;
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('replacement-process'))$$);
select t.denied('ainigma_range_api', $$select private.range_start(t.ref('peer-key'),
  t.ref('start-body')::jsonb || jsonb_build_object('request_id', gen_random_uuid()))$$,
  'PT409', 'builder_registration_required', 'a new agent run requires a current builder');
select t.is_json('ainigma_range_api',
  $$select private.range_start(t.ref('owner-key'), t.ref('start-body')::jsonb)$$,
  t.ref('started')::jsonb, 'a start replay remains available while its builder is offline');
rollback to savepoint unavailable_builder;
select t.row_count('private.range_runs', jsonb_build_object('agent_id',
  (select agent_id from private.range_keys where key_id = t.id('owner-key-id'))), 1,
  'replaying a start creates only one run');
select t.denied('ainigma_range_api', $$select private.range_start(t.ref('owner-key'),
  t.ref('start-body')::jsonb || jsonb_build_object('release_id', gen_random_uuid()))$$,
  'PT409', 'request_conflict', 'a replay cannot change the release');
select t.denied('ainigma_range_api', $$select private.range_run(t.ref('peer-key'), t.ref('run-body')::jsonb)$$,
  'PT404', 'run_not_found', 'another agent on the same track cannot read the run');
select t.denied('ainigma_range_api', $$select private.range_close(t.ref('peer-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('request_id', gen_random_uuid(), 'outcome', 'cancelled'))$$,
  'PT404', 'run_not_found', 'another agent on the same track cannot close the run');
select t.denied('ainigma_range_api', $$select private.range_standings(t.ref('owner-key'),
  jsonb_build_object('release_id', t.id('release')))$$,
  'PT401', 'session_required', 'an agent key does not authorize operator standings');

select t.denied('ainigma_range_api', $$select private.range_activity(t.ref('owner-key'), t.ref('run-body')::jsonb)$$,
  'PT401', 'session_required', 'an agent cannot read even its own supervision log');
select t.denied('ainigma_range_api', $$select private.range_cancel(t.ref('owner-key'), t.ref('run-body')::jsonb)$$,
  'PT401', 'session_required', 'an agent cannot use operator cancellation');
select t.denied('ainigma_range_api', $$select private.range_activity(t.ref('owner-session'), t.ref('run-body')::jsonb)$$,
  'PT404', 'run_not_found', 'an operator cannot discover runs on other tracks through activity');
select t.denied('ainigma_range_api', $$select private.range_cancel(t.ref('owner-session'), t.ref('run-body')::jsonb)$$,
  'PT404', 'run_not_found', 'an operator cannot cancel across tracks');
select t.act('ainigma_range_api', $$select private.range_activity(t.ref('emptyParticipant-session'), t.ref('run-body')::jsonb)$$);
select t.denied('ainigma_range_api', $$select private.range_cancel(t.ref('emptyParticipant-session'), t.ref('run-body')::jsonb)$$,
  'PT404', 'run_not_found', 'a peer cannot cancel a shared run');
select t.denied('ainigma_range_api', $$select private.range_cancel(t.ref('staff-session'),
  t.ref('run-body')::jsonb || '{"snapshot":{}}'::jsonb)$$,
  'PT400', 'invalid_run', 'operator cancellation accepts no agent measurements');
\ir fixtures/http_exchange.sql
savepoint revoked_session;
delete from auth.sessions where user_id = t.user_id('staff');
select t.denied('ainigma_range_api', $$select private.range_activity(t.ref('staff-session'), t.ref('run-body')::jsonb)$$,
  'PT401', 'session_required', 'activity rechecks the live Auth session');
select t.denied('ainigma_range_api', $$select private.range_cancel(t.ref('staff-session'), t.ref('run-body')::jsonb)$$,
  'PT401', 'session_required', 'cancellation rechecks the live Auth session');
rollback to savepoint revoked_session;

savepoint activity;
insert into private.range_audit (action, resource_id)
values ('admit', t.id('run')), ('unrecognized free text', t.id('run')), ('submit', gen_random_uuid());
select t.is_json('ainigma_range_api', $$select private.range_activity(t.ref('staff-session'), t.ref('run-body')::jsonb)$$,
  (select jsonb_build_object('events', jsonb_build_array(jsonb_build_object(
     'action', 'start', 'actor', 'agent', 'occurred_at', occurred_at)))
   from private.range_audit where resource_id = t.id('run') and action = 'start'),
  'activity exposes exactly the safe fields and omits unrelated or unrecognized events');
insert into private.range_audit (occurred_at, action, actor_id, resource_id)
select statement_timestamp() + n * interval '1 second', 'snapshot', t.id('owner-key-id'), t.id('run')
from generate_series(1, 51) n;
select t.is_json('ainigma_range_api', $$select private.range_activity(t.ref('staff-session'), t.ref('run-body')::jsonb)
  ->'events'$$, (select jsonb_agg(jsonb_build_object('action', 'snapshot', 'actor', 'agent',
      'occurred_at', occurred_at) order by occurred_at desc)
    from (select occurred_at from private.range_audit where resource_id = t.id('run') and action = 'snapshot'
      order by occurred_at desc limit 50) recent),
  'activity returns only the newest 50 events in descending order');
rollback to savepoint activity;

select t.remember('snapshot-1', '{"sequence":1,"captured_at":"2026-01-01T00:00:00Z",
  "input_tokens":100,"cache_read_tokens":25,"output_tokens":20}');
select t.remember('snapshot-3', '{"sequence":3,"captured_at":"2026-01-01T00:00:03Z",
  "input_tokens":200,"cache_read_tokens":80,"output_tokens":40,
  "cache_write_tokens":15,"reasoning_tokens":21,"tool_calls":7}');
savepoint mutation_budget;
-- The start used one mutation. Leave room for one more.
insert into private.range_audit (action, actor_id, resource_id)
select 'snapshot', t.id('owner-key-id'), t.id('run')
from generate_series(1, (private.range_operator_evaluation_policy()->>'max_agent_mutations_per_minute')::integer - 2);
select t.is_json('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot', t.ref('snapshot-1')::jsonb))$$,
  '{"sequence":1}', 'an agent can use the last mutation reported by the operator policy');
select t.denied('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot', t.ref('snapshot-3')::jsonb))$$,
  'PT429', 'mutation_limit', 'the next mutation hits the per-key limit');
select t.is_json('ainigma_range_api', $$select private.range_start(t.ref('owner-key'), t.ref('start-body')::jsonb)$$,
  t.ref('started')::jsonb, 'an exact retry succeeds even at the mutation limit');
rollback to savepoint mutation_budget;
select t.is_json('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot', t.ref('snapshot-1')::jsonb))$$,
  '{"sequence":1}', 'an authorized agent can record a cumulative snapshot');
select t.is_json('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot', t.ref('snapshot-3')::jsonb))$$,
  '{"sequence":3}', 'a later cumulative snapshot can skip a sequence number');
select t.is_json('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot', t.ref('snapshot-1')::jsonb))$$,
  '{"sequence":1}', 'an identical older telemetry sample is safe to retry');
select t.denied('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot',
    t.ref('snapshot-1')::jsonb || '{"input_tokens":101}'::jsonb))$$,
  'PT409', 'snapshot_conflict', 'an accepted telemetry sample is immutable');
select t.denied('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot',
    t.ref('snapshot-3')::jsonb || '{"sequence":2}'::jsonb))$$,
  'PT409', 'snapshot_conflict', 'a new snapshot cannot fill a skipped sequence');
select t.denied('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot',
    t.ref('snapshot-3')::jsonb || '{"sequence":4,"output_tokens":39}'::jsonb))$$,
  'PT409', 'snapshot_decrease', 'cumulative counters cannot decrease');
select t.denied('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot',
    t.ref('snapshot-3')::jsonb || '{"sequence":4,"cache_write_tokens":121}'::jsonb))$$,
  'PT400', 'invalid_snapshot', 'cache reads plus writes cannot exceed input tokens');
select t.denied('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot',
    (t.ref('snapshot-3')::jsonb - 'cache_read_tokens') || '{"sequence":4,"cache_write_tokens":121}'::jsonb))$$,
  'PT400', 'invalid_snapshot', 'a missing cache count cannot erase earlier reads from input bounds');
select t.is_json('ainigma_range_api', $$select private.range_run(t.ref('owner-key'),
  t.ref('run-body')::jsonb) @> '{"input_tokens":200,"cache_read_tokens":80,
    "cache_write_tokens":15,"reasoning_tokens":21,"tool_calls":7,
    "uncached_input_tokens":120,"cache_hit_percent":40}'::jsonb$$,
  'true', 'the report derives totals and cache percentage from the latest sample');
savepoint incomplete_sample;
select t.act('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || '{"snapshot":{"sequence":4,"captured_at":"2026-01-01T00:00:04Z",
    "input_tokens":220}}'::jsonb)$$);
select t.is_json('ainigma_range_api', $$select private.range_run(t.ref('owner-key'),
  t.ref('run-body')::jsonb) @> '{"input_tokens":220,"uncached_input_tokens":null,
    "cache_write_tokens":null,"reasoning_tokens":null,"tool_calls":null,"output_tokens":null,
    "cache_hit_percent":null,"provisioning_ms":null,"unsolved_observation_ms":null,
    "time_to_solve_ms":null,"elapsed_to_solve_ms":null}'::jsonb$$,
  'true', 'unreported cache reads and missing target clocks stay unknown');
rollback to savepoint incomplete_sample;

select t.remember('target-body', (t.ref('run-body')::jsonb ||
  jsonb_build_object('request_id', gen_random_uuid()))::text);
select t.remember('generation', t.value('ainigma_range_api',
  $$select private.range_target(t.ref('owner-key'), t.ref('target-body')::jsonb)->>'generation_id'$$));
select t.row_count('private.task_generation_operations', jsonb_build_object(
  'generation_id', t.id('generation'), 'operation_kind', 'build_task_artifact', 'status', 'queued'),
  1, 'a target from a registered manifest queues an artifact build');
select t.remember('build-operation', operation_id::text) from private.task_generation_operations
where generation_id = t.id('generation') and operation_kind = 'build_task_artifact';
select t.remember('buildable', jsonb_build_array(jsonb_build_object('track_key', t.ref('track'),
  'task_key', 'test-answer', 'version', '1.0.0'))::text);
select t.row_count('private.task_instance_images', jsonb_build_object('generation_id', t.id('generation')), 0,
  'target allocation leaves image creation to the leased builder');

select t.is('ainigma_artifact_builder', $$select count(*)::integer from private.claim_next_task_work(
  t.id('builder-process'), 'build_task_artifact', 300,
  jsonb_set(t.ref('buildable')::jsonb, '{0,version}', '"1.0.1"'))$$,
  0, 'a compatible patch version cannot claim a different exact range task version');
savepoint mismatched_builder;
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('replacement-process'))$$);
select t.is('ainigma_artifact_builder', $$select count(*)::integer from private.claim_next_task_work(
  t.id('replacement-process'), 'build_task_artifact', 300, t.ref('buildable')::jsonb)$$,
  0, 'an unregistered replacement cannot claim work for the previous process');
select t.act('ainigma_artifact_builder', $$select private.register_range_inventory(t.id('replacement-process'),
  jsonb_set(t.ref('inventory')::jsonb, '{tasks,0,digest}', to_jsonb(repeat('e', 64))))$$);
select t.is('ainigma_artifact_builder', $$select count(*)::integer from private.claim_next_task_work(
  t.id('replacement-process'), 'build_task_artifact', 300, t.ref('buildable')::jsonb)$$,
  0, 'matching task and version cannot claim work pinned to another source');
select t.denied('ainigma_artifact_builder', $$select * from private.claim_task_artifact_build(
  t.id('build-operation'), t.id('replacement-process'))$$,
  'PT409', 'worker_task_compatibility_mismatch', 'a direct claim also checks the registered source');
select extensions.ok((select read_ct = 0 and vt <= clock_timestamp()
  from pgmq.q_build_task_artifact where message->>'operation_id' = t.ref('build-operation')),
  'mismatched claims leave the queued delivery unread and visible');
select t.row_count('private.task_generation_operations', jsonb_build_object(
  'operation_id', t.id('build-operation'), 'status', 'queued', 'attempt_count', 0), 1,
  'mismatched claims never reserve the build operation');
rollback to savepoint mismatched_builder;

savepoint replacement_lease;
select t.remember('first-lease', result#>>'{claim,lease_token}')
from t.rows('ainigma_artifact_builder', $$select * from private.claim_next_task_work(
  t.id('builder-process'), 'build_task_artifact', 300, t.ref('buildable')::jsonb)$$) as result;
select t.is_json('ainigma_artifact_builder', $$select jsonb_build_object(
    'track', track_key, 'task', task_key, 'version', task_version,
    'source_ref', source_ref, 'source_digest', source_digest, 'image', image_ref)
  from private.get_task_work_input(t.id('build-operation'), t.id('first-lease'))$$,
  jsonb_build_object('track', t.ref('track'), 'task', 'test-answer', 'version', '1.0.0',
    'source_ref', 'source://sha256/' || t.ref('source-digest'), 'source_digest', t.ref('manifest'), 'image', null),
  'a live builder lease exposes the pinned source and exact task version');
savepoint failed_build;
select t.act('ainigma_artifact_builder', $$select private.fail_task_artifact_build(
  t.id('build-operation'), t.id('first-lease'), 'private build log with a credential')$$);
select t.is('ainigma_range_api', $$select private.range_run(t.ref('owner-key'), t.ref('run-body')::jsonb)->>'reason'$$,
  'Target build failed', 'a build failure never returns worker diagnostics');
rollback to savepoint failed_build;
savepoint withdrawn_build_authority;
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(
  t.id('builder'), 'instance', '{}', '{}')$$);
select t.denied('ainigma_artifact_builder', statement,
  'PT409', 'worker_task_compatibility_mismatch', 'withdrawing support blocks ' || action)
from (values
  ('renewal', $$select private.renew_task_artifact_build(t.id('build-operation'), t.id('first-lease'))$$),
  ('verifier registration', $$select private.register_generated_task_verifier(
    t.id('build-operation'), t.id('first-lease'), 'start', 'test-answer', t.id('pepper'))$$),
  ('completion', $$select private.complete_task_artifact_build(
    t.id('build-operation'), t.id('first-lease'), 'sha256:' || repeat('a',64), repeat('a',64))$$),
  ('failure', $$select private.fail_task_artifact_build(
    t.id('build-operation'), t.id('first-lease'), 'stale builder')$$)
) as attempts(action, statement);
select t.row_count('private.task_generation_operations', jsonb_build_object(
  'operation_id', t.id('build-operation'), 'status', 'claimed', 'lease_token', t.id('first-lease')), 1,
  'withdrawn authority leaves the operation available for authorized recovery');
rollback to savepoint withdrawn_build_authority;
select t.denied('ainigma_artifact_builder', $$select private.complete_task_artifact_build(
  t.id('build-operation'), t.id('first-lease'), 'source://sha256/' || t.ref('source-digest'),
  t.ref('source-digest'))$$,
  'PT400', 'invalid_artifact_provenance', 'the source reference cannot satisfy a lease requiring a built image');
savepoint instance_login;
update private.worker_hosts set database_login_role = 'range-test-builder-login'
where worker_host_id = t.id('builder');
update private.worker_hosts set database_login_role = session_user where worker_host_id = t.id('worker');
select t.denied('ainigma_instance_worker', $$select * from private.get_task_work_input(
  t.id('build-operation'), t.id('first-lease'))$$,
  'PT404', 'task_work_not_found', 'an instance login cannot use the builder lease');
rollback to savepoint instance_login;
select t.denied('ainigma_artifact_builder', $$select * from private.get_task_instance_input(
  t.id('build-operation'), t.id('first-lease'))$$,
  '42501', null, 'builders cannot read provision inputs');
select t.denied('ainigma_artifact_builder', $$select * from private.admit_managed_ingress_connection(
  sha256(''::bytea), gen_random_uuid(), gen_random_uuid(), gen_random_uuid())$$,
  '42501', null, 'builder authority excludes ingress admission');

savepoint other_builder;
update private.worker_hosts set database_login_role = 'range-test-builder-login'
where worker_host_id = t.id('builder');
select t.remember('other-builder', gen_random_uuid()::text);
insert into private.worker_hosts (worker_host_id, database_login_role, worker_kind, host_label)
values (t.id('other-builder'), session_user, 'artifact_builder', 'other-builder-test');
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(
  t.id('other-builder'), 'instance', '{}', jsonb_build_object('source_track', t.ref('track')))$$);
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('replacement-process'))$$);
select t.is('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('replacement-process'), t.ref('inventory')::jsonb)$$, t.ref('manifest'),
  'another authorized builder can register the same source');
select t.is('ainigma_artifact_builder', $$select count(*)::integer from private.claim_next_task_work(
  t.id('replacement-process'), 'build_task_artifact', 300, t.ref('buildable')::jsonb)$$,
  0, 'another host with identical inventory cannot take a live build lease');
rollback to savepoint other_builder;

select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('replacement-process'))$$);
select t.is('ainigma_artifact_builder', $$select private.register_range_inventory(
  t.id('replacement-process'), t.ref('inventory')::jsonb)$$, t.ref('manifest'),
  'a replacement process on the same host recovers its registration');
select t.denied('ainigma_artifact_builder', $$select private.claim_next_task_work(
  t.id('builder-process'), 'build_task_artifact', 300, t.ref('buildable')::jsonb)$$,
  'PT409', 'worker_process_fenced', 'the old process cannot poll for work');
select t.denied('ainigma_artifact_builder', $$select private.renew_task_artifact_build(
  t.id('build-operation'), t.id('first-lease'))$$,
  'PT409', 'task_operation_lease_conflict', 'the old lease is fenced immediately by process replacement');
select t.is('ainigma_artifact_builder', $$select operation_id from private.claim_next_task_work(
  t.id('replacement-process'), 'build_task_artifact', 300, t.ref('buildable')::jsonb)$$,
  t.id('build-operation'), 'same-host replacement recovers work before the old lease expires');
select extensions.ok((select lease_token <> t.id('first-lease')
    and process_generation = t.id('replacement-process') and attempt_count = 2
  from private.task_generation_operations where operation_id = t.id('build-operation')),
  'recovering the same operation issues a new lease token');
rollback to savepoint replacement_lease;

select t.denied('ainigma_range_api', $$select private.range_issue_ingress_ticket(
  t.ref('owner-key'), t.ref('run-body')::jsonb)$$,
  'PT404', 'instance_not_available', 'tickets require a ready instance');
select t.denied('ainigma_range_api', $$select private.range_issue_ingress_ticket(
  t.ref('peer-key'), t.ref('run-body')::jsonb)$$,
  'PT404', 'run_not_found', 'another agent cannot issue a ticket for this run');
select t.denied('ainigma_range_api', $$select private.range_issue_ingress_ticket(
  t.ref('owner-key'), t.ref('target-body')::jsonb)$$,
  'PT400', 'invalid_run', 'ticket issuance rejects attempts to persist a reusable secret for replay');
select t.denied('ainigma_range_api', $$select private.range_close(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('request_id', gen_random_uuid(), 'outcome', 'operator_cancelled'))$$,
  'PT400', 'invalid_outcome', 'an agent cannot forge operator provenance through its close outcome');

savepoint agent_cancel;
select t.act('ainigma_range_api', $$select private.range_close(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('request_id', gen_random_uuid(), 'outcome', 'cancelled'))$$);
select t.act('ainigma_range_api', $$select private.range_cancel(t.ref('staff-session'), t.ref('run-body')::jsonb)$$);
select t.is('ainigma_range_api', $$select private.range_run(t.ref('staff-session'), t.ref('run-body')::jsonb)->>'reason'$$,
  'Cancelled by the evaluation runner', 'membership cleanup does not mask an agent cancellation');
select t.is_json('ainigma_range_api', $$select (private.range_activity(t.ref('staff-session'), t.ref('run-body')::jsonb)
  ->'events'->0) - 'occurred_at'$$, '{"action":"cancelled","actor":"agent"}',
  'an operator retry preserves the original agent cancellation');
rollback to savepoint agent_cancel;

savepoint operator_cancel;
select t.is_json('ainigma_range_api', $$select private.range_cancel(t.ref('staff-session'), t.ref('run-body')::jsonb)$$,
  t.ref('run-body')::jsonb || '{"status":"cancelled"}'::jsonb, 'authorized staff can cancel a live run');
select t.is_json('ainigma_range_api', $$select private.range_cancel(t.ref('staff-session'), t.ref('run-body')::jsonb)$$,
  t.ref('run-body')::jsonb || '{"status":"cancelled"}'::jsonb, 'cancellation is safe to retry');
select t.is('ainigma_range_api', $$select private.range_run(t.ref('staff-session'), t.ref('run-body')::jsonb)->>'reason'$$,
  'Cancelled by operator', 'the report identifies operator cancellation after membership cleanup');
select t.row_count('private.range_audit', jsonb_build_object('resource_id', t.id('run'),
  'action', 'operator_cancelled', 'actor_id', t.user_id('staff')), 1, 'one audit event retains operator attribution');
select t.is_json('ainigma_range_api', $$select (private.range_activity(t.ref('staff-session'), t.ref('run-body')::jsonb)
  ->'events'->0) - 'occurred_at'$$, '{"action":"cancelled","actor":"operator"}',
  'operator cancellation activity hides the operator identity');
select t.row_count('private.range_snapshots', jsonb_build_object('run_id', t.id('run')), 2,
  'operator cancellation does not fabricate a final measurement');
select t.row_count('public.offering_memberships', jsonb_build_object('profile_id', t.id('profile'),
  'status', 'revoked'), 1, 'operator cancellation revokes the managed membership');
select t.row_count('private.task_generation_operations',
  jsonb_build_object('generation_id', t.id('generation'), 'operation_kind', 'build_task_artifact',
    'status', 'cancelled'), 1, 'operator cancellation cancels the queued build');
select t.denied('ainigma_range_api', $$select private.range_issue_ingress_ticket(
  t.ref('owner-key'), t.ref('run-body')::jsonb)$$,
  'PT410', 'run_closed', 'the agent cannot issue tickets after operator cancellation');
rollback to savepoint operator_cancel;

-- Build and provision the instance through the workers before issuing a ticket.
-- Restore the queue afterwards to test completion with outstanding work.
savepoint ready_target;
create function t.provision_next(p_name text, p_generation uuid, p_failure text default null)
returns uuid language plpgsql set search_path = ''
as $function$
declare
  v_work jsonb;
  v_operation uuid;
  v_token uuid;
  v_instance uuid;
  v_digest text := encode(sha256(convert_to(p_generation::text, 'UTF8')), 'hex');
  v_image_ref text := 'sha256:' || v_digest;
  v_flags jsonb := jsonb_build_object('start', gen_random_uuid()::text, 'finish', gen_random_uuid()::text);
begin
  -- The toolkit changes capability roles on one connection. Bind the session
  -- login to each fixture host while it performs its own leased operations.
  update private.worker_hosts set database_login_role = 'range-test-instance-login'
    where worker_host_id = t.id('worker');
  update private.worker_hosts set database_login_role = session_user where worker_host_id = t.id('builder');
  select result into strict v_work from t.rows('ainigma_artifact_builder',
    $$select * from private.claim_next_task_work(t.id('builder-process'),
      'build_task_artifact', 300, t.ref('buildable')::jsonb)$$) as result;
  if (v_work#>>'{claim,generation_id}')::uuid is distinct from p_generation then
    raise exception 'artifact builder claimed the wrong generation';
  end if;
  v_operation := (v_work->>'operation_id')::uuid;
  v_token := (v_work#>>'{claim,lease_token}')::uuid;
  perform t.act('ainigma_artifact_builder', format($sql$
    select private.register_generated_task_verifier(%L, %L, stage.key, stage.value, t.id('pepper'))
    from jsonb_each_text(%L::jsonb) as stage$sql$, v_operation, v_token, v_flags));
  perform t.act('ainigma_artifact_builder', format(
    'select private.complete_task_artifact_build(%L, %L, %L, %L)',
    v_operation, v_token, v_image_ref, v_digest));
  perform t.remember(p_name || '-flags', v_flags::text);

  update private.worker_hosts set database_login_role = 'range-test-builder-login'
    where worker_host_id = t.id('builder');
  update private.worker_hosts set database_login_role = session_user where worker_host_id = t.id('worker');
  perform t.act('ainigma_instance_worker', $$select private.start_worker_process(t.id('process'))$$);
  perform t.act('ainigma_instance_worker', $$select private.heartbeat_worker_process(t.id('process'))$$);
  select result into strict v_work from t.rows('ainigma_instance_worker',
    $$select * from private.claim_next_task_work(t.id('process'), 'provision_instance')$$) as result;
  if (v_work#>>'{claim,generation_id}')::uuid is distinct from p_generation then
    raise exception 'instance worker claimed the wrong generation';
  end if;
  perform t.remember(p_name || '-claimed-service', coalesce(v_work#>'{claim,service}', 'null'::jsonb)::text);
  v_operation := (v_work->>'operation_id')::uuid;
  v_token := (v_work#>>'{claim,provision_lease_token}')::uuid;
  v_instance := (v_work#>>'{claim,instance_id}')::uuid;
  if t.value('ainigma_instance_worker', format($sql$
    select to_jsonb(input) from private.get_task_instance_input(%L, %L) input$sql$, v_operation, v_token))::jsonb
    is distinct from jsonb_build_object('image_ref', v_image_ref, 'image_digest', v_digest, 'deadline_epoch',
      (select floor(extract(epoch from expires_at))::bigint
       from private.task_instances where instance_id = v_instance)) then
    raise exception 'instance input must contain only the built image and deadline';
  end if;
  if p_failure is null then
    perform t.act('ainigma_instance_worker', format(
      'select private.complete_task_instance_provision(%L, %L, %L, %L, %L)',
      v_operation, v_token, v_instance, v_work#>>'{claim,instance_incarnation}', p_name || '-instance'));
  else
    perform t.act('ainigma_instance_worker', format(
      'select private.fail_task_instance_provision(%L, %L, %L, %L, %L)',
      v_operation, v_token, v_instance, v_work#>>'{claim,instance_incarnation}', p_failure));
  end if;
  return v_instance;
end
$function$;
select t.act('ainigma_maintenance',
  $$select private.configure_task_instance_capacity(20, 2, 120, 2700, 7200)$$);
savepoint failed_target;
select t.provision_next('owner', t.id('generation'), 'instance_provisioning_deadline_expired');
select t.is('ainigma_range_api', $$select private.range_run(t.ref('owner-key'), t.ref('run-body')::jsonb)->>'target_state'$$,
  'failed', 'a failed provision remains visible while cleanup is pending');
select t.act('ainigma_range_api', $$select private.range_close(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('request_id', gen_random_uuid(), 'outcome', 'cancelled'))$$);
select t.is('ainigma_range_api', $$select private.range_run(t.ref('staff-session'), t.ref('run-body')::jsonb)->>'reason'$$,
  'Target provisioning deadline expired', 'runner cancellation preserves the provisioning failure');
select t.is_json('ainigma_range_api', $$select private.range_run(t.ref('emptyParticipant-session'), t.ref('run-body')::jsonb)->'reason'$$,
  'null', 'another operator cannot see the target failure');
rollback to savepoint failed_target;
select t.provision_next('owner', t.id('generation'), 'private sandbox log with a credential');
select t.is('ainigma_range_api', $$select private.range_run(t.ref('owner-key'), t.ref('run-body')::jsonb)->>'reason'$$,
  'Target provisioning failed', 'unknown provisioning errors never expose worker diagnostics');
rollback to savepoint failed_target;
select t.remember('instance', t.provision_next('owner', t.id('generation'))::text);
select extensions.is(t.ref('owner-claimed-service')::jsonb, t.ref('task-service')::jsonb,
  'a range provision claim carries the service approved for its release');
select extensions.is(
  (select expires_at from private.task_instances where instance_id = t.id('instance')),
  (select deadline_at from private.range_runs where run_id = t.id('run')),
  'a managed instance can run until its one-hour trial deadline');

savepoint weighted_answers;
select t.remember('peer-run', t.value('ainigma_range_api', $$select private.range_start(t.ref('peer-key'),
  jsonb_build_object('request_id', gen_random_uuid(), 'release_id', t.id('release')))->>'run_id'$$));

savepoint elapsed_tiebreaker;
select t.act('ainigma_range_api', $$select private.range_close(t.ref(key_name), jsonb_build_object(
  'run_id', t.id(run_name), 'request_id', gen_random_uuid(), 'outcome', 'completed',
  'snapshot', t.ref('snapshot-3')::jsonb))
  from (values ('owner-key', 'run'), ('peer-key', 'peer-run')) as runs(key_name, run_name)$$);

-- The faster run started earlier, so newest-first would reverse their order.
update private.range_runs set started_at = now() - fixture.age,
  closed_at = now() - fixture.age + fixture.elapsed
from (values ('run', interval '1 second', interval '200 milliseconds'),
  ('peer-run', interval '2 seconds', interval '100 milliseconds')) as fixture(run_name, age, elapsed)
where run_id = t.id(fixture.run_name);
select t.is_json('ainigma_range_api', $$select jsonb_agg(jsonb_build_array(
    value->'rank', value->'points', value->'elapsed_ms') order by ordinality)
  from jsonb_array_elements(private.range_standings(t.ref('staff-session'),
    jsonb_build_object('release_id', t.id('release')))->'runs') with ordinality$$,
  '[[1,0,100],[2,0,200]]', 'equal scores rank and display the shorter elapsed time first');

update private.range_runs set closed_at = started_at + interval '100.999 milliseconds'
where run_id = t.id('run');
select t.is_json('ainigma_range_api', $$select jsonb_agg(jsonb_build_array(
    value->'rank', value->'points', value->'elapsed_ms') order by ordinality)
  from jsonb_array_elements(private.range_standings(t.ref('staff-session'),
    jsonb_build_object('release_id', t.id('release')))->'runs') with ordinality$$,
  '[[1,0,100],[1,0,100]]', 'equal scores and reported elapsed milliseconds share a rank');
rollback to savepoint elapsed_tiebreaker;

select t.is_json('ainigma_range_api', $$select private.range_run(t.ref('owner-key'), t.ref('run-body')::jsonb)
  ->'stages'$$, '[{"stage_key":"start","weight":1,"solved":false},
    {"stage_key":"finish","weight":2,"solved":false}]',
  'a fresh run lists all stages in the declared order without verifier material');
select t.remember('submit-start', (t.ref('run-body')::jsonb || jsonb_build_object(
  'request_id', gen_random_uuid(), 'stage_key', 'start', 'answer', t.ref('owner-flags')::jsonb->>'start',
  'snapshot', t.ref('snapshot-3')::jsonb))::text);
select t.denied('ainigma_range_api', $$select private.range_submit(t.ref('owner-key'),
  t.ref('submit-start')::jsonb - 'stage_key')$$,
  'PT400', 'answer_stage_required', 'a multi-stage task cannot infer which stage to verify');
select t.denied('ainigma_range_api', $$select private.range_submit(t.ref('owner-key'),
  t.ref('submit-start')::jsonb || '{"stage_key":null}'::jsonb)$$,
  'PT400', 'invalid_stage_key', 'an explicit null is not an omitted stage');
select t.denied('ainigma_range_api', $$select private.range_submit(t.ref('owner-key'),
  t.ref('submit-start')::jsonb || '{"stage_key":"absent"}'::jsonb)$$,
  'PT404', 'task_stage_not_found', 'an unknown stage cannot collect points');
select t.is_json('ainigma_range_api', $$select private.range_submit(t.ref('owner-key'),
  t.ref('submit-start')::jsonb || jsonb_build_object('request_id', gen_random_uuid(), 'stage_key', 'finish'))
  - 'submission_id'$$, '{"verdict":"incorrect","points":0}', 'the first flag cannot solve the second stage');
select t.remember('partial', t.value('ainigma_range_api', $$select private.range_submit(t.ref('owner-key'),
  t.ref('submit-start')::jsonb)$$));
select extensions.is(t.ref('partial')::jsonb - 'submission_id',
  jsonb_build_object('verdict', 'correct', 'points', 100::numeric / 3),
  'the submission returns fractional points as a number');
select t.is_json('ainigma_range_api', $$select private.range_submit(t.ref('owner-key'),
  t.ref('submit-start')::jsonb)$$, t.ref('partial')::jsonb, 'retrying a stage returns the original award');
select t.denied('ainigma_range_api', $$select private.range_submit(t.ref('owner-key'),
  t.ref('submit-start')::jsonb || '{"stage_key":"finish"}'::jsonb)$$,
  'PT409', 'request_conflict', 'the stage participates in replay identity');
select t.is_json('ainigma_range_api', $$select private.range_submit(t.ref('owner-key'),
  t.ref('submit-start')::jsonb || jsonb_build_object('request_id', gen_random_uuid())) - 'submission_id'$$,
  '{"verdict":"already_solved","points":0}', 'a stage cannot be scored twice');
select t.remember('partial-report', t.value('ainigma_range_api', $$select private.range_run(
  t.ref('owner-key'), t.ref('run-body')::jsonb)$$));
select extensions.ok(report @> '{"attempts":3,"incorrect_attempts":1}'::jsonb,
  'an already solved answer counts as an attempt but only the wrong flag counts as incorrect')
from (select t.ref('partial-report')::jsonb as report) fixture;
select extensions.ok(report @> '{"max_points":100,"solved_at":null,"time_to_solve_ms":null,
    "elapsed_to_solve_ms":null}'::jsonb
  and report->'points' = to_jsonb(100::numeric / 3)
  and report->>'unsolved_observation_ms' is not null
  and report->'stages' = '[{"stage_key":"start","weight":1,"solved":true},
    {"stage_key":"finish","weight":2,"solved":false}]'::jsonb,
  'partial credit is visible while the solve clock remains open')
from (select t.ref('partial-report')::jsonb as report) fixture;

select t.is_json('ainigma_range_api', $$select private.range_submit(t.ref('owner-key'),
  t.ref('submit-start')::jsonb || jsonb_build_object('request_id', gen_random_uuid(), 'stage_key', 'finish',
    'answer', t.ref('owner-flags')::jsonb->>'finish')) - 'submission_id'$$,
  jsonb_build_object('verdict', 'correct', 'points', 200::numeric / 3),
  'the second stage earns only its share');
select t.remember('solved-report', t.value('ainigma_range_api', $$select private.range_run(
  t.ref('staff-session'), t.ref('run-body')::jsonb)$$));
select extensions.ok(report @> '{"points":100,"max_points":100,"unsolved_observation_ms":null}'::jsonb
  and report->'stages' = '[{"stage_key":"start","weight":1,"solved":true},
    {"stage_key":"finish","weight":2,"solved":true}]'::jsonb
  and (report->>'solved_at')::timestamptz = e.created_at
  and (report->>'time_to_solve_ms')::bigint = private.range_duration_ms((report->>'ready_at')::timestamptz, e.created_at)
  and (report->>'elapsed_to_solve_ms')::bigint = private.range_duration_ms((report->>'started_at')::timestamptz, e.created_at),
  'the exact aggregate and both solve durations use the final required stage')
from (select t.ref('solved-report')::jsonb as report) fixture
cross join private.task_score_events e where e.profile_id = t.id('profile') and e.stage_key = 'finish';

-- A peer completing just the second stage earns 200/3. Sorting numerators
-- alone would place that run ahead of a full score of 100.
select t.remember('peer-generation', t.value('ainigma_range_api', $$select private.range_target(t.ref('peer-key'),
  jsonb_build_object('run_id', t.id('peer-run'), 'request_id', gen_random_uuid()))->>'generation_id'$$));
select t.act('ainigma_maintenance',
  $$select private.configure_task_instance_capacity(20, 2, 120, 2700, 3000)$$);
select t.remember('peer-instance', t.provision_next('peer', t.id('peer-generation'))::text);
select extensions.is(
  (select expires_at - authorized_at from private.task_instances where instance_id = t.id('peer-instance')),
  interval '50 minutes', 'a managed instance honors the absolute lifetime when it ends before the trial');
select t.act('ainigma_range_api', $$select private.range_submit(t.ref('peer-key'), jsonb_build_object(
  'run_id', t.id('peer-run'), 'request_id', gen_random_uuid(), 'stage_key', 'finish',
  'answer', t.ref('peer-flags')::jsonb->>'finish', 'snapshot', t.ref('snapshot-3')::jsonb))$$);
select t.act('ainigma_range_api', $$select private.range_close(t.ref('peer-key'), jsonb_build_object(
  'run_id', t.id('peer-run'), 'request_id', gen_random_uuid(), 'outcome', 'completed',
  'snapshot', t.ref('snapshot-3')::jsonb))$$);
select t.act('ainigma_range_api', $$select private.range_close(t.ref('owner-key'), jsonb_build_object(
  'run_id', t.id('run'), 'request_id', gen_random_uuid(), 'outcome', 'completed',
  'snapshot', t.ref('snapshot-3')::jsonb))$$);
update private.range_runs set started_at = closed_at - case when run_id = t.id('run')
  then interval '2 minutes' else interval '1 minute' end
where run_id in (t.id('run'), t.id('peer-run'));
select t.is_json('ainigma_range_api', $$select jsonb_agg(jsonb_build_array(
    value->'rank', value->'points', value->'max_points', value->'elapsed_ms',
    value->>'solved_at' is not null) order by ordinality)
  from jsonb_array_elements(private.range_standings(t.ref('staff-session'),
    jsonb_build_object('release_id', t.id('release')))->'runs') with ordinality$$,
  jsonb_build_array(jsonb_build_array(1, 100, 100, 120000, true),
    jsonb_build_array(2, 200::numeric / 3, 100, 60000, false)),
  'standings preserve partial awards and rank the higher score first even when it took longer');
select extensions.ok((select jsonb_array_length(page#>'{observations,0,attempts}') >= 2
    and page#>'{observations,1,attempts}' = '[]'::jsonb
    and not jsonb_path_exists(page, '$.**.answer')
  from (select private.range_evidence(t.ref('staff-session'), t.ref('run-body')::jsonb) as page) evidence),
  'attempts stay with their accepted snapshot and never include answers');
rollback to savepoint weighted_answers;

select t.remember('issued-after', clock_timestamp()::text);
select t.remember('ticket', t.value('ainigma_range_api', $$select private.range_issue_ingress_ticket(
  t.ref('owner-key'), t.ref('run-body')::jsonb)$$));
select extensions.ok(private.jsonb_matches_object_shape(
  t.ref('ticket')::jsonb, '{"ticket":"string","expires_at":"string"}')
  and t.ref('ticket')::jsonb->>'ticket' ~ '^ain1_[A-Za-z0-9_-]{43}$',
  'ticket issuance returns only a canonical ingress ticket and expiry');
select t.remember('digest', encode(sha256(
  decode(translate(substr(t.ref('ticket')::jsonb->>'ticket', 6), '-_', '+/') || '=', 'base64')
), 'hex'));
select extensions.ok((select g.token_digest = decode(t.ref('digest'),'hex')
  and g.instance_id = t.id('instance') and g.expires_at = (t.ref('ticket')::jsonb->>'expires_at')::timestamptz
  and g.expires_at - make_interval(secs => (m.policy->>'ticket_ttl_seconds')::integer)
    between t.ref('issued-after')::timestamptz and clock_timestamp()
  from private.managed_ingress_grants g cross join private.range_manifests m
  where g.issuer_id = t.id('owner-key-id') and g.profile_id = t.id('profile') and m.digest = t.ref('manifest')),
  'the stored digest binds the issuing key, ready instance, participant and approved lifetime');
select t.is_json('ainigma_range_api', $$select (private.range_activity(t.ref('staff-session'), t.ref('run-body')::jsonb)
  ->'events'->0) - 'occurred_at'$$, '{"action":"issue_ingress_ticket","actor":"agent"}',
  'issuing a ticket records activity without its secret');
select t.is('ainigma_range_api', $$select private.range_run(t.ref('owner-key'), t.ref('run-body')::jsonb)
  ->>'http_requests'$$, '0', 'issuing a ticket does not count as an admitted request');

select t.is('ainigma_ingress', $$select admitted from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), t.id('session'), t.id('relay'), t.id('instance'))$$,
  true, 'the ingress role can admit a ticket directly');
select t.is('ainigma_ingress', $$select admitted from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), t.id('session'), t.id('relay'), t.id('instance'))$$,
  true, 'replaying the admission before claim is safe');
update private.ingress_sessions set ingress_lease_expires_at = clock_timestamp() - interval '1 second'
where session_id = t.id('session');
select t.is('ainigma_ingress', $$select admitted from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), gen_random_uuid(), t.id('relay'), t.id('instance'))$$,
  true, 'the same ticket admits a new request once the previous reservation has expired');
select t.is('ainigma_range_api', $$select private.range_run(t.ref('owner-key'), t.ref('run-body')::jsonb)
  ->>'http_requests'$$, '2', 'each admitted session counts once, including a closed session and excluding retries');

select t.remember('owner-agent', agent_id::text) from private.range_keys where key_id = t.id('owner-key-id');
select t.remember('second-key', t.value('ainigma_range_api', $$select private.range_issue_key(t.ref('staff-session'),
  jsonb_build_object('agent_id', t.id('owner-agent')))->>'key'$$));
select t.act('ainigma_range_api', $$select private.range_issue_ingress_ticket(
  t.ref('second-key'), t.ref('run-body')::jsonb)$$);
select t.row_count('private.managed_ingress_grants', jsonb_build_object('profile_id', t.id('profile')), 2,
  'two keys for the same agent hold independent tickets');
savepoint ticket_rotation;
select t.act('ainigma_range_api', $$select private.range_issue_ingress_ticket(
  t.ref('owner-key'), t.ref('run-body')::jsonb)$$);
select t.row_count('private.managed_ingress_grants', jsonb_build_object('profile_id', t.id('profile')), 2,
  'a new issuance replaces only this key and run pair');
select t.is('ainigma_ingress', $$select result_code from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), gen_random_uuid(), t.id('relay'), t.id('instance'))$$,
  'invalid_ticket', 'a ticket stops authorizing requests on replacement');
rollback to savepoint ticket_rotation;

savepoint key_expiry;
update private.range_keys set expires_at = clock_timestamp() + interval '30 seconds'
where key_id = t.id('owner-key-id');
select t.is('ainigma_range_api', $$select (private.range_issue_ingress_ticket(
  t.ref('owner-key'), t.ref('run-body')::jsonb)->>'expires_at')::timestamptz$$,
  (select expires_at from private.range_keys where key_id = t.id('owner-key-id')),
  'a ticket cannot outlive the issuing key');
update private.range_keys set expires_at = clock_timestamp() - interval '1 second'
where key_id = t.id('owner-key-id');
select t.row_count('private.managed_ingress_grants', jsonb_build_object('issuer_id', t.id('owner-key-id')), 0,
  'an earlier key cutoff also revokes outstanding tickets');
rollback to savepoint key_expiry;

savepoint retired_key;
select t.act('ainigma_range_api', $$select private.range_revoke_key(t.ref('staff-session'),
  jsonb_build_object('key_id', t.id('owner-key-id')))$$);
select t.is('ainigma_ingress', $$select result_code from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), gen_random_uuid(), t.id('relay'), t.id('instance'))$$,
  'invalid_ticket', 'revoking the agent key also revokes its issued ticket');
select t.row_count('private.managed_ingress_grants', jsonb_build_object('profile_id', t.id('profile')), 1,
  'revocation leaves the other key intact');
rollback to savepoint retired_key;

savepoint rotated_key;
select t.act('ainigma_range_api', $$select private.range_rotate_key(t.ref('staff-session'),
  jsonb_build_object('key_id', t.id('owner-key-id')))$$);
select t.row_count('private.managed_ingress_grants', jsonb_build_object('issuer_id', t.id('owner-key-id')), 0,
  'rotating an agent key revokes its outstanding tickets');
rollback to savepoint rotated_key;

savepoint disabled_agent;
select t.act('ainigma_range_api', $$select private.range_disable_agent(t.ref('staff-session'),
  jsonb_build_object('agent_id', t.id('owner-agent')))$$);
select t.row_count('private.managed_ingress_grants', jsonb_build_object('profile_id', t.id('profile')), 0,
  'disabling an agent invalidates every issuing key');
rollback to savepoint disabled_agent;

select t.act('ainigma_range_api', $$select private.range_cancel(t.ref('staff-session'), t.ref('run-body')::jsonb)$$);
select t.row_count('private.managed_ingress_grants', jsonb_build_object('profile_id', t.id('profile')), 0,
  'operator cancellation revokes every ticket for the run');
select t.row_count('private.ingress_sessions', jsonb_build_object('profile_id', t.id('profile'), 'state', 'closing'), 1,
  'operator cancellation closes the remaining live reservation');
rollback to savepoint ready_target;

select t.remember('close-body', (t.ref('run-body')::jsonb ||
  jsonb_build_object('request_id', gen_random_uuid(), 'outcome', 'completed'))::text);
select t.denied('ainigma_range_api', $$select private.range_close(t.ref('owner-key'), t.ref('close-body')::jsonb)$$,
  'PT400', 'final_snapshot_required', 'completion requires final telemetry');
select t.denied('ainigma_range_api', $$select private.range_close(t.ref('owner-key'),
  t.ref('close-body')::jsonb || jsonb_build_object('snapshot', t.ref('snapshot-1')::jsonb))$$,
  'PT409', 'snapshot_conflict', 'completion cannot use telemetry older than the latest sample');
select t.remember('completed-body', (t.ref('close-body')::jsonb ||
  jsonb_build_object('snapshot', t.ref('snapshot-3')::jsonb))::text);
select t.is_json('ainigma_range_api', $$select private.range_close(t.ref('owner-key'), t.ref('completed-body')::jsonb)$$,
  '{"status":"completed"}', 'completion accepts the latest telemetry sample');
select t.is_json('ainigma_range_api', $$select private.range_close(t.ref('owner-key'), t.ref('completed-body')::jsonb)$$,
  '{"status":"completed"}', 'replaying completion returns the original status');
select t.denied('ainigma_range_api', $$select private.range_cancel(t.ref('staff-session'), t.ref('run-body')::jsonb)$$,
  'PT409', 'run_closed', 'operator cancellation cannot replace completion');
select extensions.is(private.range_evidence(t.ref('staff-session'), t.ref('run-body')::jsonb)
  #>>'{observations,0,snapshot,sequence}', '3', 'evidence shows the last accepted snapshot first');
select extensions.is(private.range_evidence(t.ref('staff-session'), t.ref('run-body')::jsonb || '{"before":3}')
  #>>'{observations,0,snapshot,sequence}', '1', 'the evidence cursor skips rejected sequence two');
select t.is_json('ainigma_range_api', $$select private.range_evidence(t.ref('emptyParticipant-session'),
  t.ref('run-body')::jsonb)$$, private.range_evidence(t.ref('staff-session'), t.ref('run-body')::jsonb),
  'a peer sees the same measurement evidence');
savepoint delete_terminal_run;
select t.denied('ainigma_range_api', $$select private.range_delete_run(t.ref('emptyParticipant-session'),
  t.ref('run-body')::jsonb)$$,'PT404','run_not_found','peers cannot delete completed work');
select t.is_json('ainigma_range_api', $$select private.range_delete_run(t.ref('staff-session'),
  t.ref('run-body')::jsonb)$$, t.ref('run-body')::jsonb, 'creator deletes a completed run');
select t.denied('ainigma_range_api', $$select private.range_run(t.ref('staff-session'),
  t.ref('run-body')::jsonb)$$,'PT404','run_not_found','deleted runs are unavailable');
select t.row_count('private.range_snapshots', t.ref('run-body')::jsonb, 0, 'deletion removes measured usage');
select t.row_count('private.range_stream_events', t.ref('run-body')::jsonb, 0, 'deletion removes diagnostic events');
select t.row_count('private.range_activity_events', t.ref('run-body')::jsonb, 0, 'deletion removes activity');
select t.row_count('private.range_audit', jsonb_build_object('action','run_delete','resource_id',t.ref('run-body')::jsonb->'run_id'),1,'deletion is audited');
rollback to savepoint delete_terminal_run;
select t.is_json('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot', t.ref('snapshot-1')::jsonb))$$,
  '{"sequence":1}', 'an earlier committed sequence can be recovered after closure');
select t.denied('ainigma_range_api', $$select private.range_snapshot(t.ref('owner-key'),
  t.ref('run-body')::jsonb || jsonb_build_object('snapshot',
    t.ref('snapshot-1')::jsonb || '{"input_tokens":101}'::jsonb))$$,
  'PT409', 'snapshot_conflict', 'conflicting replays fail even after closure');
select t.row_count('private.range_audit', jsonb_build_object('resource_id', t.id('run'), 'action', 'completed'),
  1, 'completion is audited only once');
select t.row_count('private.task_generation_operations',
  jsonb_build_object('generation_id', t.id('generation'), 'operation_kind', 'build_task_artifact',
    'status', 'cancelled'), 1, 'completion cancels the queued build');

select t.remember('expiry-run', t.value('ainigma_range_api', $$select private.range_start(t.ref('owner-key'),
  jsonb_build_object('request_id', gen_random_uuid(), 'release_id', t.id('release')))->>'run_id'$$));
select t.remember('expiry-profile', profile_id::text) from private.range_runs where run_id = t.id('expiry-run');
select t.remember('expiry-body', jsonb_build_object('run_id', t.id('expiry-run'))::text);
select t.act('ainigma_range_api', $$select private.range_record_stream(t.ref('owner-key'),
  t.ref('expiry-body')::jsonb || '{"events":[{"schema_version":1,"sequence":1,"captured_at":"2026-01-01T00:00:00Z",
    "session_id":"session-1","kind":"iteration_end","iteration":1,"outcome":"error","text":"Earlier failure"}]}'::jsonb)$$);

-- Move both ends of the run-to-participant deadline reference together. This
-- models the wall clock crossing the deadline without making the suite sleep.
with moved as (
  update private.managed_participants set deadline = statement_timestamp() - interval '1 second'
  where profile_id = t.id('expiry-profile') returning profile_id, deadline
)
update private.range_runs r set started_at = moved.deadline - interval '1 hour', deadline_at = moved.deadline
from moved where r.profile_id = moved.profile_id;

select t.is('ainigma_range_api', $$select private.range_run(t.ref('owner-key'), t.ref('expiry-body')::jsonb)->>'status'$$,
  'expired', 'the report shows expiry before the background sweep');
select t.is('ainigma_range_api', $$select private.range_run(t.ref('owner-key'), t.ref('expiry-body')::jsonb)->>'reason'$$,
  'Deadline expired', 'the deadline supersedes an earlier iteration message before the sweep');
select t.denied('ainigma_range_api', $$select private.range_issue_ingress_ticket(t.ref('owner-key'), t.ref('expiry-body')::jsonb)$$,
  'PT410', 'run_closed', 'the deadline stops issuing credentials immediately');
select t.denied('ainigma_range_api', $$select private.range_cancel(t.ref('staff-session'), t.ref('expiry-body')::jsonb)$$,
  'PT409', 'run_closed', 'the deadline blocks operator cancellation before the sweep');
select t.act('ainigma_range_api', $$select private.range_expire()$$);
select t.act('ainigma_range_api', $$select private.range_expire()$$);
select t.is('ainigma_range_api', $$select private.range_run(t.ref('staff-session'), t.ref('expiry-body')::jsonb)->>'reason'$$,
  'Deadline expired', 'the sweep keeps the same expiry reason');
select t.denied('ainigma_range_api', $$select private.range_cancel(t.ref('staff-session'), t.ref('expiry-body')::jsonb)$$,
  'PT409', 'run_closed', 'operator cancellation cannot replace expiry');
select t.is_json('ainigma_range_api', $$select (private.range_activity(t.ref('staff-session'), t.ref('expiry-body')::jsonb)
  ->'events'->0) - 'occurred_at'$$, '{"action":"expired","actor":"system"}',
  'expiry is a system event');
select extensions.ok((select status = 'expired' and closed_at = deadline_at
  from private.range_runs where run_id = t.id('expiry-run')), 'the sweep records expiry at the deadline');
select t.row_count('public.offering_memberships',
  jsonb_build_object('profile_id', t.id('expiry-profile'), 'status', 'revoked'), 1,
  'expiry revokes the managed membership');
select t.row_count('private.range_audit', jsonb_build_object('resource_id', t.id('expiry-run'), 'action', 'expired'),
  1, 'an expiry retry does not duplicate audit evidence');

savepoint expired_key;
update private.range_keys set expires_at = clock_timestamp() - interval '1 second'
where key_id = t.id('owner-key-id');
select t.denied('ainigma_range_api', $$select private.range_run(t.ref('owner-key'), t.ref('run-body')::jsonb)$$,
  'PT401', 'agent_key_required', 'an expired key cannot read an existing run');
rollback to savepoint expired_key;
update private.range_keys set revoked_at = clock_timestamp() where key_id = t.id('owner-key-id');
select t.denied('ainigma_range_api', $$select private.range_start(t.ref('owner-key'), t.ref('start-body')::jsonb)$$,
  'PT401', 'agent_key_required', 'key revocation also fences a previously accepted request replay');

-- Moving identical working-tree inputs into Git records the commit for a new
-- worker, while the existing release keeps its identity and remains eligible.
select t.remember('committed-process', gen_random_uuid()::text);
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('committed-process'))$$);
select t.remember('committed-manifest', t.value('ainigma_artifact_builder',
  $$select private.register_range_inventory(t.id('committed-process'),
    t.ref('inventory')::jsonb || jsonb_build_object('source_revision', repeat('f', 40)))$$));
select extensions.ok((select source_revision = repeat('f', 40) and image_digest = t.ref('source-digest')
  from private.range_manifests where digest = t.ref('committed-manifest')),
  'a new process pins the Git revision even when its task bytes already exist');
select t.act('ainigma_artifact_builder', $$select private.heartbeat_worker_process(t.id('committed-process'))$$);
select extensions.ok(private.range_release_registered(t.id('release')),
  'the existing release remains eligible with matching inputs from Git');
select t.is('ainigma_range_api', $$select private.range_publish(t.ref('staff-session'),
  jsonb_build_object('manifest_digest', t.ref('committed-manifest')))->>'release_id'$$,
  t.ref('release'), 'moving existing task versions into Git preserves the published release ID');

select * from extensions.finish();
rollback;
