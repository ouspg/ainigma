-- Runner leases bind one ephemeral agent key to one assigned trial.
-- Share the Auth, builder, worker and published release fixtures.
savepoint runner_leases;
select t.remember('runner-agent', (select agent_id::text from private.range_keys
  where key_id = t.id('owner-key-id')));
select t.remember('runner-plan', t.value('ainigma_range_api', $$select private.range_evaluation_create(
  t.ref('staff-session'), jsonb_build_object(
    'request_id', gen_random_uuid(), 'agent_id', t.ref('runner-agent'),
    'release_id', t.id('release'),
    'task_ids', jsonb_build_array(t.ref('published')::jsonb#>'{tasks,0,task_id}'),
    'configurations', '[{"provider":"compatible-fixture","model":"Meta/Llama-3.1","harness":"fixture","repetitions":6,"timeout_seconds":45}]'::jsonb))$$));

select t.denied('ainigma_range_api', $$select private.range_runner_lease('{}')$$,
  'PT400', 'invalid_runner', 'a runner lease requires an idempotency credential');
select t.remember('lease-request', t.lease_request()::text);
select t.remember('lease-1', t.value('ainigma_range_api',
  $$select private.range_runner_lease(t.ref('lease-request')::jsonb)$$));
select extensions.ok(
  (t.ref('lease-1')::jsonb#>'{lease,agent_id}') #>> '{}' = t.ref('runner-agent')
    and (t.ref('lease-1')::jsonb#>>'{lease,agent_key}') ~ '^ra_[0-9a-f]{64}$'
    and (t.ref('lease-1')::jsonb#>>'{lease,expires_at}')::timestamptz > clock_timestamp(),
  'a lease discloses one ephemeral agent key for the queued agent');
select t.row_count('private.range_runner_leases',
  jsonb_build_object('agent_id', t.id('runner-agent')), 1, 'one lease is created for the first trial');
select t.row_count('private.range_keys',
  jsonb_build_object('agent_id', t.id('runner-agent'), 'name', 'Evaluation runner'), 1,
  'a lease creates exactly one ephemeral key');
select t.row_count('private.range_audit',
  jsonb_build_object('action', 'runner_lease', 'resource_id', t.ref('lease-1')::jsonb#>>'{lease,lease_id}'), 1,
  'a lease records one audit event');

select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())$$,
  '{"lease":null}', 'a sequential plan waits until its trial closes');
select t.row_count('private.range_runner_leases',
  jsonb_build_object('agent_id', t.id('runner-agent')), 1, 'a duplicate request leaves one lease');

select t.remember('lease-1-key', t.ref('lease-1')::jsonb#>>'{lease,agent_key}');
select t.remember('lease-1-id', t.ref('lease-1')::jsonb#>>'{lease,lease_id}');
select t.remember('lease-1-key-id', key_id::text) from private.range_runner_leases
where lease_id = t.id('lease-1-id');
select t.remember('runner-run-1', t.ref('lease-1')::jsonb#>>'{lease,trial,run_id}');
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(
  t.ref('lease-request')::jsonb)$$, t.ref('lease-1')::jsonb,
  'a lost lease response replays the same key and assigned trial');
select t.denied('ainigma_range_api', $$select private.range_start(t.ref('lease-1-key'),
  jsonb_build_object('request_id', gen_random_uuid(), 'release_id', t.id('release')))$$,
  'PT403', 'runner_key_restricted', 'a leased key cannot start an unrelated run');
select t.row_count('private.range_runs', jsonb_build_object('agent_id', t.id('runner-agent')), 1,
  'a replayed claim never creates a duplicate run');
select t.is_json('ainigma_range_api', $$select private.range_evaluation_claim(t.ref('lease-1-key'),
  jsonb_build_object('request_id', gen_random_uuid()))$$, '{"trial":null}',
  'a leased key cannot claim a second trial');
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())$$,
  '{"lease":null}', 'no other challenge in the default plan can start');

select pg_sleep(0.01);
select t.remember('lease-expiry', t.ref('lease-1')::jsonb#>>'{lease,expires_at}');
select t.remember('heartbeat-start', clock_timestamp()::text);
select t.remember('heartbeat-1', t.value('ainigma_range_api',
  $$select private.range_runner_heartbeat(jsonb_build_object('lease_id', t.ref('lease-1-id')))$$));
select extensions.ok((t.ref('heartbeat-1')::jsonb->>'expires_at')::timestamptz
    - make_interval(secs => (private.range_operator_evaluation_policy()->>'runner_lease_seconds')::integer)
    between t.ref('heartbeat-start')::timestamptz and clock_timestamp(),
  'heartbeat renews for the lease duration reported to operators');
select extensions.ok(
  (t.ref('heartbeat-1')::jsonb->>'valid')::boolean
    and (t.ref('heartbeat-1')::jsonb->>'expires_at')::timestamptz > t.ref('lease-expiry')::timestamptz
    and (select l.expires_at = k.expires_at from private.range_runner_leases l
      join private.range_keys k using (key_id)
      where l.lease_id = t.id('lease-1-id')),
  'heartbeat extends the live lease and its ephemeral key together');
select t.is_json('ainigma_range_api',
  $$select private.range_runner_heartbeat(jsonb_build_object('lease_id', gen_random_uuid()))$$,
  '{"valid":false,"expires_at":null}', 'heartbeat rejects an unknown lease');

select t.act('ainigma_range_api', $$select private.range_close(t.ref('lease-1-key'),
  jsonb_build_object('run_id', t.id('runner-run-1'), 'request_id', gen_random_uuid(),
    'outcome', 'completed', 'snapshot',
    jsonb_build_object('sequence', 1, 'captured_at', clock_timestamp())))$$);
select t.is_json('ainigma_range_api',
  $$select private.range_runner_release(jsonb_build_object('lease_id', t.ref('lease-1-id')))$$,
  '{"released":true}', 'release revokes the lease key');
select t.is_json('ainigma_range_api',
  $$select private.range_runner_release(jsonb_build_object('lease_id', t.ref('lease-1-id')))$$,
  '{"released":true}', 'release is safe to retry');
select t.row_count('private.range_runner_leases',
  jsonb_build_object('agent_id', t.id('runner-agent')), 0, 'release removes the lease row');
select extensions.ok((select k.revoked_at is not null from private.range_keys k
    where k.key_id = t.id('lease-1-key-id')),
  'release marks the ephemeral key revoked');
select t.denied('ainigma_range_api',
  $$select private.range_evaluation_claim(t.ref('lease-1-key'),
    jsonb_build_object('request_id', gen_random_uuid()))$$,
  'PT401', 'agent_key_required', 'a released key cannot claim further work');

select t.is_json('ainigma_range_api', $$select private.range_runner_lease(
  t.ref('lease-request')::jsonb)$$, '{"lease":null}', 'late retries cannot consume another repetition');
select t.remember('lease-2', t.value('ainigma_range_api',
  $$select private.range_runner_lease(t.lease_request())$$));
select extensions.ok(
  (t.ref('lease-2')::jsonb#>>'{lease,agent_id}') = t.ref('runner-agent')
    and (t.ref('lease-2')::jsonb#>>'{lease,lease_id}') <> t.ref('lease-1-id')
    and (t.ref('lease-2')::jsonb#>>'{lease,agent_key}') <> t.ref('lease-1-key'),
  'the next queued trial receives a fresh lease and key');
select t.remember('lease-2-key', t.ref('lease-2')::jsonb#>>'{lease,agent_key}');
select t.remember('lease-2-id', t.ref('lease-2')::jsonb#>>'{lease,lease_id}');
select t.remember('runner-run-2', t.ref('lease-2')::jsonb#>>'{lease,trial,run_id}');
select extensions.isnt(t.id('runner-run-1'), t.id('runner-run-2'),
  'each leased trial receives a distinct run');
select t.act('ainigma_range_api', $$select private.range_close(t.ref('lease-2-key'),
  jsonb_build_object('run_id', t.id('runner-run-2'), 'request_id', gen_random_uuid(),
    'outcome', 'completed', 'snapshot',
    jsonb_build_object('sequence', 1, 'captured_at', clock_timestamp())))$$);
select t.act('ainigma_range_api',
  $$select private.range_runner_release(jsonb_build_object('lease_id', t.ref('lease-2-id')))$$);

select t.remember('lease-expired', t.value('ainigma_range_api',
  $$select private.range_runner_lease(t.lease_request())$$));
select t.remember('lease-expired-id', t.ref('lease-expired')::jsonb#>>'{lease,lease_id}');
select t.remember('lease-expired-key-id', key_id::text) from private.range_runner_leases
where lease_id = t.id('lease-expired-id');
update private.range_runner_leases
set created_at = clock_timestamp() - interval '200 seconds',
  expires_at = clock_timestamp() - interval '1 second'
where lease_id = t.id('lease-expired-id');
update private.range_keys set expires_at = clock_timestamp() - interval '1 second'
where key_id = t.id('lease-expired-key-id');
select extensions.ok(private.range_runner_cleanup() >= 1,
  'periodic cleanup revokes expired runner leases');
select t.row_count('private.range_runner_leases',
  jsonb_build_object('agent_id', t.id('runner-agent')), 0, 'expired cleanup removes the lease row');
select extensions.ok((select k.revoked_at is not null from private.range_keys k
    where k.key_id = t.id('lease-expired-key-id')),
  'expired cleanup revokes the stale ephemeral key');
select t.denied('ainigma_range_api',
  $$select private.range_evaluation_claim(t.ref('lease-expired')::jsonb#>>'{lease,agent_key}',
    jsonb_build_object('request_id', gen_random_uuid()))$$,
  'PT401', 'agent_key_required', 'an expired lease key cannot claim work');

select extensions.is((select status::text from private.range_runs
  where run_id = (t.ref('lease-expired')::jsonb#>>'{lease,trial,run_id}')::uuid),
  'cancelled', 'cleanup closes an abandoned trial without waiting for its deadline');
select t.remember('lease-4', t.value('ainigma_range_api',
  $$select private.range_runner_lease(t.lease_request())$$));
select t.remember('lease-4-id', t.ref('lease-4')::jsonb#>>'{lease,lease_id}');
select t.act('ainigma_range_api',
  $$select private.range_runner_release(jsonb_build_object('lease_id', t.ref('lease-4-id')))$$);

select t.remember('lease-revoked', t.value('ainigma_range_api',
  $$select private.range_runner_lease(t.lease_request())$$));
select t.remember('lease-revoked-id', t.ref('lease-revoked')::jsonb#>>'{lease,lease_id}');
select t.remember('lease-revoked-key-id', key_id::text) from private.range_runner_leases
where lease_id = t.id('lease-revoked-id');
update private.range_keys set revoked_at = clock_timestamp()
where key_id = t.id('lease-revoked-key-id');
select extensions.ok(private.range_runner_cleanup() >= 1,
  'cleanup removes a lease whose key was revoked elsewhere');
select t.row_count('private.range_runner_leases',
  jsonb_build_object('agent_id', t.id('runner-agent')), 0,
  'a revoked key cannot leave an orphaned lease');
select t.is_json('ainigma_range_api',
  $$select private.range_runner_heartbeat(jsonb_build_object('lease_id', t.ref('lease-revoked-id')))$$,
  '{"valid":false,"expires_at":null}', 'heartbeat after cleanup reports the lease invalid');

select t.act('ainigma_range_api',
  $$select private.range_evaluation_cancel(t.ref('staff-session'), t.ref('runner-plan')::jsonb)$$);
select t.is_json('ainigma_range_api', $$select private.range_runner_lease(t.lease_request())$$,
  '{"lease":null}', 'cancelled evaluations are not leased');

rollback to savepoint runner_leases;
